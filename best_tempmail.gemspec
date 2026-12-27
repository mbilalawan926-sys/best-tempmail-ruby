# frozen_string_literal: true

require_relative "lib/best_tempmail/version"

Gem::Specification.new do |spec|
  spec.name = "best_tempmail"
  spec.version = BestTempmail::VERSION
  spec.authors = ["best-tempmail.com"]
  spec.summary = "Disposable email inboxes for automated tests: wait for the email, get the code or link."
  spec.description = "Ruby client for the best-tempmail API. Create real throwaway inboxes on public " \
                     "domains, wait for a signup email, and extract the verification code or the link " \
                     "to click. Server-side search, webhooks with signature checking. No dependencies."
  spec.homepage = "https://best-tempmail.com/api"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.0"
  spec.metadata = {
    "source_code_uri" => "https://github.com/mbilalawan926-sys/best-tempmail-ruby",
    "documentation_uri" => "https://best-tempmail.com/api",
    "changelog_uri" => "https://github.com/mbilalawan926-sys/best-tempmail-ruby/blob/main/CHANGELOG.md"
  }
  spec.files = Dir["lib/**/*.rb"] + %w[README.md CHANGELOG.md LICENSE]
  spec.require_paths = ["lib"]
end
