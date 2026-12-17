# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SolidQueueHealthCheck do
  subject(:check) { described_class.new(timeout: 0, workers: 1) }

  let(:supervisor) { register('Supervisor(fork)') }
  let(:worker) { register('Worker', supervisor) }
  let(:scheduler) { register('Scheduler', supervisor, recurring_schedule: [ described_class::CLEANUP_KEY ]) }
  let(:adapter) { ActiveJob::QueueAdapters::SolidQueueAdapter.new }
  let(:error) { described_class::Unhealthy }

  def register(kind, parent = nil, **metadata)
    SolidQueue::Process.register(kind:, supervisor: parent, name: SecureRandom.hex, metadata:,
                                  hostname: Socket.gethostname, pid: Process.pid)
  end

  def run_probe
    travel 3.seconds
    SolidQueue::ScheduledExecution.dispatch_next_batch(1)
    SolidQueue::ReadyExecution.claim([ SolidQueueHealthCheckJob.queue_name ], 1, worker.id).fetch(0).perform
  end

  around do |example|
    SolidQueue::Record.transaction(requires_new: true) do
      example.run
      raise ActiveRecord::Rollback
    end
  end

  before do
    allow(SolidQueueHealthCheckJob).to receive(:queue_adapter).and_return(adapter)
    allow(SolidQueue).to receive(:supervisor_pidfile).and_return('test-supervisor.pid')
    allow(File).to receive(:read).and_call_original
    allow(File).to receive(:read).with('test-supervisor.pid').and_return(Process.pid.to_s)
    allow(File).to receive(:realpath).and_call_original
    allow(File).to receive(:realpath).with("/proc/#{Process.pid}/cwd").and_return(Rails.root.realpath.to_s)
    worker
    scheduler
    register('Dispatcher', supervisor)
    SolidQueue::RecurringTask.create!(key: described_class::CLEANUP_KEY, command: 'true',
                                      schedule: 'every hour at minute 12')
  end

  it 'rejects inline execution' do
    allow(SolidQueueHealthCheckJob).to receive(:queue_adapter).and_return(ActiveJob::QueueAdapters::InlineAdapter.new)
    expect { check.call }.to raise_error(error, /adapter required/)
  end

  it 'rejects a second supervisor before enqueueing a probe' do
    register('Supervisor(fork)')
    expect { check.call }.to raise_error(error, /one live supervisor, found 2/)
  end

  it 'rejects a supervisor working in an older release' do
    allow(File).to receive(:realpath).with("/proc/#{Process.pid}/cwd").and_return('/old')
    expect { check.call }.to raise_error(error, /release and host/)
  end

  %w[Worker Dispatcher Scheduler].each do |kind|
    it "rejects a stale #{kind} heartbeat" do
      SolidQueue::Process.find_by!(kind:).update!(last_heartbeat_at: 3.minutes.ago)
      expect { check.call }.to raise_error(error, /live #{kind}, found 0/)
    end
  end

  it 'requires the configured number of workers under the same supervisor' do
    worker.update!(supervisor_id: nil)
    expect { check.call }.to raise_error(error, /live Worker, found 0/)
  end

  it 'requires the cleanup schedule' do
    scheduler.update!(metadata: {})
    expect { check.call }.to raise_error(error, /missing the cleanup schedule/)
  end

  it 'identifies a missed cleanup after the scheduler has been running' do
    travel_to(Time.zone.local(2026, 12, 16, 16, 30)) do
      SolidQueue::Process.find_each { |process| process.update!(last_heartbeat_at: Time.current) }
      scheduler.reload.update!(created_at: 2.hours.ago)
      expect { check.call }.to raise_error(error, /missed the last cleanup/)
    end
  end

  it 'times out if a probe is enqueued but never dispatched' do
    expect { check.call }.to raise_error(error, /did not finish/)
  end

  it 'reports probe failure without waiting for timeout' do
    allow(adapter).to receive(:enqueue_at).and_wrap_original do |enqueue, job, timestamp|
      enqueue.call(job, timestamp)
      SolidQueue::Job.find(job.provider_job_id).failed_with(RuntimeError.new('failure'))
    end
    expect { check.call }.to raise_error(error, /Probe .* failed/)
  end

  it 'dispatches, claims and executes the specific delayed probe using the test queue' do
    health = described_class.new(timeout: 10, workers: 1)
    allow(health).to receive(:sleep) { run_probe }
    expect(SolidQueue::Job.find_by!(active_job_id: health.call)).to be_finished
  end

  it 'fails a probe executed by the previous release' do
    expect { SolidQueueHealthCheckJob.perform_now('/old') }.to raise_error(/different release/)
  end
end
