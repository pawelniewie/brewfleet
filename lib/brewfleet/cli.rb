require "optparse"

module Brewfleet
  class CLI
    class Usage < StandardError; end

    USAGE = <<~TEXT.freeze
      usage: brewfleet <command>
        sync [--dry-run] [--retry] [--settle S] the unattended run (--retry forgets failures first)
        apply [--retry]                       a sync that may prompt for a password
        init [--apply]                        preview, or join the fleet
        status                                what is pending, held or needs you
        log [NAME]                            history of adds and removes
        keep KEY | drop KEY                   resolve a held item
        confirm                               allow the large batch of removals waiting here
        exclude KEY [--os OS|--host HOST]     never touch KEY (here, or on that os/host)
        include KEY [--os OS|--host HOST]     undo an exclude
    TEXT

    def self.run(argv, env: ENV, out: $stdout, **deps) = new(env, out, deps).run(argv)

    def initialize(env, out, deps)
      @env = env
      @out = out
      @deps = deps
      @runner = deps[:runner] || Shell.method(:run)
    end

    def run(argv)
      cmd, *args = argv
      case cmd
      when "sync" then sync(args)
      when "apply" then apply(args)
      when "init" then init(args)
      when "status" then status
      when "log" then log(args)
      when "keep" then keep(args)
      when "drop" then drop(args)
      when "confirm" then confirm
      when "exclude" then exclusion(:add, args)
      when "include" then exclusion(:remove, args)
      else
        @out.puts USAGE
        cmd.nil? || %w[help -h --help].include?(cmd) ? 0 : 2
      end
    rescue Usage => e
      @out.puts "brewfleet: #{e.message}"
      2
    rescue Config::NotConfigured => e
      @out.puts "brewfleet: #{e.message}"
      1
    end

    private

    def config = @config ||= Config.load(@env)
    def clock = @deps[:clock] || -> { Time.now.utc }
    def state = @state ||= State.load(config.state_dir)

    def store
      @store ||= Store.new(dir: config.data_dir, remote: config.remote, branch: config.branch, runner: @runner)
    end

    def journal = @journal ||= Journal.new(store.dir, config.host, clock: clock)

    def sources(interactive)
      given = @deps[:sources]
      return given.respond_to?(:call) ? given.call(interactive) : given if given

      path = brew_path
      prefix = path ? @runner.call([path, "--prefix"], env: {}).out.strip : ""
      brew = Source::Brew.new(runner: @runner, prefix: prefix, interactive: interactive, brew: path || "brew")
      config.os == "macos" ? [brew, Source::Mas.new(runner: @runner, interactive: interactive)] : [brew, Source::Dnf.new(runner: @runner)]
    end

    def sync_for(interactive: false)
      Sync.new(config: config, sources: sources(interactive), store: store, state: state, journal: journal,
               clock: clock, lookup: @deps[:lookup] || method(:which),
               progress: interactive ? ->(msg) { @out.puts(msg); @out.flush } : nil)
    end

    BREW_LOCATIONS = %w[/opt/homebrew/bin/brew /usr/local/bin/brew /home/linuxbrew/.linuxbrew/bin/brew].freeze

    # ssh and cron sessions often lack brew on PATH.
    def brew_path = which("brew") || BREW_LOCATIONS.find { |p| File.executable?(p) }

    def which(cmd)
      @env.fetch("PATH", "").split(":").map { |d| File.join(d, cmd) }.find { |p| File.executable?(p) && !File.directory?(p) }
    end

    # ---- commands

    def sync(args)
      opts = { settle: 0 }
      parser(opts) { |o| o.on("--dry-run") { opts[:dry] = true }.on("--retry") { opts[:retry] = true }.on("--settle N", Integer) { |n| opts[:settle] = n } }.parse!(args)
      forget_failures if opts[:retry]
      (@deps[:sleep] || method(:sleep)).call(opts[:settle]) if opts[:settle].positive?
      report = sync_for.run(dry_run: opts[:dry])
      summarize(report)
      # launchd and systemd ignore file events while we run, so anything changed during a long
      # install would wait for the next scheduled run: look again when this pass changed something.
      2.times do
        break if opts[:dry] || report.status != :ok || (report.installed + report.uninstalled).empty?

        report = sync_for.run
        summarize(report)
      end
      Notify.maybe(state, os: config.os, runner: @runner, now: clock.call) unless opts[:dry]
      %i[failed blocked].include?(report.status) ? 1 : 0
    end

    def apply(args)
      opts = {}
      parser(opts) { |o| o.on("--retry") { opts[:retry] = true } }.parse!(args)
      forget_failures if opts[:retry]
      @out.puts "Checking this machine against the fleet (scans Homebrew and the App Store; can take a minute) ..."
      @out.flush
      report = sync_for(interactive: true).run(interactive: true)
      summarize(report)
      Notify.maybe(state, os: config.os, runner: @runner, now: clock.call)
      %i[failed blocked].include?(report.status) ? 1 : 0
    end

    def forget_failures
      state.failures.clear
      state.needs_you.clear
      state.save
    end

    def init(args)
      opts = {}
      parser(opts) { |o| o.on("--apply") { opts[:apply] = true } }.parse!(args)
      s = sync_for(interactive: true)
      r = opts[:apply] ? s.init_apply : s.init_preview
      @out.puts(opts[:apply] ? "Joined the fleet:" : "Preview (nothing changed):")
      list("would add to the fleet", r.added) unless opts[:apply]
      list("added to the fleet", r.added) if opts[:apply]
      list("held (the fleet removed these; `keep` or `drop` each)", r.held)
      list("stale cask records (not added)", r.stale)
      list("would be installed here", r.gain) unless opts[:apply]
      list("installed here", r.installed) if opts[:apply]
      list("skipped", r.skipped)
      list("needs you (run `brewfleet apply`)", r.needs_you)
      @out.puts "status: #{r.status}#{r.error ? " (#{r.error})" : ""}" unless r.status == :ok
      @out.puts "Run `brewfleet init --apply` to join." unless opts[:apply] || r.status != :ok
      r.status == :ok ? 0 : 1
    end

    def status
      st = state
      @out.puts "host: #{config.host} (#{config.os})"
      @out.puts(st.baseline.nil? ? "not initialised: run `brewfleet init`" : "tracking #{st.baseline.size} items")
      @out.puts "last run: #{st.last_run || "never"}   last push: #{st.last_push || "never"}"
      @out.puts "last error: #{st.last_error}" if st.last_error
      list("blocked local removals (run `brewfleet confirm`)", st.blocked ? st.blocked["keys"] : [])
      list("uninstalls waiting for `brewfleet confirm`", st.gated)
      list("needs you (run `brewfleet apply`)", st.needs_you.map { |k, v| "#{k}: #{v["reason"]}" })
      list("held (`keep` or `drop`)", st.held)
      list("failed", st.failures.reject { |_, v| v["unsupported"] }.map { |k, v| "#{k}: #{v["reason"]}" })
      list("skipped", st.skipped.map { |k, v| "#{k}: #{v}" })
      store.refresh if File.directory?(File.join(store.dir, ".git")) # offline is fine; shows what we have
      pending = pending_removals
      list("pending removals", pending.map { |i, at| "#{i.key} at #{at.utc.iso8601}" })
      0
    end

    def pending_removals
      return [] if state.baseline.nil? || !File.directory?(store.dir)

      x = Exclusions.load(File.join(store.dir, "exclude.yml"))
      excluded = ->(key) { x.excluded_key?(key, os: config.os, host: config.host) }
      installed = state.baseline.map { |k| Item.new(kind: k.split(":", 2).first, name: k.split(":", 2).last) }
      Planner.converge(fold: Journal.fold(journal.events), installed: installed, held: state.held, failures: {},
                       now: clock.call, confirmed: [], excluded: excluded).pending
    end

    def log(args)
      store.ensure!
      want = args.first
      rows = journal.events.sort_by { |e| e["at"] }.select do |e|
        want.nil? || e["name"] == want || "#{e["kind"]}:#{e["name"]}" == want
      end
      rows.each do |e|
        host = e["id"].sub(/-\d+\z/, "")
        @out.puts "#{e["at"]}  #{host}  #{e["op"]}  #{e["kind"]}:#{e["name"]}#{e["label"] ? " (#{e["label"]})" : ""}"
      end
      0
    end

    def keep(args)
      key = resolve(args.first, state.held)
      sync_for.keep(key) ? @out.puts("kept #{key}") : @out.puts("#{key} is not held")
      0
    end

    def drop(args)
      key = resolve(args.first, state.held)
      out = sync_for(interactive: true).drop(key)
      @out.puts(out&.status == :ok ? "dropped #{key}" : "could not drop #{key}: #{out&.reason || "not held"}")
      out&.status == :ok ? 0 : 1
    end

    def confirm
      keys = sync_for.confirm
      @out.puts keys.empty? ? "nothing is waiting for confirmation" : "confirmed #{keys.size} removals; run `brewfleet sync`"
      0
    end

    def exclusion(op, args)
      opts = {}
      p = parser(opts) { |o| o.on("--os OS") { |v| opts[:os] = v }.on("--host HOST") { |v| opts[:host] = v } }
      p.parse!(args)
      store.ensure!
      store.refresh
      key = resolve(args.first, known_keys, allow_new: true)
      sync_for.exclusively do
        x = Exclusions.load(File.join(store.dir, "exclude.yml"))
        begin
          x.public_send(op, key, os: opts[:os], host: opts[:host])
        rescue Exclusions::Protected => e
          raise Usage, e.message
        end
        x.save
        @out.puts "#{op == :add ? "excluded" : "included"} #{key}#{opts[:os] ? " on #{opts[:os]}" : ""}#{opts[:host] ? " on #{opts[:host]}" : ""}"
        res = store.publish("#{config.host}: #{op == :add ? "exclude" : "include"} #{key}")
        kept = Exclusions.load(File.join(store.dir, "exclude.yml")).listed?(key, os: opts[:os], host: opts[:host])
        if res == :conflict || (op == :add && !kept)
          @out.puts "not applied: a concurrent edit won, run it again"
          return 1
        end
      end
      0
    end

    # ---- helpers

    def known_keys
      (Journal.fold(journal.events).keys + (state.baseline || []) + state.held).uniq
    end

    # A full "kind:name" is taken as is when allowed; a bare name must match exactly one known key.
    def resolve(token, candidates, allow_new: false)
      raise Usage, "missing name" if token.nil? || token.empty?
      return token if token.include?(":") && (allow_new || candidates.include?(token))

      matches = candidates.select { |k| k.split(":", 2).last == token || k == token }.uniq
      raise Usage, "ambiguous #{token}: #{matches.join(", ")}" if matches.size > 1
      raise Usage, "unknown #{token}" if matches.empty?

      matches.first
    end

    def parser(_opts)
      OptionParser.new { |o| yield o }
    rescue OptionParser::ParseError => e
      raise Usage, e.message
    end

    def summarize(r)
      @out.puts "#{clock.call.utc.iso8601} status: #{r.status}#{r.error ? " (#{r.error})" : ""}"
      list("added", r.added)
      list("removed", r.removed)
      list("installed", r.installed)
      list("uninstalled", r.uninstalled)
      list("pending removals", r.pending.map { |i, at| "#{i.key} at #{at.utc.iso8601}" })
      list("waiting for confirm", r.gated)
      list("needs you", r.needs_you)
    end

    def list(title, items)
      return if items.nil? || items.empty?

      @out.puts "#{title}:"
      items.each { |i| @out.puts "  #{i}" }
    end
  end
end
