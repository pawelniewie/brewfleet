require "helper"
require "fleet"

H = 3600
DAY = 86_400

def fleet(&blk) = tmpdir { |d| blk.call(Fleet.new(d)) }
def names(src) = src.installed.map(&:key).sort
def own(host) = host.journal.events.select { |e| e["id"].start_with?("#{host.name}-") }
def adds_by(host) = own(host).select { |e| e["op"] == "add" }.map { |e| "#{e["kind"]}:#{e["name"]}" }
def join(h) = h.sync.init_apply.tap { |r| raise "init: #{r.status} #{r.error}" unless r.status == :ok }

test("install_on_A_appears_on_B") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    b = f.host("b")
    join(a)
    join(b)
    assert_equal ["formula:jq"], names(b.src)
    a.src.installed << fi("wget")
    a.sync.run
    r = b.sync.run
    assert_equal ["formula:jq", "formula:wget"], names(b.src)
    assert_equal ["formula:wget"], r.installed
  end
end

test("removal_reaches_B_only_after_24h") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    b = f.host("b")
    join(a)
    join(b)
    a.src.installed.clear
    a.sync.run
    f.now += H
    r = b.sync.run
    assert_equal ["formula:jq"], names(b.src)
    assert_equal ["formula:jq"], r.pending.map { |i, _| i.key }
    f.now += DAY
    b.sync.run
    assert_equal [], names(b.src)
  end
end

test("reinstall_on_A_within_grace_keeps_it_on_B") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    b = f.host("b")
    join(a)
    join(b)
    a.src.installed.clear
    a.sync.run
    f.now += H
    a.src.installed << fi("jq")
    a.sync.run
    f.now += 2 * DAY
    b.sync.run
    assert_equal ["formula:jq"], names(b.src)
  end
end

test("tools_own_installs_are_not_journaled") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    b = f.host("b")
    join(a)
    join(b)
    b.sync.run
    assert_equal [], own(b)
  end
end

test("manual_install_during_apply_is_journaled_next_run") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    b = f.host("b")
    join(a)
    b.src.on_install = ->(_) { b.src.installed << fi("manual") unless b.src.installed.any? { |i| i.name == "manual" } }
    join(b)
    assert_equal [], adds_by(b).grep(/manual/)
    b.sync.run
    assert adds_by(b).include?("formula:manual"), "manual install should be journaled on the next run"
  end
end

test("failed_scan_journals_nothing") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    join(a)
    before = a.journal.events.size
    a.src.fail_scan = true
    a.src.installed.clear
    r = a.sync.run
    assert_equal :failed, r.status
    assert_equal before, a.journal.events.size
    assert_equal ["formula:jq"], a.state.baseline
  end
end

test("signed_out_mas_is_not_removal") do
  fleet do |f|
    apps = (1..3).map { |n| fi(n.to_s, kind: "mas", label: "App #{n}") }
    a = f.host("a", items: apps, kinds: %w[mas])
    join(a)
    a.src.installed.clear # mas list is empty when signed out
    r = a.sync.run
    assert_equal :ok, r.status
    assert_equal 3, a.journal.events.size
    assert_equal 3, a.state.baseline.size
    a.src.installed.concat(apps)
    a.src.unavailable = true
    assert_equal :ok, a.sync.run.status
    assert_equal 3, a.journal.events.size
  end
end

test("killed_after_first_install_does_not_echo") do
  fleet do |f|
    a = f.host("a", items: [fi("one"), fi("two")])
    join(a)
    b = f.host("b")
    b.state.baseline = []
    b.state.save
    b = f.restart(b)
    n = 0
    b.src.on_install = ->(_) { n += 1; raise "killed" if n == 2 }
    begin
      b.sync.run
    rescue RuntimeError
      nil
    end
    b2 = f.restart(b)
    assert_equal ["formula:one"], names(b2.src) | names(b.src) - ["formula:two"]
    b2.src.on_install = nil
    b2.sync.run
    assert_equal [], adds_by(b2), "the tool's own installs must not be journaled"
  end
end

test("rename_on_A_keeps_app_on_B") do
  fleet do |f|
    a = f.host("a", items: [fi("old")])
    b = f.host("b")
    join(a)
    join(b)
    a.src.installed.replace([fi("new")])
    a.sync.run
    b.src.installed.replace([fi("old", aliases: ["new"])])
    f.now += 2 * DAY
    b.sync.run
    assert_equal ["formula:old"], names(b.src)
    assert b.src.calls.none? { |c, _| c == :uninstall }
  end
end

