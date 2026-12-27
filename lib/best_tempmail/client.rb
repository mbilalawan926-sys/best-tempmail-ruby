# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

module BestTempmail
  # Talks to the best-tempmail API. Create one and share it.
  #
  #   client = BestTempmail::Client.new(api_key: ENV["BTM_API_KEY"])
  #   client.with_inbox do |inbox|
  #     sign_up(inbox.address)
  #     code = client.wait_for_code(inbox.address, subject: "verify")
  #   end
  class Client
    DEFAULT_BASE_URL = "https://api.best-tempmail.com/v1"
    DEFAULT_WAIT_TIMEOUT = 60
    MAX_BULK_INBOXES = 50
    MAX_LIST_LIMIT = 200
    MAX_LIST_OFFSET = 5000

    # The server caps one long poll at 55 seconds. Asking for 50 leaves room.
    MAX_SERVER_WAIT = 50
    # Gap between polls when a filter is set and the long poll cannot be used.
    FILTERED_POLL_INTERVAL = 2
    # A 429 inside a wait with no Retry-After pauses this long (seconds).
    DEFAULT_BACKOFF = 5
    # A longer Retry-After is a real limit (the free daily cap, say) and raises.
    MAX_BACKOFF = 30

    # Every filter the message listing accepts. Unknown keys raise
    # ArgumentError at once, so a typo cannot silently widen a search.
    FILTERS = %i[
      from subject q to body exclude_from exclude_subject
      since until has_attachments attachment_name attachment_type
      has_code has_link
    ].freeze
    PAGING = %i[limit offset order].freeze

    attr_reader :base_url

    # api_key:  sent as x-api-key. Without one the free tier applies (3 inboxes
    #           per day per IP; code and link extraction answer 402). On a CI
    #           runner that per-IP quota is usually spent by someone else, so
    #           pass a key from the environment.
    # timeout:  seconds for one HTTP request. Keep it above 55, the longest a
    #           single long poll holds the connection, or a wait gets cut off
    #           and looks like a network fault.
    def initialize(api_key: nil, base_url: DEFAULT_BASE_URL, timeout: 90)
      @api_key = api_key.to_s.empty? ? nil : api_key.to_s
      @base_url = base_url.to_s.sub(%r{/+\z}, "")
      @timeout = timeout
    end

    # The key never appears here, because test frameworks print objects when
    # something fails and CI logs are not secret.
    def inspect = "#<BestTempmail::Client #{@base_url} key=#{@api_key ? 'set' : 'none'}>"
    alias to_s inspect

    # ---------------------------------------------------------------- inboxes

    # Creates one inbox. Every argument is optional.
    #
    # lifetime_minutes is capped by the plan (2 hours Free, 7 days Developer,
    # 30 days Pro). Asking for more does not fail: the inbox is created at the
    # maximum and Inbox#note says so.
    def create_inbox(username: nil, domain: nil, lifetime_minutes: nil)
      body = compact(username: username, domain: domain, lifetime_minutes: lifetime_minutes)
      inbox = Inbox.new(request(:post, "/inboxes", body: body.empty? ? nil : body))
      raise Error, "best-tempmail: inbox created but the response carried no address" if inbox.address.to_s.empty?

      inbox
    end

    # Creates up to 50 inboxes in one call, one per parallel test worker.
    # Paid plans only. Each inbox costs one request of quota.
    def create_inboxes(count, domain: nil, lifetime_minutes: nil)
      unless count.is_a?(Integer) && count.between?(1, MAX_BULK_INBOXES)
        raise ArgumentError, "count must be between 1 and #{MAX_BULK_INBOXES}, got #{count.inspect}"
      end

      body = compact(count: count, domain: domain, lifetime_minutes: lifetime_minutes)
      BulkResult.new(request(:post, "/inboxes/bulk", body: body))
    end

    def inbox(address) = InboxInfo.new(request(:get, "/inboxes/#{esc(address)}"))

    # Deletes an inbox and its messages. Deleting one that has already expired
    # or been deleted is not an error, so this is safe in cleanup code.
    # Returns true.
    def delete_inbox(address)
      request(:delete, "/inboxes/#{esc(address)}")
      true
    rescue APIError => e
      raise unless e.not_found?

      true
    end

    # Creates an inbox, yields it, and deletes it afterwards even if the block
    # raises. A failure to tidy up never hides the block's own result.
    def with_inbox(**create_args)
      inbox = create_inbox(**create_args)
      begin
        yield inbox
      ensure
        begin
          delete_inbox(inbox.address)
        rescue StandardError
          nil
        end
      end
    end

    # Domains inboxes can be created on. Fetch rather than hardcode: it changes.
    def domains = request(:get, "/domains")["domains"] || []

    # -------------------------------------------------------------- messages

    # Lists messages as summaries, without bodies.
    #
    # Filters (all optional, combined with AND, matched on the server):
    #   from:, subject:, to:     case-insensitive "contains"; to: also checks Cc,
    #                            so to: "+signup" finds plus-addressed mail
    #   q:                       sender, subject and decoded body
    #   body:                    decoded body only
    #   exclude_from:, exclude_subject:
    #   attachment_name:, attachment_type:   e.g. attachment_type: "pdf"
    #   has_attachments:, has_code:, has_link:   true or false
    #   since:, until:           Time or ISO 8601 string
    # Paging: limit: (1-200), offset: (0-5000), order: :newest or :oldest
    def list_messages(address, **options)
      query = list_query(options, allow: FILTERS + PAGING)
      MessageList.new(request(:get, "/inboxes/#{esc(address)}/messages", query: query))
    end

    # One full message, body and attachment metadata included.
    def message(address, id)
      Message.new(request(:get, "/inboxes/#{esc(address)}/messages/#{esc(id)}")["message"])
    end

    # The verification code in a message. Paid plans. When nothing scores
    # highly enough, code is nil and confidence is "none": data, not an error.
    def otp(address, id) = OTP.new(request(:get, "/inboxes/#{esc(address)}/messages/#{esc(id)}/otp"))

    # Every link in a message, and the one it wants clicked. Paid plans.
    def links(address, id) = Links.new(request(:get, "/inboxes/#{esc(address)}/messages/#{esc(id)}/links"))

    # Downloads an attachment's bytes by index.
    def attachment(address, id, index)
      raise ArgumentError, "attachment index must not be negative, got #{index}" if index.to_i.negative?

      res = raw_request(:get, "/inboxes/#{esc(address)}/messages/#{esc(id)}/attachments/#{index.to_i}")
      AttachmentFile.new(
        filename: filename_from(res["content-disposition"]),
        content_type: res["content-type"],
        data: res.body.to_s.b
      )
    end

    # Downloads an attachment you already have the metadata for. Checks the
    # plan first, so a refusal names the file and the plan it needs instead of
    # arriving as a bare 402 after a round trip.
    def download_attachment(address, message_id, attachment)
      unless attachment.downloadable?
        plan = attachment.requires_plan.to_s.empty? ? "a higher" : attachment.requires_plan
        raise Error, "best-tempmail: #{attachment.filename.inspect} is not downloadable on this plan (needs #{plan})"
      end
      attachment(address, message_id, attachment.index)
    end

    # ------------------------------------------------------------------ waits

    # Waits for a message and returns its summary. Raises NoMessageError when
    # the timeout (seconds, across as many requests as it takes) expires.
    #
    # It looks at what is ALREADY in the inbox before waiting. The long-poll
    # endpoint signals mail arriving and cannot see a message that landed
    # before the call, and in a test the email often beats the next line of
    # code. A wait that only long-polls then sits out its full timeout while
    # the message is already there.
    #
    # With any filter set it polls the listing instead of long-polling, because
    # the long poll cannot filter and a welcome email often arrives first.
    # Useful filters here: subject:, from:, and has_code: true, which skips
    # every message that has no code in it.
    def wait_for_message(address, timeout: DEFAULT_WAIT_TIMEOUT, **filters)
      query = list_query(filters, allow: FILTERS).merge("limit" => "1")
      deadline = monotonic + timeout.to_f
      path = "/inboxes/#{esc(address)}/messages"

      # A short 429 (too many waits open on one key, normal when tests run in
      # parallel) means "try again in a moment", not "give up". Longer limits
      # raise. Returns :busy after pausing.
      attempt = lambda do |&blk|
        blk.call
      rescue APIError => e
        pause = e.retry_after || DEFAULT_BACKOFF
        raise unless e.status == 429 && pause <= MAX_BACKOFF

        left = deadline - monotonic
        sleep([left, pause].min) if left.positive?
        :busy
      end

      page = attempt.call { request(:get, path, query: query) }
      found = MessageList.new(page).messages.first unless page == :busy
      return found if found

      filtered = query.size > 1
      while monotonic < deadline
        if filtered
          sleep([FILTERED_POLL_INTERVAL, deadline - monotonic].min.clamp(0, FILTERED_POLL_INTERVAL))
          page = attempt.call { request(:get, path, query: query) }
          next if page == :busy

          found = MessageList.new(page).messages.first
          return found if found
        else
          slice = [MAX_SERVER_WAIT, (deadline - monotonic).ceil].min
          slice = 1 if slice < 1
          found = attempt.call { wait_once(address, slice) }
          return found if found && found != :busy
        end
      end
      raise NoMessageError, "best-tempmail: no matching message arrived at #{address} within #{timeout}s"
    end

    # The long-poll endpoint on its own: one request, up to 55 seconds. It does
    # NOT see mail that arrived before the call and cannot filter. Prefer
    # wait_for_message.
    def wait(address, timeout: 30)
      secs = timeout.to_i.clamp(1, 55)
      wait_once(address, secs) or
        raise NoMessageError, "best-tempmail: no message arrived at #{address} within #{secs}s"
    end

    # Waits for a message and extracts its code. Returns an OTP whose code may
    # be nil if the mail held none.
    def wait_for_otp(address, timeout: DEFAULT_WAIT_TIMEOUT, **filters)
      msg = wait_for_message(address, timeout: timeout, **filters)
      otp(address, msg.id)
    end

    # Waits for a message and returns its code as a String. Raises
    # ExtractionError if the mail came but held no code, rather than handing
    # an empty string to the form under test.
    def wait_for_code(address, timeout: DEFAULT_WAIT_TIMEOUT, **filters)
      result = wait_for_otp(address, timeout: timeout, **filters)
      return result.code unless result.code.to_s.empty?

      raise ExtractionError.new(
        "best-tempmail: message #{result.message_id} arrived but no verification code " \
        "could be extracted from it (confidence #{result.confidence.inspect})",
        message_id: result.message_id, confidence: result.confidence
      )
    end

    def wait_for_links(address, timeout: DEFAULT_WAIT_TIMEOUT, **filters)
      msg = wait_for_message(address, timeout: timeout, **filters)
      links(address, msg.id)
    end

    # Waits for a message and returns the one link it wants clicked. Raises
    # ExtractionError when no link scores highly enough: following the wrong
    # link fails a test in a way that is very hard to trace.
    def wait_for_action_url(address, timeout: DEFAULT_WAIT_TIMEOUT, **filters)
      result = wait_for_links(address, timeout: timeout, **filters)
      return result.action_url unless result.action_url.to_s.empty?

      raise ExtractionError.new(
        "best-tempmail: message #{result.message_id} arrived but no clear call-to-action " \
        "link was found in it (confidence #{result.confidence.inspect})",
        message_id: result.message_id, confidence: result.confidence
      )
    end

    # --------------------------------------------------------------- account

    # Plan, quota and subscription. Works without a key too.
    def usage = Usage.new(request(:get, "/usage"))
    def stats = request(:get, "/stats")
    def health = request(:get, "/health")

    # -------------------------------------------------------------- webhooks

    # Registers a URL to receive mail as it arrives. Paid plans. Returns a hash
    # whose "secret" is shown exactly once: store it. Registering again
    # replaces the URL and issues a new secret.
    def register_webhook(url) = request(:post, "/webhooks", body: { url: url })
    def webhook = request(:get, "/webhooks")

    def delete_webhook
      request(:delete, "/webhooks")
      true
    rescue APIError => e
      raise unless e.not_found?

      true
    end

    private

    def wait_once(address, secs)
      out = request(:get, "/inboxes/#{esc(address)}/wait", query: { "timeout" => secs.to_s })
      return nil if out["timed_out"] || out["message"].nil?

      MessageSummary.new(out["message"])
    end

    def list_query(options, allow:)
      unknown = options.keys.map(&:to_sym) - allow
      raise ArgumentError, "unknown option(s): #{unknown.join(', ')}. Known: #{allow.join(', ')}" unless unknown.empty?

      q = {}
      options.each do |key, value|
        next if value.nil?

        key = key.to_sym
        q[key.to_s] =
          case key
          when :limit then bounded(key, value, 1, MAX_LIST_LIMIT)
          when :offset then bounded(key, value, 0, MAX_LIST_OFFSET)
          when :order
            v = value.to_s
            raise ArgumentError, "order must be :newest or :oldest" unless %w[newest oldest].include?(v)

            v
          when :since, :until then (value.is_a?(Time) ? value.utc.iso8601 : value.to_s)
          when :has_attachments, :has_code, :has_link
            raise ArgumentError, "#{key} must be true or false" unless [true, false].include?(value)

            value.to_s
          else value.to_s
          end
      end
      q.reject { |_, v| v.empty? }
    end

    def bounded(key, value, min, max)
      unless value.is_a?(Integer) && value.between?(min, max)
        raise ArgumentError, "#{key} must be a whole number between #{min} and #{max}, got #{value.inspect}"
      end

      value.to_s
    end

    def compact(hash) = hash.reject { |_, v| v.nil? || v == "" }

    # Percent-encodes everything but unreserved characters, so @ and the + of a
    # plus-addressed inbox survive the path.
    def esc(value) = value.to_s.b.gsub(/[^A-Za-z0-9\-._~]/) { |c| format("%%%02X", c.ord) }

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def request(method, path, query: nil, body: nil)
      res = raw_request(method, path, query: query, body: body)
      text = res.body.to_s
      return {} if text.strip.empty?

      JSON.parse(text)
    rescue JSON::ParserError => e
      raise Error, "best-tempmail: #{method.upcase} #{path} returned something that is not JSON: #{e.message[0, 120]}"
    end

    def raw_request(method, path, query: nil, body: nil)
      uri = URI.parse(@base_url + path)
      uri.query = URI.encode_www_form(query) if query && !query.empty?
      klass = { get: Net::HTTP::Get, post: Net::HTTP::Post, delete: Net::HTTP::Delete }.fetch(method)
      req = klass.new(uri)
      req["Accept"] = "application/json"
      req["User-Agent"] = "best-tempmail-ruby/#{VERSION}"
      req["x-api-key"] = @api_key if @api_key
      if body
        req["Content-Type"] = "application/json"
        req.body = JSON.generate(body)
      end

      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                                                open_timeout: 15, read_timeout: @timeout) do |http|
        http.request(req)
      end
      raise api_error(res) unless res.is_a?(Net::HTTPSuccess)

      res
    rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError, IOError => e
      raise Error, "best-tempmail: #{method.upcase} #{path}: #{e.class}: #{e.message}"
    end

    def api_error(res)
      raw = res.body.to_s[0, 65_536]
      parsed = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        nil
      end
      parsed = nil unless parsed.is_a?(Hash)
      message = parsed && (parsed["error"] || parsed["message"])
      if message.to_s.empty?
        message = raw.strip
        message = "#{message[0, 200]}..." if message.length > 200
      end
      retry_after = res["retry-after"]
      APIError.new(
        status: res.code.to_i,
        message: message,
        request_id: parsed&.dig("request_id") || res["x-request-id"],
        upgrade: parsed&.dig("upgrade"),
        retry_after: retry_after.to_s.match?(/\A\d+\z/) ? retry_after.to_i : nil
      )
    end

    def filename_from(disposition)
      return nil if disposition.to_s.empty?

      if (m = disposition.match(/filename\*=UTF-8''([^;]+)/i))
        return m[1].b.gsub(/%([0-9A-Fa-f]{2})/) { Regexp.last_match(1).hex.chr }.force_encoding("UTF-8")
      end

      m = disposition.match(/filename="?([^";]+)"?/i)
      m && m[1]
    end
  end
end
