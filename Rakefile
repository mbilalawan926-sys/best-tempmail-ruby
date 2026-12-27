# frozen_string_literal: true

# `rake` runs the mocked tests. `rake live` runs scripts/live_check.rb against
# the real API and needs BTM_API_KEY.
task default: :test

task :test do
  ruby "-Ilib", "-e", %q(Dir["test/*_test.rb"].sort.each { |f| require File.expand_path(f) })
end

task :live do
  ruby "-Ilib", "scripts/live_check.rb"
end
