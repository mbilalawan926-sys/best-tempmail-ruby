# frozen_string_literal: true

# Disposable email inboxes for automated tests: create a real address, wait
# for the email, and get the verification code or the link to click.
# No dependencies outside Ruby's standard library.
require_relative "best_tempmail/version"
require_relative "best_tempmail/errors"
require_relative "best_tempmail/models"
require_relative "best_tempmail/webhook"
require_relative "best_tempmail/client"
