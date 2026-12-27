# frozen_string_literal: true

require "minitest/autorun"
require "openssl"
require_relative "../lib/best_tempmail"
require_relative "mock_server"

class ClientTest < Minitest::Test
  ADDR = "nepu+signup@linsal.site"
  SUMMARY = { "id" => "m1", "from" => "Shop <no@shop.com>", "subject" => "Your code",
              "date" => "2026-12-27T10:00:00.000Z", "has_attachments" => false, "to" => ADDR }.freeze

  def serve(&handler)
    @server = MockServer.new(&handler)
    @client = BestTempmail::Client.new(api_key: "test-key-0000", base_url: @server.url)
    @server
  end

  def teardown
    @server&.stop
  end

  def json(status, obj, headers = {}) = MockServer.json(status, obj, headers)

  def listing(messages) = json(200, { "success" => true, "address" => ADDR, "messages" => messages,
                                      "limit" => 1, "offset" => 0, "returned" => messages.size,
                                      "has_more" => false, "scanned" => messages.size,
                                      "scan_limit_reached" => false })

  # ------------------------------------------------------------------ inboxes

  def test_create_inbox_sends_no_body_when_nothing_is_requested
    s = serve { json(201, { "address" => "a@b.site", "created_at" => "2026-12-27 10:00:00" }) }
    inbox = @client.create_inbox
    assert_equal "a@b.site", inbox.address
    assert_equal "", s.requests[0].body
  end

  def test_create_inbox_sends_only_the_fields_that_were_set
    s = serve { json(201, { "address" => "a@b.site" }) }
    @client.create_inbox(domain: "linsal.site", lifetime_minutes: 60)
    assert_equal({ "domain" => "linsal.site", "lifetime_minutes" => 60 }, s.requests[0].json)
  end

  def test_create_inbox_raises_when_no_address_comes_back
    serve { json(201, {}) }
    assert_raises(BestTempmail::Error) { @client.create_inbox }
  end

  def test_create_inboxes_validates_count_without_calling_the_api
    s = serve { json(200, {}) }
    [0, 51, "3", nil].each { |bad| assert_raises(ArgumentError) { @client.create_inboxes(bad) } }
    assert_empty s.requests
  end

  def test_create_inboxes
    s = serve { json(200, { "count" => 2, "quota_charged" => 2, "inboxes" => [{ "address" => "a@x" }, { "address" => "b@x" }] }) }
    r = @client.create_inboxes(2)
    assert_equal %w[a@x b@x], r.addresses
    assert_equal "/v1/inboxes/bulk", s.requests[0].path
    assert_equal({ "count" => 2 }, s.requests[0].json)
  end

  def test_delete_inbox_treats_a_missing_inbox_as_success
    serve { json(404, { "error" => "Inbox not found or expired." }) }
    assert_equal true, @client.delete_inbox(ADDR)
  end

  def test_delete_inbox_accepts_the_live_response_shape
    serve { json(200, { "success" => true }) }
    assert_equal true, @client.delete_inbox(ADDR)
  end

  def test_delete_inbox_still_raises_real_failures
    serve { json(500, { "error" => "Server error." }) }
    assert_raises(BestTempmail::APIError) { @client.delete_inbox(ADDR) }
  end

  def test_with_inbox_deletes_even_when_the_block_raises
    s = serve { |r| r.method == "POST" ? json(201, { "address" => ADDR }) : json(200, { "success" => true }) }
    assert_raises(RuntimeError) { @client.with_inbox { raise "test failed" } }
    assert_equal "DELETE", s.requests.last.method
  end

  def test_with_inbox_cleanup_failure_does_not_hide_the_result
    serve { |r| r.method == "POST" ? json(201, { "address" => ADDR }) : json(500, {}) }
    assert_equal :ok, @client.with_inbox { :ok }
  end

  def test_plus_addressed_address_survives_the_path
    s = serve { json(200, { "address" => ADDR, "message_count" => 0 }) }
    @client.inbox(ADDR)
    assert_equal "/v1/inboxes/nepu%2Bsignup%40linsal.site", s.requests[0].path
  end

  # ----------------------------------------------------------------- messages

  def test_list_messages_sends_every_filter
    s = serve { listing([]) }
    @client.list_messages(ADDR, limit: 20, offset: 40, order: :oldest, from: "github", subject: "verify",
                                q: "confirm", to: "+signup", body: "click", exclude_from: "news",
                                exclude_subject: "welcome", attachment_name: "invoice",
                                attachment_type: "pdf", has_attachments: false, has_code: true,
                                has_link: false, since: Time.utc(2026, 12, 27, 10), until: "2026-12-28T00:00:00Z")
    assert_equal({ "limit" => "20", "offset" => "40", "order" => "oldest", "from" => "github",
                   "subject" => "verify", "q" => "confirm", "to" => "+signup", "body" => "click",
                   "exclude_from" => "news", "exclude_subject" => "welcome", "attachment_name" => "invoice",
                   "attachment_type" => "pdf", "has_attachments" => "false", "has_code" => "true",
                   "has_link" => "false", "since" => "2026-12-27T10:00:00Z",
                   "until" => "2026-12-28T00:00:00Z" }, s.requests[0].query)
  end

  def test_list_messages_omits_unset_filters
    s = serve { listing([]) }
    @client.list_messages(ADDR, from: nil, subject: "")
    assert_equal({}, s.requests[0].query)
  end

  def test_list_options_are_validated_before_any_request
    s = serve { listing([]) }
    assert_raises(ArgumentError) { @client.list_messages(ADDR, limit: 0) }
    assert_raises(ArgumentError) { @client.list_messages(ADDR, limit: 201) }
    assert_raises(ArgumentError) { @client.list_messages(ADDR, offset: 5001) }
    assert_raises(ArgumentError) { @client.list_messages(ADDR, order: :sideways) }
    assert_raises(ArgumentError) { @client.list_messages(ADDR, has_code: "yes") }
    error = assert_raises(ArgumentError) { @client.list_messages(ADDR, frmo: "typo") }
    assert_match(/frmo/, error.message)
    assert_empty s.requests
  end

  def test_list_messages_parses_paging_and_scan_fields
    serve { json(200, { "messages" => [SUMMARY], "has_more" => true, "scanned" => 250, "scan_limit_reached" => true }) }
    list = @client.list_messages(ADDR)
    assert list.has_more?
    assert list.scan_limit_reached?
    assert_equal 250, list.scanned
    assert_equal "Your code", list.messages[0].subject
    assert_equal ADDR, list.messages[0].to
    assert_equal Time.utc(2026, 12, 27, 10), list.messages[0].date
  end

  def test_message_reads_the_nested_object_and_the_live_attachment_shape
    s = serve do
      json(200, { "success" => true, "message" => SUMMARY.merge(
        "text" => "hi", "html" => "<p>hi</p>",
        "attachments" => [{ "index" => 0, "filename" => "a.pdf", "mime" => "application/pdf",
                            "size" => 1234, "downloadable" => false, "requires_plan" => "pro" }]
      ) })
    end
    msg = @client.message(ADDR, "m1")
    assert_equal "/v1/inboxes/nepu%2Bsignup%40linsal.site/messages/m1", s.requests[0].path
    assert_equal "hi", msg.text
    att = msg.attachments[0]
    assert_equal [0, "a.pdf", "application/pdf", 1234, "pro"], [att.index, att.filename, att.mime, att.size, att.requires_plan]
    refute att.downloadable?
  end

  def test_download_attachment_refuses_without_a_request_when_the_plan_forbids_it
    s = serve { [200, {}, "x"] }
    att = BestTempmail::Attachment.new("index" => 0, "filename" => "a.pdf", "downloadable" => false, "requires_plan" => "pro")
    error = assert_raises(BestTempmail::Error) { @client.download_attachment(ADDR, "m1", att) }
    assert_match(/a\.pdf.*pro/, error.message)
    assert_empty s.requests
  end

  def test_download_attachment_uses_the_servers_index_and_reads_the_filename
    s = serve { [200, { "Content-Type" => "application/pdf", "Content-Disposition" => 'attachment; filename="inv 1+2.pdf"' }, "%PDF-1"] }
    att = BestTempmail::Attachment.new("index" => 3, "filename" => "x", "downloadable" => true)
    file = @client.download_attachment(ADDR, "m1", att)
    assert s.requests[0].path.end_with?("/attachments/3")
    assert_equal "inv 1+2.pdf", file.filename
    assert_equal "%PDF-1", file.data
    assert_raises(ArgumentError) { @client.attachment(ADDR, "m1", -1) }
  end

  def test_otp_and_links
    serve do |r|
      if r.path.end_with?("/otp")
        json(200, { "message_id" => "m1", "code" => "482913", "confidence" => "high",
                    "candidates" => [{ "code" => "482913", "score" => 9 }] })
      else
        json(200, { "message_id" => "m1", "action_url" => "https://x.com/v?t=1", "confidence" => "high",
                    "links" => [{ "url" => "https://trk.com/c", "unwrapped_url" => "https://x.com/v?t=1", "type" => "action" },
                                { "url" => "https://x.com/unsub", "type" => "unsubscribe" }] })
      end
    end
    assert_equal "482913", @client.otp(ADDR, "m1").code
    links = @client.links(ADDR, "m1")
    assert_equal ["https://x.com/v?t=1"], links.action_links.map(&:destination)
    assert_equal "https://x.com/unsub", links.links[1].destination
  end

  # ---------------------------------------------------------------------- waits
  #
  # The mock below REFUSES to answer the long poll. A wait that only long-polls
  # cannot pass these tests, which is the bug the GitHub Action shipped with.

  def refusing_wait(messages)
    serve do |r|
      if r.path.end_with?("/wait")
        [500, {}, "this mock refuses the long poll"]
      elsif r.path.end_with?("/otp")
        json(200, { "message_id" => "m1", "code" => "482913", "confidence" => "high", "candidates" => [] })
      else
        listing(messages)
      end
    end
  end

  def test_guard_the_mock_really_refuses_the_long_poll
    refusing_wait([SUMMARY])
    assert_raises(BestTempmail::APIError) { @client.wait(ADDR, timeout: 1) }
  end

  def test_wait_for_message_finds_mail_that_had_already_arrived
    s = refusing_wait([SUMMARY])
    msg = @client.wait_for_message(ADDR, timeout: 5)
    assert_equal "m1", msg.id
    refute(s.paths.any? { |p| p.end_with?("/wait") })
  end

  def test_wait_for_code_finds_mail_that_had_already_arrived
    s = refusing_wait([SUMMARY])
    assert_equal "482913", @client.wait_for_code(ADDR, timeout: 5)
    refute(s.paths.any? { |p| p.end_with?("/wait") })
  end

  def test_wait_for_message_long_polls_when_the_inbox_is_empty
    s = serve { |r| r.path.end_with?("/wait") ? json(200, { "message" => SUMMARY }) : listing([]) }
    assert_equal "m1", @client.wait_for_message(ADDR, timeout: 5).id
    assert_equal "5", s.requests.find { |r| r.path.end_with?("/wait") }.query["timeout"]
  end

  def test_wait_for_message_never_long_polls_when_a_filter_is_set
    calls = 0
    s = serve do |r|
      next [500, {}, "no long poll with a filter"] if r.path.end_with?("/wait")

      calls += 1
      listing(calls >= 2 ? [SUMMARY] : [])
    end
    msg = @client.wait_for_message(ADDR, timeout: 10, subject: "code", has_code: true)
    assert_equal "m1", msg.id
    assert_equal "code", s.requests.last.query["subject"]
    assert_equal "true", s.requests.last.query["has_code"]
    assert_equal "1", s.requests.last.query["limit"]
    refute(s.paths.any? { |p| p.end_with?("/wait") })
  end

  def test_a_short_429_during_a_wait_pauses_and_keeps_waiting
    waits = 0
    serve do |r|
      next listing([]) unless r.path.end_with?("/wait")

      waits += 1
      next json(429, { "error" => "Too many concurrent wait requests." }, "Retry-After" => "1") if waits == 1

      json(200, { "message" => SUMMARY })
    end
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_equal "m1", @client.wait_for_message(ADDR, timeout: 10).id
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :>=, 0.9
    assert_equal 2, waits
  end

  def test_a_long_429_during_a_wait_raises_at_once
    serve do |r|
      next listing([]) unless r.path.end_with?("/wait")

      json(429, { "error" => "Daily limit reached." }, "Retry-After" => "3600")
    end
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(BestTempmail::APIError) { @client.wait_for_message(ADDR, timeout: 10) }
    assert_equal 429, error.status
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
  end

  def test_wait_rejects_paging_options
    serve { listing([]) }
    assert_raises(ArgumentError) { @client.wait_for_message(ADDR, limit: 5) }
  end

  def test_timeout_is_honoured_across_several_long_polls
    s = serve { |r| r.path.end_with?("/wait") ? json(200, { "message" => nil, "timed_out" => true }) : listing([]) }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(BestTempmail::NoMessageError) { @client.wait_for_message(ADDR, timeout: 2.5) }
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    assert_operator elapsed, :>=, 2.4
    assert_operator s.paths.count { |p| p.end_with?("/wait") }, :>, 1
  end

  def test_filtered_wait_raises_no_message_on_timeout
    serve { listing([]) }
    assert_raises(BestTempmail::NoMessageError) { @client.wait_for_message(ADDR, timeout: 1, from: "nobody") }
  end

  def test_wait_for_code_raises_when_no_code_could_be_extracted
    serve do |r|
      r.path.end_with?("/otp") ? json(200, { "message_id" => "m1", "code" => nil, "confidence" => "none", "candidates" => [] }) : listing([SUMMARY])
    end
    error = assert_raises(BestTempmail::ExtractionError) { @client.wait_for_code(ADDR, timeout: 2) }
    assert_equal "m1", error.message_id
    assert_nil @client.wait_for_otp(ADDR, timeout: 2).code
  end

  def test_wait_for_action_url_raises_when_no_link_is_clear
    serve do |r|
      r.path.end_with?("/links") ? json(200, { "message_id" => "m1", "action_url" => nil, "confidence" => "none", "links" => [] }) : listing([SUMMARY])
    end
    assert_raises(BestTempmail::ExtractionError) { @client.wait_for_action_url(ADDR, timeout: 2) }
  end

  def test_raw_wait_clamps_to_the_server_maximum
    s = serve { json(200, { "message" => SUMMARY }) }
    @client.wait(ADDR, timeout: 500)
    assert_equal "55", s.requests[0].query["timeout"]
  end

  # --------------------------------------------------------------------- errors

  def test_error_classification_and_details
    serve { json(429, { "error" => "Slow down.", "request_id" => "req_1", "upgrade" => "https://x/pricing" }, "Retry-After" => "30") }
    error = assert_raises(BestTempmail::APIError) { @client.usage }
    assert error.rate_limited?
    assert_equal 30, error.retry_after
    assert_equal "req_1", error.request_id
    assert_equal "https://x/pricing", error.upgrade
    assert_match(/429: Slow down\./, error.message)
  end

  def test_each_status_helper
    { 401 => :unauthorized?, 402 => :payment_required?, 404 => :not_found?, 429 => :rate_limited? }.each do |code, helper|
      e = BestTempmail::APIError.new(status: code, message: "x")
      assert e.public_send(helper), "#{code} should be #{helper}"
    end
  end

  def test_non_json_error_body_still_produces_a_useful_message
    serve { [502, { "X-Request-ID" => "edge-9" }, "<html>Bad Gateway</html>"] }
    error = assert_raises(BestTempmail::APIError) { @client.health }
    assert_match(/Bad Gateway/, error.message)
    assert_equal "edge-9", error.request_id
  end

  # ------------------------------------------------------------------ the key

  def test_key_is_sent_and_a_keyless_client_sends_none
    s = serve { json(200, { "plan" => "free", "paid" => false }) }
    @client.usage
    assert_equal "test-key-0000", s.requests[0].headers["x-api-key"]
    BestTempmail::Client.new(base_url: s.url).usage
    refute s.requests[1].headers.key?("x-api-key")
    assert_match(/best-tempmail-ruby/, s.requests[0].headers["user-agent"])
  end

  def test_the_key_never_reaches_anything_printable
    serve { json(200, {}) }
    refute_includes @client.inspect, "test-key-0000"
    refute_includes @client.to_s, "test-key-0000"
  end

  # --------------------------------------------------------------- timestamps

  def test_space_timestamps_are_utc_whatever_the_local_zone
    old = ENV["TZ"]
    ENV["TZ"] = "Asia/Karachi"
    inbox = BestTempmail::Inbox.new("created_at" => "2026-11-17 14:03:38", "expires_at" => nil)
    assert_equal Time.utc(2026, 11, 17, 14, 3, 38), inbox.created_at
    assert inbox.created_at.utc?
    assert_nil inbox.expires_at
  ensure
    ENV["TZ"] = old
  end

  def test_garbage_timestamp_raises
    assert_raises(BestTempmail::Error) { BestTempmail::Timestamp.parse("yesterday") }
  end