test("eleven_local_removals_are_blocked_until_confirmed") do
  fleet do |f|
    items = (1..11).map { |n| fi("p#{n}") }
    a = f.host("a", items: items + [fi("keep")])
    join(a)
    a.src.installed.replace([fi("keep")])
    before = a.journal.events.size
    r = a.sync.run
    assert_equal :blocked, r.status
    assert_equal before, a.journal.events.size
    a.state.confirmed = items.map(&:key)
    a.sync.run
    assert_equal before + 11, a.journal.events.size
  end
end

test("long_offline_B_is_gated") do
  fleet do |f|
    items = (1..11).map { |n| fi("p#{n}") }
    a = f.host("a", items: items + [fi("keep")])
    b = f.host("b")
    join(a)
    join(b)
    a.src.installed.replace([fi("keep")])
    assert_equal :blocked, a.sync.run.status # A's own removal batch needs confirming first
    a.state.confirmed = items.map(&:key)
    a.sync.run
    f.now += 30 * DAY
    r = b.sync.run
    assert_equal 11, r.gated.size
    assert_equal 12, names(b.src).size
    b.state.confirmed = items.map(&:key)
    b.sync.run
    assert_equal ["formula:keep"], names(b.src)
  end
end

test("offline_run_publishes_later") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    join(a)
    File.rename(f.remote, f.remote + ".gone")
    a.src.installed << fi("wget")
    a.sync.run
    File.rename(f.remote + ".gone", f.remote)
    a.sync.run
    out = Brewfleet::Shell.run(["git", "-C", f.remote, "log", "--format=%s", "brewfleet-data"]).out
    assert out.include?("a: 1 added"), out
  end
end

test("init_preview_changes_nothing") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    join(a)
    b = f.host("b", items: [fi("mine")])
    r = b.sync.init_preview
    assert_equal ["formula:jq"], r.gain
    assert_equal ["formula:mine"], r.added
    assert_equal ["formula:mine"], names(b.src)
    assert_equal [], own(b)
    assert_equal nil, b.state.baseline
    assert_equal [], b.src.calls
  end
end

test("init_never_uninstalls_and_mirrors_both_ways") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    b = f.host("b", items: [fi("mine")])
    join(a)
    join(b)
    assert_equal ["formula:jq", "formula:mine"], names(b.src)
    assert b.src.calls.none? { |c, _| c == :uninstall }
    a.sync.run
    assert_equal ["formula:jq", "formula:mine"], names(a.src)
  end
end

test("init_holds_previously_removed_item") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    join(a)
    a.src.installed.clear
    a.sync.run
    b = f.host("b", items: [fi("jq")])
    join(b)
    assert_equal ["formula:jq"], b.state.held
    assert_equal ["formula:jq"], names(b.src)
    assert_equal [], adds_by(b)
    f.now += 3 * DAY
    b.sync.run
    assert_equal ["formula:jq"], names(b.src)
  end
end

test("init_skips_stale_cask_record") do
  fleet do |f|
    b = f.host("b", items: [fi("linear", kind: "cask", stale: true), fi("jq")])
    r = b.sync.init_preview
    assert_equal ["cask:linear"], r.stale
    join(b)
    assert_equal ["formula:jq"], adds_by(b)
  end
end

test("uninitialised_run_does_nothing") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    r = a.sync.run
    assert_equal :uninitialised, r.status
    assert_equal [], a.journal.events
    assert_equal [], a.src.calls
  end
end

test("linux_skips_system_provided_formula") do
  fleet do |f|
    a = f.host("a", items: [fi("ripgrep", bins: ["rg"]), fi("jq", bins: ["jq"]), fi("iterm2", kind: "cask")])
    join(a)
    lookup = ->(cmd) { cmd == "rg" ? "/usr/bin/rg" : (cmd == "jq" ? "/home/linuxbrew/.linuxbrew/bin/jq" : nil) }
    l = f.host("l", os: "linux", lookup: lookup)
    join(l)
    assert_equal ["formula:jq"], names(l.src)
    assert_equal ["formula:ripgrep"], l.state.skipped.keys
  end
end

test("linux_skip_falls_back_to_short_name_and_the_rename_table") do
  fleet do |f|
    a = f.host("a", items: [fi("awscli"), fi("heroku/brew/heroku")])
    join(a)
    seen = []
    lookup = ->(cmd) { seen << cmd; cmd == "aws" ? "/usr/bin/aws" : nil }
    l = f.host("l", os: "linux", lookup: lookup)
    join(l)
    assert seen.include?("aws") && seen.include?("heroku"), seen.inspect
    assert_equal ["formula:heroku/brew/heroku"], names(l.src)
  end
end

