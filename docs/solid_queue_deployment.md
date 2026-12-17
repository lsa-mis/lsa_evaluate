# Solid Queue operations for LSA Evaluate

Each environment has one Linux host responsible for `bin/jobs`. The fork supervisor
starts one dispatcher, one scheduler and `JOB_CONCURRENCY` workers (default 1).
Each worker has three job threads. Puma serves web requests independently.

| Environment | Owner | Unit | Release directory |
| --- | --- | --- | --- |
| Staging | Hatchbox Worker process | `systemctl --user` with `evaluate-staging-jobs.service` | `/home/deploy/evaluate-staging/current` |
| Production | MiServer systemd, running as `deployer` | `systemctl` with `evaluate-jobs.service` | `/home/deployer/apps/evaluate/current` |

## Before the first start

1. Confirm `current` points to the intended release, `bin/jobs` is executable and the
   deployment user can boot Rails with the service's Ruby, bundle and credentials.
   Confirm `tmp/pids` resolves to a writable location shared across releases.
   Hatchbox links `tmp` and Capistrano links `tmp/pids`. Solid Queue uses
   `tmp/pids/solid_queue.pid` to prevent a second supervisor on that host.
2. Inspect the **deployed** Puma config, system and user services, and processes.
   Production links `config/puma.rb` to `shared/config/puma.rb`, sourced from
   `config/puma_prod.rb`. Remove any old Puma jobs plugin before starting a
   standalone service. Do not launch a second copy through a shell or cron.
3. Verify that queue, cache and cable have the tables described by
   `db/queue_schema.rb`, `db/cache_schema.rb` and `db/cable_schema.rb`.
   Provision empty databases separately. Never load those schemas over live tables.
   Staging uses database URLs and falls back to primary when a secondary URL
   is missing. Verify `solid_cache_entries` in the effective cache database,
   especially if `CACHE_DATABASE_URL` is absent. Production has four named MySQL
   databases. Give each environment its own queue database because workers poll `*`.
4. Check for old jobs, especially email. A worker will immediately pick up ready
   work. Review any backlog with the application owner before enabling processing.
   Use the restricted `/jobs` dashboard or run this from `current` in the app environment.

```bash
bin/rails runner '
  puts Rails.env
  p SolidQueue::Process.pluck(:id, :kind, :pid, :hostname, :supervisor_id, :last_heartbeat_at)
  p SolidQueue::Job.where(finished_at: nil).group(:queue_name, :class_name).count
  p failed: SolidQueue::FailedExecution.count, claimed: SolidQueue::ClaimedExecution.count
  ActiveRecord::Base.configurations.configs_for(env_name: Rails.env).each do |db|
    puts "#{db.name} max_connections=#{db.max_connections}"
  end
'
```

## Staging rollout

Keep **one** Hatchbox process named `jobs` on the Worker role. Its command is
`bin/jobs`, service type is simple, reload command is blank and restart on deploy
is enabled. Keep the web process separate. Confirm the effective service policy
as the staging deploy user.

```bash
unit=evaluate-staging-jobs.service
systemctl --user is-enabled "$unit"
systemctl --user show "$unit" -p MainPID -p Restart -p RestartUSec -p TimeoutStopUSec -p WorkingDirectory
loginctl show-user "$USER" -p Linger
```

Verify automatic restart, a stop timeout longer than the 30-second drain period,
and `Linger=yes` for boot without login. Resolve discrepancies with the host
administrator. Hatchbox owns the unit. Its restart occurs after release promotion.
[The post-deploy hook](../.hatchbox/post-deploy) checks the Worker role, release
path, unit status and queue health. Inspect the hook output even if the dashboard
reports a successful build. A failed check after promotion needs intervention.

## Production service setup on evaluateprod

An administrator installs the [reviewed unit](../config/systemd/evaluate-jobs.service)
once. It works with an existing release that already provides `bin/jobs`.
Run the following from a directory containing the reviewed file, after preflight.
Keep the installed unit root-owned. Do not give the deployer general sudo access.

```bash
sudo systemd-analyze verify config/systemd/evaluate-jobs.service
sudo install -o root -g root -m 0644 config/systemd/evaluate-jobs.service /etc/systemd/system/evaluate-jobs.service
sudo systemctl daemon-reload
sudo systemctl enable --now evaluate-jobs.service
systemctl is-enabled evaluate-jobs.service
systemctl status --no-pager evaluate-jobs.service
```

