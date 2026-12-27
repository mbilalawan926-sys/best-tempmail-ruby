# frozen_string_literal: true

# Checks this SDK against the real API. One line per check; keeps going after
# a failure so one break cannot hide the rest. Exit code 1 if anything failed.
#
#   BTM_API_KEY=... ruby -Ilib scripts/live_check.rb
#
# What it cannot cover: nothing here sends an email to the inbox, so code and
# link extraction on real mail are covered by the mocked tests only.
require "best_tempmail"

key = ENV["BTM_API_KEY"].to_s
abort "BTM_API_KEY is not set; refusing to run a live check that would test nothing." if key.empty?

client = BestTempmail::Client.new(api_key: key)
failures = 0
check = lambda do |name, &blk|
  detail = blk.call
  puts "PASS  #{name}#{detail.is_a?(String) ? "  (#{detail})" : ''}"
rescue StandardError => e
  failures += 1
  puts "FAIL  #{name}: #{e.class}: #{e.message}"
end
must = ->(cond, why) { raise why unless cond }

check.call("health") { must.(client.health["status"].to_s != "", "no status"); nil }
check.call("usage with a key") do
  u = client.usage
  must.(!u.plan.to_s.empty?, "no plan")
  "plan #{u.plan}"
end
check.call("the key is not in inspect") { must.(!client.inspect.include?(key), "key leaked"); nil }

inbox = nil
check.call("create inbox") do
  inbox = client.create_inbox
  must.(inbox.address.include?("@"), "bad address")
  must.(inbox.expires_at.nil? || inbox.expires_at > Time.now.utc, "expiry is in the past: UTC parsing is wrong")
  inbox.address
end
exit 1 unless inbox

check.call("domains") { must.(client.domains.any?, "empty"); nil }
check.call("inbox info") { must.(client.inbox(inbox.address).address == inbox.address, "mismatch"); nil }
check.call("empty listing") { must.(client.list_messages(inbox.address).messages.empty?, "not empty"); nil }
check.call("every search filter is accepted") do
  list = client.list_messages(inbox.address, from: "a", subject: "b", q: "c", to: "+x", body: "d",
                                             exclude_from: "e", exclude_subject: "f", attachment_name: "g",
                                             attachment_type: "pdf", has_attachments: false, has_code: true,
                                             has_link: false, since: Time.now.utc - 3600, order: :oldest,
                                             limit: 5)
  must.(list.messages.empty?, "unexpected messages")
  nil
end
check.call("filtered wait times out cleanly") do
  client.wait_for_message(inbox.address, timeout: 3, subject: "never")
  raise "returned a message"
rescue BestTempmail::NoMessageError
  nil
end
check.call("unfiltered wait honours a timeout above 55s") do
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  begin
    client.wait_for_message(inbox.address, timeout: 70)
    raise "returned a message"
  rescue BestTempmail::NoMessageError
    waited = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    must.(waited >= 69, "gave up after #{waited.round(1)}s")
    format("waited %.1fs across multiple long polls, then reported nothing", waited)
  end
end
check.call("unknown message is a 404") do
  client.message(inbox.address, "nope")
  raise "no error"
rescue BestTempmail::APIError => e
  must.(e.not_found?, "got #{e.status}")
  nil
end
check.call("delete inbox") { must.(client.delete_inbox(inbox.address), "false"); nil }
check.call("delete again is not an error") { must.(client.delete_inbox(inbox.address), "false"); nil }

puts failures.zero? ? "\nALL PASSED" : "\n#{failures} FAILED"
exit(failures.zero? ? 0 : 1)
