# best-tempmail for Ruby

Disposable email inboxes for automated tests. Create a throwaway address, wait for the
email, and get the verification code or the link to click.

No dependencies outside Ruby's standard library. Ruby 3.0 or newer.

```bash
gem install best_tempmail
```

```ruby
require "best_tempmail"

client = BestTempmail::Client.new(api_key: ENV["BTM_API_KEY"])

client.with_inbox do |inbox|
  sign_up(inbox.address)
  code = client.wait_for_code(inbox.address, subject: "verify")
  submit_code(code)
end # the inbox is deleted here, even if the block raised
```

Get a key at [best-tempmail.com/api](https://best-tempmail.com/api). Without one the free tier
applies: 3 inboxes per day per IP, and code and link extraction answer 402.

## These are real addresses on real domains

Most email-testing services are SMTP sandboxes: you point your own application's outgoing mail
at a fake server and read it back. That cannot test a signup on a site you do not control.
best-tempmail receives genuine internet mail at genuine public addresses, so a test can sign up
to a third-party service and get through its email verification.

## Waiting for mail

```ruby
msg  = client.wait_for_message(address, timeout: 60, from: "github")
code = client.wait_for_code(address, has_code: true)        # skips the welcome email
url  = client.wait_for_action_url(address, subject: "confirm")
```

Three things these helpers do that a hand-written loop usually gets wrong:

1. **They look at mail that already arrived before waiting.** The long-poll endpoint signals mail
   *arriving* and cannot see a message that landed before the call. In a test the email often
   wins the race against your next line of code. The tests here use a mock that refuses to
   answer the long poll at all, and they fail if this check is removed.
2. **With a filter they poll the listing instead of long-polling**, because the long poll cannot
   filter and a welcome email often arrives a second before the verification email.
3. **The timeout is yours, not the server's.** One long poll is capped at 55 seconds; a
   `timeout: 120` makes as many requests as it takes and really waits 120 seconds.

`wait_for_code` raises `ExtractionError` if the mail arrived but held no code, rather than
returning an empty string your test would type into the form. `wait_for_otp` returns the full
result (code, confidence, candidates) as data instead.

## Searching an inbox

Filters run on the server and combine with AND:

```ruby
client.list_messages(address,
  from: "github", subject: "verify", q: "confirm your email",
  to: "+signup",                 # plus-addressing: you+signup@...
  body: "click below",
  exclude_from: "newsletter", exclude_subject: "welcome",
  attachment_name: "invoice", attachment_type: "pdf",
  has_attachments: true, has_code: true, has_link: true,
  since: Time.now - 3600, until: Time.now,
  order: :oldest, limit: 50, offset: 0)
```

An unknown option raises `ArgumentError` straight away, so a typo cannot silently widen a
search. `list.scan_limit_reached?` tells an empty result that means "nothing matches" apart
from one that means "the search stopped looking".

## Everything else

```ruby
inbox = client.create_inbox(domain: "linsal.site", lifetime_minutes: 120, username: "qa-run")
batch = client.create_inboxes(20)              # paid plans, one per parallel worker
client.inbox(address)                          # metadata
client.delete_inbox(address)                   # safe to call twice
client.domains

msg = client.message(address, id)              # text, html, attachments
msg.attachments.each do |att|
  file = client.download_attachment(address, msg.id, att)   # checks the plan first
  File.binwrite(file.filename, file.data)
end

client.otp(address, id)                        # code, confidence, candidates
client.links(address, id).action_links

client.usage                                   # plan, hourly quota, subscription
```

## Webhooks

```ruby
client.register_webhook("https://example.com/hooks/tempmail")   # returns the secret once

# in your endpoint, with the RAW body:
event = BestTempmail::Webhook.parse(secret: ENV["BTM_WEBHOOK_SECRET"],
                                    headers: request.env, body: request.body.read)
event.address
event.message.subject
```

`parse` raises `InvalidSignatureError` for a bad signature or a delivery older than five
minutes. Without this check anyone who learns the URL could post fake codes to your app.

## Errors

Every non-2xx response raises `BestTempmail::APIError` with `status`, `request_id`, `upgrade`
and `retry_after`, plus `not_found?`, `rate_limited?`, `payment_required?` and
`unauthorized?`. A wait that times out raises `BestTempmail::NoMessageError`.

## Your key stays out of logs

`Client#inspect` never shows the key, because test frameworks print objects when a test fails
and CI logs are not private. Read it from the environment rather than writing it in code.

## Development

```bash
rake          # mocked tests
rake live     # against the real API, needs BTM_API_KEY
```

MIT licensed.