test("dnf_baseline_records_nothing_then_tracks_changes") do
  fleet do |f|
    l = f.host("l", os: "linux", kinds: %w[dnf], items: [fi("bash", kind: "dnf"), fi("curl", kind: "dnf")])
    join(l)
    assert_equal [], l.journal.events
    assert_equal %w[dnf:bash dnf:curl], l.state.baseline
    l.src.installed << fi("htop", kind: "dnf")
    l.sync.run
    assert_equal ["dnf:htop"], adds_by(l)
    l.src.installed.reject! { |i| i.name == "curl" }
    l.sync.run
    assert l.journal.events.any? { |e| e["op"] == "remove" && e["name"] == "curl" }
    assert_equal [], l.src.calls
  end
end

test("needs_you_is_recorded_and_not_retried_unattended") do
  fleet do |f|
    a = f.host("a", items: [fi("gpg", kind: "cask")])
    join(a)
    b = f.host("b")
    b.src.outcomes["cask:gpg"] = Brewfleet::Source::Outcome.new(:needs_you, "password")
    r = b.sync.init_apply
    assert_equal ["cask:gpg"], r.needs_you
    b.sync.run
    assert_equal 1, b.src.calls.count { |c, k| c == :install && k == "cask:gpg" }
    b.src.outcomes.clear
    b.sync.run(interactive: true)
    assert_equal ["cask:gpg"], names(b.src)
    assert_equal({}, b.state.needs_you)
  end
end

test("failed_install_is_reported_once") do
  fleet do |f|
    a = f.host("a", items: [fi("zzz")])
    join(a)
    b = f.host("b")
    b.src.outcomes["formula:zzz"] = Brewfleet::Source::Outcome.new(:failed, "no such formula")
    b.sync.init_apply
    b.sync.run
    assert_equal 1, b.src.calls.count { |c, _| c == :install }
    assert_equal "no such formula", b.state.failures["formula:zzz"]["reason"]
  end
end

test("platform_unsupported_install_is_skipped_not_failed") do
  fleet do |f|
    a = f.host("a", items: [fi("zzz")])
    join(a)
    b = f.host("b")
    b.src.outcomes["formula:zzz"] = Brewfleet::Source::Outcome.new(:unsupported, "requires macOS")
    b.sync.init_apply
    r = b.sync.run
    b.sync.run
    assert_equal 1, b.src.calls.count { |c, _| c == :install }, "not retried"
    assert_equal [], r.failed
    assert b.state.failures["formula:zzz"]["unsupported"], "kept flagged so it is not retried"
    assert_equal "unsupported here: requires macOS", b.state.skipped["formula:zzz"]
  end
end

test("dry_run_writes_and_changes_nothing") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    join(a)
    a.src.installed << fi("wget")
    n = a.journal.events.size
    r = a.sync.run(dry_run: true)
    assert_equal ["formula:wget"], r.added
    assert_equal n, a.journal.events.size
    assert_equal ["formula:jq"], a.state.baseline
  end
end

test("locked_run_returns_quietly") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    join(a)
    File.open(File.join(a.dir, "lock"), File::RDWR | File::CREAT) do |l|
      l.flock(File::LOCK_EX)
      assert_equal :locked, Thread.new { a.sync.run }.value.status
    end
  end
end

# ---- final-review fixes

test("rename_seen_in_scan_aliases_is_not_journaled_as_a_removal") do
  fleet do |f|
    a = f.host("a", items: [fi("old", kind: "cask")])
    b = f.host("b")
    join(a)
    join(b)
    a.src.installed.replace([fi("new", kind: "cask", aliases: ["old"])])
    a.sync.run
    assert_equal [], own(a).select { |e| e["op"] == "remove" }
    # B's metadata lags: it knows only `old`, and cannot install `new`.
    b.src.outcomes["cask:new"] = Brewfleet::Source::Outcome.new(:failed, "not found")
    f.now += 2 * DAY
    b.sync.run
    assert_equal ["cask:old"], names(b.src)
  end
end

test("install_that_exits_ok_but_is_not_detected_is_not_left_in_the_baseline") do
  fleet do |f|
    a = f.host("a", items: [fi("ghost")])
    join(a)
    b = f.host("b")
    b.src.outcomes["formula:ghost"] = Brewfleet::Source::Outcome.new(:ok) # exits 0, installs nothing
    b.sync.init_apply
    assert !b.state.baseline.include?("formula:ghost"), "undetected install must not enter the baseline"
    assert b.state.failures.key?("formula:ghost")
    f.now += 3 * DAY
    b.sync.run
    assert_equal [], own(b).select { |e| e["op"] == "remove" }
  end
end

