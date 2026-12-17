# frozen_string_literal: true

require 'active_support/core_ext/integer/time'

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot.
  config.eager_load = true

  # Full error reports are disabled and caching is turned on.
  config.consider_all_requests_local       = false
  config.action_controller.perform_caching = true

  # Ensures that a master key has been made available in either ENV["RAILS_MASTER_KEY"]
  # or in config/master.key.
  # config.require_master_key = true

  # Disable serving static files from the `/public` folder by default.
  config.public_file_server.enabled = ENV['RAILS_SERVE_STATIC_FILES'].present?

  # Compress CSS using a preprocessor.
  # config.assets.css_compressor = :sass

  # Do not fallback to assets pipeline if a precompiled asset is missed.
  # config.assets.compile = false

  # Store uploaded files on the local file system.
  config.active_storage.service = :local

  # Force all access to the app over SSL and use secure cookies.
  # HSTS is set at the reverse proxy (same as production).
  config.force_ssl = true
  config.ssl_options = { hsts: false }
  config.session_store :cookie_store, key: 'evaluate_session', secure: true

  # Logging
  config.log_level = :info
  config.log_tags  = [ :request_id ]

  if ENV['RAILS_LOG_TO_STDOUT'].present?
    logger           = ActiveSupport::Logger.new($stdout)
    logger.formatter = config.log_formatter
    config.logger    = ActiveSupport::TaggedLogging.new(logger)
  end

  # Use default logging formatter so that PID and timestamp are not suppressed.
  config.log_formatter = Logger::Formatter.new

  # Action Mailer
  host = 'https://evaluate-staging.lsa.umich.edu/'
  config.action_mailer.default_url_options = { host: host }
  config.action_mailer.raise_delivery_errors = true
  config.action_mailer.perform_caching = false
  config.action_mailer.delivery_method = :letter_opener_web
  config.action_mailer.perform_deliveries = true

  # Enable mailer previews (protected by authorization in config/initializers/mailer_previews.rb)
  config.action_mailer.show_previews = true

  # I18n
  config.i18n.fallbacks = true

  # Deprecations
  config.active_support.report_deprecations = false

  # Use Solid Cache and Solid Queue (no Redis / Sidekiq)
  config.cache_store = :solid_cache_store
  config.active_job.queue_adapter = :solid_queue
  config.solid_queue.connects_to = { database: { writing: :queue } }
  config.solid_queue.supervisor_pidfile = Rails.root.join('tmp/pids/solid_queue.pid')
  config.solid_queue.shutdown_timeout = 30.seconds
  config.active_job.queue_name_prefix = 'lsa_evaluate_staging'

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false
end
