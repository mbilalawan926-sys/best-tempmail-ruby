# frozen_string_literal: true

module BestTempmail
  # Base class for everything this library raises.
  class Error < StandardError; end

  # Raised for any response outside the 2xx range.
  #
  #   rescue BestTempmail::APIError => e
  #     e.status       # 402
  #     e.request_id   # quote this in a support request
  #     e.upgrade      # link to pricing, when the plan is the reason
  #     e.retry_after  # seconds, when the server said
  class APIError < Error
    attr_reader :status, :request_id, :upgrade, :retry_after, :server_message

    def initialize(status:, message:, request_id: nil, upgrade: nil, retry_after: nil)
      @status = status
      @server_message = message
      @request_id = request_id
      @upgrade = upgrade
      @retry_after = retry_after
      text = +"best-tempmail: #{status}"
      text << ": #{message}" unless message.to_s.empty?
      text << " (retry after #{retry_after}s)" if retry_after
      text << " (see #{upgrade})" if upgrade
      text << " [request #{request_id}]" if request_id
      super(text)
    end

    # The inbox or message does not exist, has expired, or belongs to another
    # API key. The server answers 404 for that last case on purpose: a 403
    # would confirm the address exists.
    def not_found? = status == 404

    # Hourly quota, burst limit or concurrent-wait limit. Check retry_after.
    def rate_limited? = status == 429

    # The plan does not include this. Retrying will not help; see upgrade.
    def payment_required? = status == 402

    # The API key was rejected as invalid or inactive.
    def unauthorized? = status == 401
  end

  # A wait expired with nothing matching.
  #
  # An exception rather than nil on purpose: in a test, no email arriving is a
  # failure, and a nil invites the caller to carry on and call a method on it.
  class NoMessageError < Error; end

  # The mail arrived but held no verification code (or no clear link to click).
  # Raised only by the string helpers, wait_for_code and wait_for_action_url,
  # which have nowhere else to put that answer. The structured helpers return
  # it as data instead.
  class ExtractionError < Error
    attr_reader :message_id, :confidence

    def initialize(text, message_id:, confidence:)
      @message_id = message_id
      @confidence = confidence
      super(text)
    end
  end

  # A webhook delivery failed verification. Treat as hostile input.
  class InvalidSignatureError < Error; end
end
