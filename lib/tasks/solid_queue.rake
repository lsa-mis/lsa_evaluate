# frozen_string_literal: true

namespace :solid_queue do
  desc 'Verify the local supervisor, heartbeats, recurring schedule and a delayed job'
  task health: :environment do
    job_id = SolidQueueHealthCheck.new.call
    puts "Solid Queue healthy (#{Rails.env}, #{Rails.root.realpath}, probe #{job_id})"
  rescue SolidQueueHealthCheck::Unhealthy => e
    abort "Solid Queue unhealthy — #{e.message}"
  end
end
