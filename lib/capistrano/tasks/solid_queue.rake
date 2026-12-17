# frozen_string_literal: true

namespace :solid_queue do
  desc 'Require the boot-enabled jobs unit before switching releases'
  task :preflight do
    on primary(:app) do
      execute <<~'SH'
        set -eu
        unit=evaluate-jobs.service
        systemctl is-enabled --quiet "$unit" && systemctl is-active --quiet "$unit" || { echo "Ask an admin to enable and start $unit" >&2; exit 1; }
        test "$(systemctl show -p Restart --value "$unit")" = always
        test "$(systemctl show -p User --value "$unit")" = "$(id -un)"
      SH
      execute :test, '-x', release_path.join('bin/jobs')
    end
  end

  desc 'Restart the single jobs supervisor from current'
  task restart: :preflight do
    on primary(:app) do
      # The deploy user owns the supervisor. A clean TERM triggers Restart=always.
      # Never signal PID 0 or an entire process group during a service transition.
      execute <<~'SH'
        set -eu
        unit=evaluate-jobs.service
        old_pid=$(systemctl show -p MainPID --value "$unit")
        test "$old_pid" -gt 1
        test "$(stat -c %u /proc/$old_pid)" = "$(id -u)"
        test "$(systemctl show -p Restart --value "$unit")" = always
        test "$(systemctl show -p MainPID --value "$unit")" = "$old_pid"
        kill -TERM "$old_pid"
        export unit old_pid
        timeout 75s bash -c 'until pid=$(systemctl show -p MainPID --value "$unit") && test "$pid" -gt 1 && test "$pid" != "$old_pid"; do sleep 1; done'
      SH
    end
  end

  desc 'Verify jobs on the published release'
  task :health do
    on primary(:app) do
      execute :systemctl, 'is-active', '--quiet', 'evaluate-jobs.service'
      within current_path do
        execute :test, '"$(readlink -f /proc/$(systemctl show -p MainPID --value evaluate-jobs.service)/cwd)"', '=', '"$(pwd -P)"'
        if fetch(:rollback_timestamp, nil) && !test(:test, '-f', 'lib/tasks/solid_queue.rake')
          warn 'This rollback predates the health task. Verify the jobs service and heartbeats manually.'
          next
        end

        with rails_env: fetch(:rails_env) do
          execute :timeout, '150s', :bundle, :exec, 'bin/rails', 'solid_queue:health'
        end
      end
    end
  end
end

# Both deploy and rollback publish current, but their finishing tasks differ.
before 'deploy:publishing', 'solid_queue:preflight'
after 'deploy:published', 'solid_queue:restart'
before 'deploy:finished', 'solid_queue:health'
