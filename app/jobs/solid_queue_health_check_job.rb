# frozen_string_literal: true

# A successful Solid Queue execution is the receipt. Never send mail from a probe.
class SolidQueueHealthCheckJob < ApplicationJob
  queue_as :default

  def perform(expected_release)
    # A process started before the current symlink moved retains its old cwd.
    raise 'Solid Queue worker is running a different release' unless Dir.pwd == expected_release
  end
end
