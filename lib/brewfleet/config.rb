require "yaml"
require "fileutils"
require "tempfile"

module Brewfleet
  # Per-host settings: who this machine is and where the shared data lives.
  class Config
    class NotConfigured < StandardError; end

    DEFAULT_BRANCH = "brewfleet-data".freeze

    attr_reader :host, :remote, :branch, :config_dir, :state_dir

    def self.dirs(env)
      home = env.fetch("HOME")
      config = File.join(env["XDG_CONFIG_HOME"] || File.join(home, ".config"), "brewfleet")
      state = File.join(env["XDG_STATE_HOME"] || File.join(home, ".local", "state"), "brewfleet")
      [config, state]
    end

    def self.load(env = ENV)
      config_dir, state_dir = dirs(env)
      path = File.join(config_dir, "config.yml")
      raise NotConfigured, "no config at #{path}; run install" unless File.exist?(path)

      data = YAML.safe_load(File.read(path)) || {}
      %w[host remote].each do |k|
        raise NotConfigured, "#{path} has no #{k}" if data[k].to_s.empty?
      end
      new(host: data["host"], remote: data["remote"], branch: data["branch"] || DEFAULT_BRANCH,
          config_dir: config_dir, state_dir: state_dir)
    end

    def self.write(env, host:, remote:, branch: DEFAULT_BRANCH)
      config_dir, = dirs(env)
      FileUtils.mkdir_p(config_dir)
      path = File.join(config_dir, "config.yml")
      tmp = "#{path}.tmp#{Process.pid}"
      File.write(tmp, { "host" => host, "remote" => remote, "branch" => branch }.to_yaml)
      File.rename(tmp, path)
      path
    end

    def initialize(host:, remote:, branch:, config_dir:, state_dir:)
      @host = host
      @remote = remote
      @branch = branch
      @config_dir = config_dir
      @state_dir = state_dir
    end

    def data_dir = File.join(state_dir, "data")

    def os = RUBY_PLATFORM.include?("darwin") ? "macos" : "linux"
  end
end
