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
    assert_equal :failed, r.status
    assert_equal 3, a.journal.events.size
    a.src.installed.concat(apps)
    a.src.unavailable = true
    assert_equal :failed, a.sync.run.status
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
