# frozen_string_literal: true

require 'rails_helper'
require 'puma/configuration'

RSpec.describe SolidQueue do
  def pool_limits(environment)
    configs = ActiveSupport::ConfigurationFile.parse(Rails.root.join('config/database.yml'))
    ActiveRecord::DatabaseConfigurations.new(configs).configs_for(env_name: environment)
      .to_h { |config| [ config.name, config.max_connections ] }
  end

  def puma_config(path, environment = 'production')
    original_env = ENV['RAILS_ENV']
    ENV['RAILS_ENV'] = environment
    config = Puma::Configuration.new(config_files: [ path ])
    allow(config).to receive(:load_plugin).and_call_original
    config.load
    config.clamp
    config
  ensure
    ENV['RAILS_ENV'] = original_env
  end

  before do
    stub_const('ENV', ENV.to_h.except('QUEUE_DB_POOL', 'DB_POOL', 'CABLE_DB_POOL', 'CACHE_DB_POOL')
                        .merge('DATABASE_URL' => 'mysql2://localhost/staging', 'JOB_CONCURRENCY' => '2',
                               'RAILS_MAX_THREADS' => '8', 'SOLID_QUEUE_IN_PUMA' => 'true'))
  end

  %w[staging production].each do |environment|
    it "keeps Puma independent of jobs in #{environment}" do
      expect(puma_config('config/puma.rb', environment)).not_to have_received(:load_plugin).with(:solid_queue)
    end

    it "loads the configured worker count and three job threads in #{environment}" do
      config = ActiveSupport::ConfigurationFile.parse(Rails.root.join('config/queue.yml'))
      expect(config.fetch(environment).fetch('workers')).to contain_exactly(
        include('threads' => 3, 'processes' => 2, 'queues' => '*')
      )
    end

    it "keeps role-specific overrides independent in #{environment}" do
      ENV.update('DB_POOL' => '20', 'QUEUE_DB_POOL' => '7', 'CABLE_DB_POOL' => '8', 'CACHE_DB_POOL' => '6')
      expect(pool_limits(environment)).to eq('primary' => 20, 'queue' => 7, 'cable' => 8, 'cache' => 6)
    end
  end

  it 'tracks staging request threads without multiplying the other pools' do
    expect(pool_limits('staging')).to eq('primary' => 8, 'queue' => 5, 'cable' => 5, 'cache' => 5)
  end

  it 'reserves two additional queue connections for polling and heartbeat' do
    config = ActiveSupport::ConfigurationFile.parse(Rails.root.join('config/queue.yml'))
    threads = config.fetch('production').fetch('workers').first.fetch('threads')
    expect(pool_limits('production').fetch('queue')).to be >= threads + 2
  end

  it 'sizes the primary pool for the separate production Puma configuration' do
    config = puma_config('config/puma_prod.rb')
    expect(pool_limits('production')).to eq('primary' => config.options[:max_threads],
                                             'queue' => 5, 'cable' => 5, 'cache' => 5)
  end

  it 'keeps the shared production Puma template independent of jobs' do
    expect(puma_config('config/puma_prod.rb')).not_to have_received(:load_plugin).with(:solid_queue)
  end
end
