require "time"
require "set"

module Brewfleet
  # What a run did, for the CLI and for tests.
  class Report
    LISTS = %i[added removed installed uninstalled pending gated needs_you failed held skipped stale gain].freeze
    attr_accessor :status, :error, :publish, *LISTS

    def initialize(status = :ok, error: nil)
      @status = status
      @error = error
      LISTS.each { |l| instance_variable_set("@#{l}", []) }
    end
  end

  # One machine's run: scan, journal what changed here, publish, then converge.
  class Sync
    attr_reader :config, :sources, :lookup

    # Commands whose name differs from the formula's short name.
    COMMAND_NAMES = { "ripgrep" => "rg", "kubernetes-cli" => "kubectl", "awscli" => "aws", "httpie" => "http",
                      "openssl@3" => "openssl" }.freeze
    LINUX_ONLY_SKIP = %w[cask mas].freeze

    def initialize(config:, sources:, store:, state:, journal:, clock: -> { Time.now.utc }, lookup: ->(_cmd) {},
                   brew_prefix: "/home/linuxbrew/.linuxbrew", progress: nil)
      @progress = progress
      @config = config
      @sources = sources
      @store = store
      @state = state
      @journal = journal
      @clock = clock
      @lookup = lookup
      @brew_prefix = brew_prefix
    end

    def run(interactive: false, dry_run: false)
      locked do
        next Report.new(:uninitialised) if @state.baseline.nil?

        go(interactive: interactive, dry_run: dry_run)
      end
    end

    # Shows what joining would do; writes nothing on this machine.
    def init_preview
      locked do
        prepare_init do |r, c|
          r.added = c[:to_add].map(&:key)
          r.held = c[:held].map(&:key)
          r.stale = c[:stale].map(&:key)
          r.gain = gain(c[:present], Journal.fold(@journal.events), c[:held].map(&:key)).map(&:key)
          r.skipped = skipped_now.keys
        end
      end
    end

    # Joins the fleet: journals this machine's items, holds what the fleet removed, installs what is
    # missing. Never uninstalls.
    def init_apply
      locked do
        next Report.new(:already_initialised) unless @state.baseline.nil?

        prepare_init do |r, c|
          c[:to_add].each { |i| @journal.append(:add, i) }
          @state.held = c[:held].map(&:key)
          @state.baseline = (c[:present].map(&:key) | c[:excluded_present]).sort
          @state.save
          r.added = c[:to_add].map(&:key)
          r.held = @state.held
          r.stale = c[:stale].map(&:key)
          publish!(r)
          fold = Journal.fold(@journal.events)
          plan = Planner.converge(fold: fold, installed: c[:present], held: @state.held, failures: @state.failures,
                                  now: @clock.call, confirmed: [], excluded: c[:excluded])
          apply_installs(platform_filter(plan.install), fold, r, interactive: false)
          finish(r)
        end
      end
    end

    # Re-adds a held item to the fleet.
    def keep(key)
      exclusively do
        next false unless @state.held.include?(key)

        kind, name = key.split(":", 2)
        @journal.append(:add, Item.new(kind: kind, name: name))
        @state.held -= [key]
        @state.save
        @store.publish("#{@config.host}: keep #{key}")
        true
      end
    end

    # Uninstalls a held item here and forgets it.
    def drop(key)
      exclusively do
        next nil unless @state.held.include?(key)

        kind, name = key.split(":", 2)
        src = source_for(kind)
        out = src ? src.uninstall(Item.new(kind: kind, name: name)) : Source::Outcome.new(:failed, "no source for #{kind}")
        if out.status == :ok
          @state.held -= [key]
          @state.baseline -= [key]
          @state.save
        end
        out
      end
    end

    # Allows exactly the removals that are currently waiting. -> keys
    def confirm
      exclusively do
        keys = (@state.blocked ? @state.blocked["keys"] : []) | @state.gated
        @state.confirmed |= keys
        @state.save
        keys
      end
    end

    # Runs the block once no sync is running, and keeps syncs out meanwhile.
    def exclusively(&block)
      FileUtils.mkdir_p(@state.dir)
      File.open(File.join(@state.dir, "lock"), File::RDWR | File::CREAT) do |f|
        f.flock(File::LOCK_EX)
        block.call
      end
    end

    private

    def locked
      FileUtils.mkdir_p(@state.dir)
      File.open(File.join(@state.dir, "lock"), File::RDWR | File::CREAT) do |f|
        return Report.new(:locked) unless f.flock(File::LOCK_NB | File::LOCK_EX)

        yield
      end
    end

    # ---- run

    def go(interactive:, dry_run:)
      return Report.new(:offline) if @store.ensure! == :offline

      @store.refresh
      begin
        items = scan_all
      rescue Source::ScanFailed => e
        unless dry_run
          @state.last_error = e.message
          @state.save
        end
        return Report.new(:failed, error: e.message)
      end
      r = Report.new
      present = items.reject(&:stale)
      fold = Journal.fold(@journal.events)
      excluded = excluded_lambda
      @stale = items.select(&:stale).map(&:key)
      adds, removes = Planner.local_changes(scan: items, baseline: @state.baseline - carried_keys, fold: fold,
                                            excluded: excluded)
      r.added = adds.map(&:key)
      r.removed = removes.map { |i, _| i.key }
      effective = present

      # dnf removals are only reported, so they do not count toward the batch limit
      if removes.count { |i, _| i.kind != "dnf" } > Planner::BATCH_LIMIT && !r.removed.all? { |k| @state.confirmed.include?(k) }
        unless dry_run
          @state.blocked = { "keys" => r.removed }
          @state.save
        end
        r.status = :blocked
        return r
      end
      return dry_report(r, effective, fold, excluded) if dry_run

      adds.each { |i| @journal.append(:add, i) }
      removes.each { |i, cancels| @journal.append(:remove, i, cancels: cancels) }
      @state.baseline = (effective.map(&:key) | carried_keys).sort
      @state.blocked = nil
      @state.confirmed -= r.removed
      @state.held &= @state.baseline
      @state.save

      publish!(r)
      fold = Journal.fold(@journal.events)
      excluded = excluded_lambda
      plan = Planner.converge(fold: fold, installed: effective, held: @state.held, failures: @state.failures,
                              now: @clock.call, confirmed: @state.confirmed, excluded: excluded)
      r.pending = plan.pending
      r.gated = plan.gated.map(&:key)
      @state.gated = r.gated
      installs = platform_filter(plan.install)
      uninstalls = plan.uninstall
      unless interactive
        installs = installs.reject { |i| @state.needs_you.key?(i.key) }
        uninstalls = uninstalls.reject { |i| @state.needs_you.key?(i.key) }
      end
      apply_installs(installs, fold, r, interactive: interactive)
      apply_uninstalls(uninstalls, fold, r)
      finish(r)
    end

    def dry_report(r, effective, fold, excluded)
      plan = Planner.converge(fold: fold, installed: effective, held: @state.held, failures: @state.failures,
                              now: @clock.call, confirmed: @state.confirmed, excluded: excluded)
      r.installed = platform_filter(plan.install).map(&:key)
      r.uninstalled = plan.uninstall.map(&:key)
      r.pending = plan.pending
      r.gated = plan.gated.map(&:key)
      r
    end

    def finish(r)
      @state.confirmed &= ((@state.blocked ? @state.blocked["keys"] : []) | @state.gated)
      @state.last_run = @clock.call.utc.iso8601
      @state.last_error = nil
      @state.skipped = skipped_now.merge(unsupported_now)
      @state.save
      r.failed = @state.failures.reject { |_, v| v["unsupported"] }.keys
      r.needs_you = @state.needs_you.keys
      r.skipped = @state.skipped.keys
      r
    end

    def publish!(r)
      r.publish = @store.publish("#{@config.host}: #{r.added.size} added, #{r.removed.size} removed")
      @state.last_push = @clock.call.utc.iso8601 if %i[ok clean].include?(r.publish)
      @state.last_error = "data branch conflict: local commits are kept but not published" if r.publish == :conflict
      @state.save
    end

    # ---- scanning

    # Kinds whose source could not be read this run (App Store signed out, mas missing). Their known
    # items are carried over unchanged: neither removed nor re-added.
    CARRY_KINDS = %w[mas].freeze

    def scan_all
      baseline = @state.baseline || []
      @carry = []
      items = []
      @sources.each do |src|
        carried = src.kinds & CARRY_KINDS
        unless src.available?
          gone = baseline.select { |k| src.kinds.include?(k.split(":", 2).first) }
          if src.kinds.include?("formula")
            raise Source::ScanFailed, "brew was not found (is it on PATH?)"
          elsif !carried.any? && !gone.empty?
            raise Source::ScanFailed, "#{src.kinds.join("/")} is not available but #{gone.size} items were known"
          end

          @carry.concat(carried)
          next
        end
        found = src.scan
        src.kinds.each do |kind|
          known = baseline.count { |k| k.start_with?("#{kind}:") }
          next unless found.none? { |i| i.kind == kind }

          if carried.include?(kind) && known >= 1
            @carry << kind
          elsif known >= 3
            raise Source::ScanFailed, "#{kind} scan returned nothing, but #{known} items were known"
          end
        end
        items.concat(found)
      end
      items
    end

    def carried_keys = (@state.baseline || []).select { |k| @carry.include?(k.split(":", 2).first) }

    def exclusions = Exclusions.load(File.join(@store.dir, "exclude.yml"))

    def excluded_lambda
      x = exclusions
      ->(key) { x.excluded_key?(key, os: @config.os, host: @config.host) }
    end

    # ---- first run

    def prepare_init
      return Report.new(:offline) if @store.ensure! == :offline

      @store.refresh
      begin
        items = scan_all
      rescue Source::ScanFailed => e
        return Report.new(:failed, error: e.message)
      end
      fold = Journal.fold(@journal.events)
      excluded = excluded_lambda
      @stale = items.select(&:stale).map(&:key)
      candidates = items.reject { |i| excluded.call(i.key) }
      stale = candidates.select(&:stale)
      present = candidates.reject(&:stale)
      held = present.select do |i|
        e = fold[i.key]
        i.kind != "dnf" && e && !e.wanted? && e.removed_at
      end
      to_add = present.reject { |i| i.kind == "dnf" || held.include?(i) }
      r = Report.new
      excluded_present = items.reject(&:stale).select { |i| excluded.call(i.key) }.map(&:key)
      yield r, { present: present, stale: stale, held: held, to_add: to_add, excluded: excluded,
                 excluded_present: excluded_present }
      r
    end

    def gain(present, fold, held_keys)
      plan = Planner.converge(fold: fold, installed: present, held: held_keys, failures: {}, now: @clock.call,
                              confirmed: [], excluded: excluded_lambda)
      platform_filter(plan.install, record: false)
    end

    # ---- Linux

    def platform_filter(items, record: true)
      @skipped = {} if record
      items.select do |item|
        next false if @config.os == "linux" && LINUX_ONLY_SKIP.include?(item.kind)

        if @config.os == "linux" && item.kind == "formula"
          provided = system_command_for(item)
          if provided
            @skipped[item.key] = "provided by the system: #{provided}" if record
            next false
          end
        end
        next false unless source_for(item.kind)

        if (@stale || []).include?(item.key)
          @skipped[item.key] = "stale cask record: the app is gone; `brew uninstall --cask` it, then it installs" if record
          next false
        end

        true
      end
    end

    def system_command_for(item)
      short = item.name.split("/").last
      commands = item.bins && !item.bins.empty? ? item.bins : [COMMAND_NAMES.fetch(short, short.sub(/@.*/, ""))]
      commands.each do |cmd|
        path = @lookup.call(cmd)
        return path if path && !path.start_with?(@brew_prefix)
      end
      nil
    end

    def skipped_now = @skipped || {}

    def unsupported_now
      @state.failures.select { |_, v| v["unsupported"] }.to_h { |k, v| [k, "unsupported here: #{v["reason"]}"] }
    end

    # ---- acting

    def source_for(kind) = @sources.find { |s| s.kinds.include?(kind) && s.available? }

    def apply_installs(items, fold, r, interactive:)
      announce(items, "Installing")
      items.each_with_index do |item, n|
        step(n, items.size, "installing", item)
        out = source_for(item.kind).install(item)
        record(:install, item, fold[item.key], out, r)
        step_result(out)
      end
      verify_installs(fold, r)
    end

    # An install that exited 0 but is not found by a scan (stale record, App Store hiccup) must not
    # enter the baseline, or the next run would journal its absence as a removal.
    def verify_installs(fold, r)
      return if r.installed.empty?

      seen = scan_all.reject(&:stale).map(&:key)
      (r.installed - seen).each do |key|
        @state.baseline -= [key]
        entry = fold[key]
        @state.failures[key] = { "signature" => entry ? Planner.signature(entry) : "",
                                 "reason" => "install reported success but the item was not found afterwards",
                                 "at" => @clock.call.utc.iso8601 }
        r.installed.delete(key)
      end
      @state.save
    rescue Source::ScanFailed
      nil
    end

    def apply_uninstalls(items, fold, r)
      announce(items, "Removing")
      items.each_with_index do |item, n|
        src = source_for(item.kind)
        next unless src

        step(n, items.size, "removing", item)
        entry = fold[item.key] || fold.values.find { |e| e.item.kind == item.kind && Array(item.aliases).include?(e.item.name) }
        out = src.uninstall(item)
        record(:uninstall, item, entry, out, r)
        step_result(out)
      end
    end

    # Progress for a person at a terminal (`brewfleet apply`); unattended runs stay silent.
    def announce(items, verb)
      return if @progress.nil? || items.empty?

      @progress.call("#{verb} #{items.size} item#{items.size == 1 ? "" : "s"}. App Store apps and system-package " \
                     "casks may ask for your macOS password (a `Password:` prompt): it is for sudo, nothing else.")
    end

    def step(n, total, verb, item)
      return unless @progress

      @progress.call("[#{n + 1}/#{total}] #{verb} #{item.key}#{item.label ? " (#{item.label})" : ""} ...")
    end

    def step_result(out)
      return unless @progress

      @progress.call(out.status == :ok ? "    done" : "    #{out.status == :needs_you ? "needs you" : out.status}: #{out.reason}")
    end

    def record(action, item, entry, out, r)
      key = item.key
      case out.status
      when :ok
        action == :install ? (@state.baseline |= [key]) : (@state.baseline -= [key])
        @state.baseline.sort!
        @state.failures.delete(key)
        @state.needs_you.delete(key)
        (action == :install ? r.installed : r.uninstalled) << key
      when :needs_you
        @state.needs_you[key] = { "action" => action.to_s, "reason" => out.reason }
      else
        @state.failures[key] = { "signature" => entry ? Planner.signature(entry) : "", "reason" => out.reason,
                                 "unsupported" => out.status == :unsupported, "at" => @clock.call.utc.iso8601 }
      end
      @state.save
    end
  end
end