end

class WebhookTest < Minitest::Test
  SECRET = "whsec_test"
  BODY = '{"event":"message.received","timestamp":1766829600,"address":"a@b.site","message":{"id":"m1","subject":"Hi"}}'

  def sign(ts, body = BODY, secret = SECRET)
    "v1,#{[OpenSSL::HMAC.digest('SHA256', secret, "#{ts}.#{body}")].pack('m0')}"
  end

  def headers(ts = Time.now.to_i, sig = nil) = { "X-BTM-Timestamp" => ts.to_s, "X-BTM-Signature" => sig || sign(ts) }

  def test_accepts_a_genuine_delivery
    event = BestTempmail::Webhook.parse(secret: SECRET, headers: headers, body: BODY)
    assert_equal "a@b.site", event.address
    assert_equal "Hi", event.message.subject
  end

  def test_accepts_rack_env_and_lowercase_headers
    ts = Time.now.to_i
    BestTempmail::Webhook.parse(secret: SECRET, body: BODY,
                                headers: { "HTTP_X_BTM_TIMESTAMP" => ts.to_s, "HTTP_X_BTM_SIGNATURE" => sign(ts) })
    BestTempmail::Webhook.parse(secret: SECRET, body: BODY,
                                headers: { "x-btm-timestamp" => ts.to_s, "x-btm-signature" => sign(ts) })
  end

  def test_rejects_a_tampered_body
    assert_raises(BestTempmail::InvalidSignatureError) do
      BestTempmail::Webhook.parse(secret: SECRET, headers: headers, body: BODY.sub("Hi", "Ho"))
    end
  end

  def test_rejects_the_wrong_secret_and_missing_headers
    assert_raises(BestTempmail::InvalidSignatureError) { BestTempmail::Webhook.parse(secret: "other", headers: headers, body: BODY) }
    assert_raises(BestTempmail::InvalidSignatureError) { BestTempmail::Webhook.parse(secret: SECRET, headers: {}, body: BODY) }
    assert_raises(BestTempmail::Error) { BestTempmail::Webhook.parse(secret: "", headers: headers, body: BODY) }
  end

  def test_rejects_a_replay_unless_the_check_is_off
    old = Time.now.to_i - 3600
    assert_raises(BestTempmail::InvalidSignatureError) { BestTempmail::Webhook.parse(secret: SECRET, headers: headers(old), body: BODY) }
    BestTempmail::Webhook.parse(secret: SECRET, headers: headers(old), body: BODY, tolerance: 0)
  end

  def test_accepts_a_bare_signature_without_the_version_prefix
    ts = Time.now.to_i
    BestTempmail::Webhook.parse(secret: SECRET, headers: headers(ts, sign(ts).sub("v1,", "")), body: BODY)
  end
end