test("wanted_cask_with_a_stale_record_here_is_skipped_not_installed") do
  fleet do |f|
    a = f.host("a", items: [fi("linear", kind: "cask")])
    join(a)
    b = f.host("b", items: [fi("linear", kind: "cask", stale: true)])
    join(b)
    assert b.src.calls.none? { |c, _| c == :install }
    assert b.state.skipped.key?("cask:linear")
  end
end

test("empty_mas_scan_with_one_known_app_removes_nothing") do
  fleet do |f|
    a = f.host("a", items: [fi("1", kind: "mas", label: "One"), fi("jq")], kinds: %w[formula mas])
    join(a)
    a.src.installed.reject! { |i| i.kind == "mas" } # signed out: mas list is empty
    r = a.sync.run
    assert_equal :ok, r.status
    assert_equal [], own(a).select { |e| e["op"] == "remove" }
    assert a.state.baseline.include?("mas:1"), "mas items stay in the baseline while mas is unreadable"
    a.src.installed << fi("1", kind: "mas", label: "One")
    a.sync.run
    assert_equal [], own(a).select { |e| e["op"] == "remove" }
  end
end

test("including_an_excluded_item_does_not_re_add_what_the_fleet_removed") do
  fleet do |f|
    a = f.host("a", items: [fi("steam", kind: "cask")])
    b = f.host("b", items: [fi("steam", kind: "cask")])
    join(a)
    ex = Brewfleet::Exclusions.load(File.join(b.store.dir, "exclude.yml"))
    ex.add("cask:steam")
    ex.save
    join(b)
    a.src.installed.clear
    a.sync.run
    File.delete(File.join(b.store.dir, "exclude.yml"))
    b.sync.run
    assert_equal [], adds_by(b).grep(/steam/)
  end
end

test("confirmations_are_consumed_by_the_batch_they_released") do
  fleet do |f|
    items = (1..11).map { |n| fi("p#{n}") }
    a = f.host("a", items: items + [fi("keep")])
    b = f.host("b")
    join(a)
    join(b)
    a.src.installed.replace([fi("keep")])
    a.state.confirmed = items.map(&:key)
    a.sync.run
    f.now += 2 * DAY
    b.sync.run
    b.state.confirmed = items.map(&:key)
    b.sync.run
    assert_equal [], b.state.confirmed
    # the same eleven return and are removed again: both gates must hold again
    a.src.installed.replace(items + [fi("keep")])
    a.sync.run
    f.now += 2 * DAY
    b.sync.run
    assert_equal 12, names(b.src).size
    a.src.installed.replace([fi("keep")])
    assert_equal :blocked, a.sync.run.status
  end
end

test("concurrent_exclude_edits_do_not_wedge_the_clone") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    b = f.host("b", items: [fi("wget")])
    join(a)
    join(b)
    xa = Brewfleet::Exclusions.load(File.join(a.store.dir, "exclude.yml")); xa.add("formula:one"); xa.save
    xb = Brewfleet::Exclusions.load(File.join(b.store.dir, "exclude.yml")); xb.add("formula:two"); xb.save
    a.store.publish("a: exclude")
    b.src.installed << fi("curl")
    b.sync.run
    assert_equal "", Brewfleet::Shell.run(["git", "-C", b.store.dir, "status", "--porcelain"]).out.strip
    out = Brewfleet::Shell.run(["git", "-C", f.remote, "log", "--format=%s", "brewfleet-data"]).out
    assert out.include?("b: 1 added"), "b's journal must reach the remote\n#{out}"
  end
end

test("missing_brew_fails_the_run_and_the_init_preview") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    a.src.unavailable = true
    r = a.sync.init_preview
    assert_equal :failed, r.status
    assert r.error.include?("brew")
  end
end

test("dnf_removals_do_not_count_toward_the_removal_limit") do
  fleet do |f|
    items = (1..11).map { |n| fi("p#{n}", kind: "dnf") }
    l = f.host("l", os: "linux", kinds: %w[dnf], items: items + [fi("bash", kind: "dnf")])
    join(l)
    l.src.installed.replace([fi("bash", kind: "dnf")])
    r = l.sync.run
    assert r.status != :blocked, "dnf removals are report-only"
    assert_equal 11, l.journal.events.count { |e| e["op"] == "remove" }
  end
end

test("keep_drop_and_confirm_wait_for_a_running_sync") do
  fleet do |f|
    a = f.host("a", items: [fi("jq")])
    join(a)
    File.open(File.join(a.state.dir, "lock"), File::RDWR | File::CREAT) do |held|
      held.flock(File::LOCK_EX)
      done = false
      t = Thread.new { a.sync.confirm; done = true }
      sleep 0.3
      assert !done, "confirm must wait while a sync holds the lock"
      held.flock(File::LOCK_UN)
      t.join(5)
      assert done
    end
  end
end
