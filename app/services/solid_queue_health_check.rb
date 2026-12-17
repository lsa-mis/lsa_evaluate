# frozen_string_literal: true

class SolidQueueHealthCheck
  class Unhealthy < StandardError; end

  CLEANUP_KEY = 'clear_solid_queue_finished_jobs'

  def initialize(timeout: 90, workers: Integer(ENV.fetch('JOB_CONCURRENCY', 1)))
    @timeout = timeout
    @workers = workers
  end

  def call
    unless SolidQueueHealthCheckJob.queue_adapter.is_a?(ActiveJob::QueueAdapters::SolidQueueAdapter)
      raise Unhealthy, 'Solid Queue adapter required'
    end
    raise Unhealthy, 'JOB_CONCURRENCY must be positive' unless @workers.positive?

    @deadline = monotonic_time + @timeout
    SolidQueue::Record.uncached do
      wait_until_ready { process_problem }
      # A future job also exercises the dispatcher. Enqueue only once per check.
      probe = SolidQueueHealthCheckJob.set(wait: 2.seconds).perform_later(Rails.root.realpath.to_s)
      raise Unhealthy, 'Probe enqueue failed' unless probe && probe.successfully_enqueued?

      wait_until_ready { probe_problem(probe.job_id) }
      wait_until_ready { process_problem }
      probe.job_id
    end
  end

  private

  def wait_until_ready
    while (problem = yield)
      raise Unhealthy, problem if monotonic_time >= @deadline

      sleep 1
    end
  end

  def monotonic_time
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def process_problem
    cutoff = (2 * SolidQueue.process_heartbeat_interval).ago
    live = SolidQueue::Process.where(last_heartbeat_at: cutoff..).select { |row| running?(row) }
    supervisors = live.select { |row| row.kind.start_with?('Supervisor') }
    return "Expected one live supervisor, found #{supervisors.size}" unless supervisors.one?

    supervisor = supervisors.first
    return 'Supervisor does not match this release and host' unless current_supervisor?(supervisor)

    children = live.select { |row| row.supervisor_id == supervisor.id && row.hostname == supervisor.hostname }
    counts = children.map(&:kind).tally
    { 'Worker' => @workers, 'Dispatcher' => 1, 'Scheduler' => 1 }.each do |kind, expected|
      actual = counts.fetch(kind, 0)
      return "Expected #{expected} live #{kind}, found #{actual}" unless actual == expected
    end
    scheduler_problem(children.find { |row| row.kind == 'Scheduler' })
  end

  # Crashes can leave a fresh database registration behind until the next prune.
  def running?(row)
    return true unless row.hostname == Socket.gethostname

    Process.kill(0, row.pid)
    true
  rescue Errno::ESRCH
    false
  end

  def current_supervisor?(supervisor)
    return false unless supervisor.kind == 'Supervisor(fork)' && supervisor.hostname == Socket.gethostname
    return false unless File.read(SolidQueue.supervisor_pidfile).strip == supervisor.pid.to_s

    File.realpath("/proc/#{supervisor.pid}/cwd") == Rails.root.realpath.to_s
  rescue Errno::ENOENT
    false
  end

  def scheduler_problem(scheduler)
    unless Array(scheduler.metadata['recurring_schedule']).include?(CLEANUP_KEY)
      return 'Scheduler is missing the cleanup schedule'
    end

    task = SolidQueue::RecurringTask.find_by(key: CLEANUP_KEY)
    return 'Cleanup task is not registered' unless task

    due = task.previous_time
    return if due < scheduler.created_at || due > 1.minute.ago
    last_run = task.last_enqueued_time
    return if last_run && last_run >= due

    'Scheduler missed the last cleanup run'
  end

  def probe_problem(job_id)
    job = SolidQueue::Job.find_by(active_job_id: job_id)
    raise Unhealthy, "Probe #{job_id} failed" if job&.failed?

    "Probe #{job_id} did not finish" unless job&.finished?
  end
end
