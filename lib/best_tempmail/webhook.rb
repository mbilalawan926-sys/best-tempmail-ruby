# frozen_string_literal: true

require "json"
require "openssl"

module BestTempmail
  # Verifies and decodes webhook deliveries.
  #
  #   post "/hooks/tempmail" do
  #     body = request.body.read          # the RAW bytes, before any parsing
  #     event = BestTempmail::Webhook.parse(
  #       secret: ENV["BTM_WEBHOOK_SECRET"], headers: request.env, body: body
  #     )
  #     # event.address, event.message.subject ...
  #   rescue BestTempmail::InvalidSignatureError
  #     halt 400
  #   end
  #
  # Without this check anyone who learns the URL could feed your application
  # verification codes of their choosing.
  module Webhook
    SIGNATURE_HEADER = "X-BTM-Signature"
    TIMESTAMP_HEADER = "X-BTM-Timestamp"
    DEFAULT_TOLERANCE = 300

    # headers: a plain hash (any case) or a Rack env. body: the raw request
    # body, exactly as received. Re-serialising parsed JSON changes the bytes
    # and the signature will never match. tolerance: seconds; 0 skips the
    # replay check, which belongs in a replay test, never in production.
    def self.parse(secret:, headers:, body:, tolerance: DEFAULT_TOLERANCE)
      raise Error, "best-tempmail: a signing secret is required to verify a webhook" if secret.to_s.empty?

      timestamp = header(headers, TIMESTAMP_HEADER)
      signature = header(headers, SIGNATURE_HEADER)
      if timestamp.to_s.empty? || signature.to_s.empty?
        raise InvalidSignatureError, "best-tempmail: missing #{TIMESTAMP_HEADER} or #{SIGNATURE_HEADER}"
      end

      # "v1,<base64>"; a bare value is accepted too.
      provided = signature.include?(",") ? signature.split(",", 2)[1] : signature
      expected = [OpenSSL::HMAC.digest("SHA256", secret, "#{timestamp}.#{body}")].pack("m0")
      unless secure_compare(expected, provided.to_s)
        raise InvalidSignatureError, "best-tempmail: webhook signature does not match"
      end

      if tolerance.to_i.positive?
        unless timestamp.to_s.match?(/\A\d+\z/)
          raise InvalidSignatureError, "best-tempmail: timestamp #{timestamp.inspect} is not a unix time"
        end

        age = (Time.now.to_i - timestamp.to_i).abs
        if age > tolerance.to_i
          raise InvalidSignatureError,
                "best-tempmail: timestamp is #{age}s away from now, outside the #{tolerance}s tolerance"
        end
      end

      begin
        WebhookEvent.new(JSON.parse(body))
      rescue JSON::ParserError => e
        raise Error, "best-tempmail: webhook signature verified but the payload would not decode: #{e.message}"
      end
    end

    def self.header(headers, name)
      return nil if headers.nil?

      rack = "HTTP_#{name.upcase.tr('-', '_')}"
      return headers[rack] if headers.key?(rack)

      headers.each { |k, v| return(v.is_a?(Array) ? v.first : v) if k.to_s.casecmp?(name) }
      nil
    end

    # Constant time, so the time taken to reject cannot reveal how much of a
    # guessed signature was right.
    def self.secure_compare(a, b)
      return false unless a.bytesize == b.bytesize

      diff = 0
      a.bytes.zip(b.bytes) { |x, y| diff |= x ^ y }
      diff.zero?
    end
    private_class_method :header, :secure_compare
  end
end
