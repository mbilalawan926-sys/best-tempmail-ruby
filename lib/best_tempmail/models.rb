# frozen_string_literal: true

require "time"

module BestTempmail
  # Parses the two timestamp formats this API uses.
  #
  # Message dates arrive as RFC 3339 ("2026-07-04T20:01:00.000Z"). Inbox
  # created_at and expires_at arrive as "2026-11-17 14:03:38", with a space and
  # no zone. That second form is UTC, verified rather than assumed: an inbox
  # created at 19:03:38 Pakistan time (UTC+5) reported 14:03:38. Reading it as
  # local time would put every expiry five hours out.
  module Timestamp
    SPACE_FORM = /\A(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2}):(\d{2})\z/

    def self.parse(value)
      return nil if value.nil? || value.to_s.strip.empty?
      return value.utc if value.is_a?(Time)

      text = value.to_s.strip
      if (m = SPACE_FORM.match(text))
        return Time.utc(*m.captures.map(&:to_i))
      end
      Time.iso8601(text).utc
    rescue ArgumentError
      raise Error, "best-tempmail: cannot parse time #{text.inspect}"
    end
  end

  # Base for the response objects. Each keeps the raw hash, so a field the
  # server adds later is reachable with [] before this library knows about it.
  class Model
    attr_reader :raw

    def initialize(raw)
      @raw = raw || {}
    end

    def [](key) = @raw[key.to_s]
    def to_h = @raw

    def self.fields(*names)
      names.each { |n| define_method(n) { @raw[n.to_s] } }
    end

    def self.times(*names)
      names.each { |n| define_method(n) { Timestamp.parse(@raw[n.to_s]) } }
    end
  end

  class Inbox < Model
    fields :address, :lifetime_minutes
    times :created_at, :expires_at

    # Set when the server could not honour the request exactly, most often a
    # lifetime above the plan's maximum. The inbox is created at the maximum
    # rather than failing, so this is the only warning it expires sooner.
    def note = @raw["note"]

    def inspect = "#<BestTempmail::Inbox #{address}>"
  end

  class InboxInfo < Model
    fields :address, :message_count
    times :created_at, :expires_at
  end

  class BulkResult < Model
    fields :count, :quota_charged, :lifetime_minutes
    def inboxes = (@raw["inboxes"] || []).map { |i| Inbox.new(i) }
    def addresses = inboxes.map(&:address)
  end

  class MessageSummary < Model
    fields :id, :from, :subject, :to
    times :date
    def has_attachments? = @raw["has_attachments"] == true
  end

  # Attachment metadata. Visible on every plan; downloading needs a plan that
  # allows it, and downloadable? says whether this key may.
  class Attachment < Model
    fields :index, :filename, :mime, :size, :requires_plan
    def downloadable? = @raw["downloadable"] == true
  end

  class Message < MessageSummary
    fields :text, :html
    def attachments = (@raw["attachments"] || []).map { |a| Attachment.new(a) }
  end

  class MessageList < Model
    fields :address, :limit, :offset, :returned, :scanned
    def messages = (@raw["messages"] || []).map { |m| MessageSummary.new(m) }
    def has_more? = @raw["has_more"] == true

    # True when the search stopped at its ceiling with the page unfilled.
    # Empty with this false means nothing matches, definitively. Empty with it
    # true means a match may exist further back: narrow the filter or set since.
    def scan_limit_reached? = @raw["scan_limit_reached"] == true
  end

  class OTP < Model
    fields :message_id, :code, :confidence

    # Other numbers considered, highest score first, as hashes with "code" and
    # "score". Worth reading when confidence is "low".
    def candidates = @raw["candidates"] || []
  end

  class Link < Model
    fields :url, :unwrapped_url, :text, :type, :score

    # The real target: the unwrapped URL when the link goes through a click
    # tracker, otherwise the URL itself.
    def destination = unwrapped_url.to_s.empty? ? url : unwrapped_url
  end

  class Links < Model
    fields :message_id, :action_url, :confidence
    def links = (@raw["links"] || []).map { |l| Link.new(l) }
    def action_links = links.select { |l| l.type == "action" }
  end

  class Usage < Model
    fields :plan, :hourly, :lifetime_requests, :key, :subscription, :inboxes_created_today, :upgrade
    def paid? = @raw["paid"] == true
  end

  # A downloaded attachment.
  class AttachmentFile
    attr_reader :filename, :content_type, :data

    def initialize(filename:, content_type:, data:)
      @filename = filename
      @content_type = content_type
      @data = data
    end

    def size = data.bytesize
    def inspect = "#<BestTempmail::AttachmentFile #{filename} #{size} bytes>"
  end

  class WebhookEvent < Model
    fields :event, :timestamp, :address
    def message = MessageSummary.new(@raw["message"])
    def time = Time.at(timestamp.to_i).utc
  end
end
