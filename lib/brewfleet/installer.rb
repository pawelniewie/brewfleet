require "optparse"
require "fileutils"

module Brewfleet
  # Writes the config, links the command, renders and loads the triggers. Idempotent.
  class Installer
    def self.run(argv, env: ENV, out: $stdout, runner: Shell.method(:run))
      new(env, out, runner).run(argv)
    end

    def initialize(env, out, runner)
      @env = env
      @out = out
      @runner = runner
      @root = Brewfleet::ROOT
      @home = env.fetch("HOME")
      @changed = []
    end

    def run(argv)
      opts = {}
      OptionParser.new do |o|
        o.on("--host NAME") { |v| opts[:host] = v }
        o.on("--data-remote URL") { |v| opts[:remote] = v }
      end.parse!(argv)

      existing = begin
        Config.load(@env)
      rescue Config::NotConfigured
        nil
      end
      host = opts[:host] || existing&.host || hostname
      remote = opts[:remote] || existing&.remote
      if remote.nil? || remote.empty?
        @out.puts "brewfleet install: --data-remote URL is required on first install"
        return 2
      end
      branch = existing&.branch || Config::DEFAULT_BRANCH
      write_config(host, remote, branch)
      link_command
      os == "macos" ? install_launchd : install_systemd
      @out.puts(@changed.empty? ? "brewfleet: already installed (#{host})" : "brewfleet: installed (#{host}); changed: #{@changed.join(", ")}")
      0
    end

    private

    def os = @env["BREWFLEET_OS"] || (RUBY_PLATFORM.include?("darwin") ? "macos" : "linux")

    def hostname = @runner.call(%w[hostname -s]).out.strip.downcase

    def prefix
      return @env["BREWFLEET_BREW_PREFIX"] if @env["BREWFLEET_BREW_PREFIX"]

      r = @runner.call(%w[brew --prefix])
      return r.out.strip if r.ok && !r.out.strip.empty?

      os == "macos" ? "/opt/homebrew" : "/home/linuxbrew/.linuxbrew"
    end

    def bin = File.join(@home, ".local", "bin", "brewfleet")

    def write_config(host, remote, branch)
      config_dir, = Config.dirs(@env)
      path = File.join(config_dir, "config.yml")
      before = File.exist?(path) ? File.read(path) : nil
      Config.write(@env, host: host, remote: remote, branch: branch)
      @changed << path unless File.read(path) == before
    end

    def link_command
      target = File.join(@root, "bin", "brewfleet")
      return if File.symlink?(bin) && File.readlink(bin) == target

      FileUtils.mkdir_p(File.dirname(bin))
      FileUtils.rm_f(bin)
      File.symlink(target, bin)
      @changed << bin
    end

    def render(name)
      File.read(File.join(@root, "templates", name))
          .gsub("{{BIN}}", bin).gsub("{{PREFIX}}", prefix).gsub("{{HOME}}", @home)
    end

    # Writes the file when its content differs. -> true if it changed.
    def put(path, content)
      return false if File.exist?(path) && File.read(path) == content

      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
      @changed << path
      true
    end

    def load? = @env["BREWFLEET_NO_LOAD"] != "1"

    def install_launchd
      FileUtils.mkdir_p(File.join(@home, "Library", "Logs"))
      path = File.join(@home, "Library", "LaunchAgents", "it.brewfleet.plist")
      changed = put(path, render("it.brewfleet.plist"))
      return unless load?

      domain = "gui/#{Process.uid}"
      loaded = @runner.call(["launchctl", "print", "#{domain}/it.brewfleet"]).ok
      return if loaded && !changed

      @runner.call(["launchctl", "bootout", "#{domain}/it.brewfleet"]) if loaded
      @runner.call(["launchctl", "bootstrap", domain, path])
    end

    def install_systemd
      dir = File.join(@env["XDG_CONFIG_HOME"] || File.join(@home, ".config"), "systemd", "user")
      changed = %w[brewfleet.service brewfleet.timer brewfleet.path].map { |n| put(File.join(dir, n), render(n)) }.any?
      return unless load?

      @runner.call(%w[systemctl --user daemon-reload]) if changed
      @runner.call(%w[systemctl --user enable --now brewfleet.timer brewfleet.path])
    end
  end
end