For subsequent unit changes review the installed file, reload systemd and have
the administrator restart the unit. The system service starts at boot without
user lingering. It retries after five seconds even on a clean supervisor exit.
An explicit administrator stop keeps it stopped. Investigate repeated restarts
with `sudo journalctl -u evaluate-jobs.service -n 80 --no-pager`.

After staging verification, use the normal Capistrano deployment from reviewed
`main`. [The Capistrano tasks](../lib/capistrano/tasks/solid_queue.rake) require
an enabled, active service owned by the deploy user with `Restart=always`
before publishing. A disabled or stopped unit requires administrator recovery.
After switching `current`, Capistrano sends TERM only to the verified service
main PID as its owner. The supervisor drains workers. Systemd starts a replacement
from `current`. The hook waits for a new PID, checks its working directory and
runs the probe before the deploy finishes. No sudo permission is needed to deploy.

## Verification and recovery tests

Run from the promoted physical release as the service user, with the same environment
as the unit. On MiServer use `export RAILS_ENV=production` and the deployer's asdf PATH.

```bash
cd /home/deployer/apps/evaluate/current
pid=$(systemctl show -p MainPID --value evaluate-jobs.service)
readlink -f "/proc/$pid/cwd"
pwd -P
RAILS_ENV=production timeout 150s bin/rails solid_queue:health
```

The two paths must match. On staging use the staging path, `systemctl --user`,
the staging unit and `RAILS_ENV=staging`. The health command is available starting
with this release. On earlier releases use the read-only checks above and confirm
heartbeats advance after 60 seconds.

The health command requires a fresh local supervisor matching the PID file and
release, fresh children under it, the cleanup schedule and its last due enqueue
after a one-minute grace period. It tolerates a newly started scheduler until
its first due run. A two-second delayed probe uses the environment's default
queue and must finish in the expected release. No mail is sent. Polling has a
90-second budget, with an outer timeout for boot or database stalls. Failures
exit nonzero. A backed-up queue can time out. Check job state before retrying.

During an approved **staging** window, check the following before production rollout.

1. Deploy twice. Confirm a new main PID, matching release path and passing probe
   after each deployment. Restart Puma independently and verify the jobs PID stays put.
2. With no in-flight business jobs, terminate one verified worker and check that
   the supervisor replaces it. Separately test supervisor loss and confirm systemd
   restores exactly one supervisor. Check failed and claimed jobs after each test.
3. Reboot staging in the maintenance window. Confirm the unit started at boot
   before any deploy-user login, verify heartbeats and run the probe again.
4. Check `clear_solid_queue_finished_jobs` after minute 12 of the next hour.
   Review queue depth, failed jobs, pool waits and MySQL connection usage under load.

## Connection limits

| Variable | Production | Staging | Sizing basis per process |
| --- | ---: | ---: | --- |
| `DB_POOL` | 16 | `RAILS_MAX_THREADS` or 5 | Maximum request threads |
| `QUEUE_DB_POOL` | 5 | 5 | Three job threads plus polling and heartbeat |
| `CABLE_DB_POOL` | 5 | 5 | Initial allowance for Action Cable and polling |
| `CACHE_DB_POOL` | 5 | 5 | Current cache use and asynchronous expiry |

Keep effective settings consistent across web, jobs and the deployment check.
Check URL query parameters for conflicting pool options. Puma production uses
two workers with 4–16 threads. Six processes (two web and four queue processes)
could use up to 186 connections if each opened every pool. This estimate excludes
the Puma master, consoles, deployment overlap and other applications. Allow for
additional primary users such as Action Cable callbacks. Measure pool waits
and MySQL account limits before increasing concurrency. Increasing worker processes
adds independent pools. Raising job threads requires a queue pool of at least
the thread count plus two.

## Rollback

1. Record the active revision, PID, unit settings, queue counts and prior pool
   values. Preserve the queue and review jobs that require code from the new release.
2. Restore the previous application release through Hatchbox or
   `bundle exec cap production deploy:rollback` using the updated tasks.
   Both Capistrano paths republish `current` and restart jobs and Puma.
   For a staging release that starts jobs inside Puma, stop and disable the
   Hatchbox jobs process first to avoid two supervisors. Verify the old plugin
   actually starts. Re-enable the standalone service when returning to this release.
3. Restore changed environment values and confirm the running release, process
   count, heartbeat progression and job completion. Use manual checks when the
   restored release predates the probe. Check the failed queue before retrying
   individual jobs to avoid duplicate mail.
4. To back out the initial MiServer service installation, an administrator can
   run `sudo systemctl disable --now evaluate-jobs.service`. This suspends
   processing until an owner is restored. Do not delete queue rows or schemas.
