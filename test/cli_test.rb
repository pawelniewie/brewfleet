require "helper"
require "fleet"
require "stringio"

# A CLI wired to a shared bare remote and fake sources.
class CliEnv
  attr_reader :src, :env, :clock_value

  def initialize(root, remote, host, items: [], os: nil)
    @root = root
    @src = FakeSource.new(%w[formula cask], items)
    @env = { "HOME" => root, "XDG_CONFIG_HOME" => "#{root}/cfg-#{host}", "XDG_STATE_HOME" => "#{root}/state-#{host}" }
    Brewfleet::Config.write(@env, host: host, remote: remote)
    @now = Time.utc(2026, 12, 16, 10)
    @ran = []
  end

  attr_writer :now

  def run(*argv)
    out = StringIO.new
    code = Brewfleet::CLI.run(argv, env: @env, out: out, sources: [@src], clock: -> { @now },
                                    runner: ->(a, env: {}, **) { a.first == "osascript" ? (@ran << a; Brewfleet::Result.new(true, "", "")) : Brewfleet::Shell.run(a, env: env) },
                                    lookup: ->(_) {}, sleep: ->(_) {})
    [code, out.string]
  end

  def notifications = @ran
end

def bare(root)
  r = File.join(root, "remote.git")
  Brewfleet::Shell.run(["git", "init", "-q", "--bare", "-b", "master", r])
  r
end

test("status_lists_pending_needs_you_held_skipped_and_blocked") do
  tmpdir do |d|
    c = CliEnv.new(d, bare(d), "a", items: [fi("jq"), fi("held-one")])
    c.run("init", "--apply")
    st = Brewfleet::State.load("#{d}/state-a/brewfleet")
    st.needs_you = { "cask:gpg" => { "reason" => "password" } }
    st.held = ["formula:held-one"]
    st.skipped = { "formula:ripgrep" => "provided by the system: /usr/bin/rg" }
    st.blocked = { "keys" => ["formula:x"] }
    st.save
    code, out = c.run("status")
    assert_equal 0, code
    ["needs you", "cask:gpg: password", "held", "formula:held-one", "skipped", "formula:ripgrep", "blocked local removals", "formula:x"].each do |s|
      assert out.include?(s), "missing #{s.inspect} in\n#{out}"
    end
  end
end

test("status_shows_pending_removal_with_its_due_time") do
  tmpdir do |d|
    remote = bare(d)
    a = CliEnv.new(d, remote, "a", items: [fi("jq")])
    b = CliEnv.new(d, remote, "b")
    a.run("init", "--apply")
    b.run("init", "--apply")
    a.src.installed.clear
    a.run("sync")
    _, out = b.run("status")
    assert out.include?("pending removals"), out
    assert out.include?("formula:jq at 2026-12-17T10:00:00Z"), out
  end
end

test("log_shows_who_and_when") do
  tmpdir do |d|
    c = CliEnv.new(d, bare(d), "a", items: [fi("jq"), fi("wget")])
    c.run("init", "--apply")
    _, out = c.run("log", "jq")
    assert out.include?("2026-12-16T10:00:00Z  a  add  formula:jq"), out
    assert !out.include?("wget"), out
  end
end

test("keep_journals_add_and_clears_hold") do
  tmpdir do |d|
    remote = bare(d)
    a = CliEnv.new(d, remote, "a", items: [fi("jq")])
    a.run("init", "--apply")
    a.src.installed.clear
    a.run("sync")
    b = CliEnv.new(d, remote, "b", items: [fi("jq")])
    b.run("init", "--apply")
    code, = b.run("keep", "jq")
    assert_equal 0, code
    assert_equal [], Brewfleet::State.load("#{d}/state-b/brewfleet").held
    _, out = b.run("log", "jq")
    assert out.lines.any? { |l| l.include?("  b  add") }, out
  end
end

test("drop_uninstalls_and_clears_hold") do
  tmpdir do |d|
    remote = bare(d)
    a = CliEnv.new(d, remote, "a", items: [fi("jq")])
    a.run("init", "--apply")
    a.src.installed.clear
    a.run("sync")
    b = CliEnv.new(d, remote, "b", items: [fi("jq")])
    b.run("init", "--apply")
    code, = b.run("drop", "formula:jq")
    assert_equal 0, code
    assert_equal [], b.src.installed
    assert_equal [], Brewfleet::State.load("#{d}/state-b/brewfleet").held
  end
end

test("confirm_releases_exactly_the_blocked_set") do
  tmpdir do |d|
    items = (1..11).map { |n| fi("p#{n}") } + [fi("keep")]
    c = CliEnv.new(d, bare(d), "a", items: items)
    c.run("init", "--apply")
    c.src.installed.replace([fi("keep")])
    code, = c.run("sync")
    assert_equal 1, code
    c.src.installed << fi("extra") # later changes are not covered by the confirmation
    _, out = c.run("confirm")
    assert out.include?("confirmed 11"), out
    code, = c.run("sync")
    assert_equal 0, code
    _, log = c.run("log")
    assert_equal 11, log.lines.count { |l| l.include?("  remove  ") }
  end
end

test("ambiguous_name_is_rejected") do
  tmpdir do |d|
    c = CliEnv.new(d, bare(d), "a", items: [fi("iterm2"), fi("iterm2", kind: "cask")])
    c.run("init", "--apply")
    code, out = c.run("exclude", "iterm2")
    assert_equal 2, code
    assert out.include?("ambiguous"), out
    code, = c.run("exclude", "cask:iterm2")
    assert_equal 0, code
  end
end

test("exclude_works_before_init_and_is_respected_by_init") do
  tmpdir do |d|
    c = CliEnv.new(d, bare(d), "a", items: [fi("game"), fi("jq")])
    code, = c.run("exclude", "formula:game")
    assert_equal 0, code
    _, out = c.run("init")
    assert out.include?("formula:jq"), out
    assert !out.include?("formula:game"), out
    c.run("init", "--apply")
    _, log = c.run("log")
    assert !log.include?("game"), log
  end
end

test("builtin_exclusions_cannot_be_included") do
  tmpdir do |d|
    c = CliEnv.new(d, bare(d), "a")
    code, out = c.run("include", "formula:git")
    assert_equal 2, code
    assert out.include?("always excluded"), out
  end
end

test("notification_not_repeated") do
  tmpdir do |d|
    c = CliEnv.new(d, bare(d), "a", items: [fi("x")])
    c.run("init", "--apply")
    st = Brewfleet::State.load("#{d}/state-a/brewfleet")
    st.needs_you = { "cask:gpg" => { "reason" => "password" } }
    st.save
    Brewfleet::Config.load(c.env).tap { |cfg| cfg.define_singleton_method(:os) { "macos" } }
    2.times { Brewfleet::Notify.maybe(Brewfleet::State.load("#{d}/state-a/brewfleet"), os: "macos", runner: ->(a, env: {}) { c.notifications << a; Brewfleet::Result.new(true, "", "") }) }
    assert_equal 1, c.notifications.size
  end
end

test("notification_repeats_daily_while_unresolved") do
  tmpdir do |d|
    c = CliEnv.new(d, bare(d), "a", items: [fi("x")])
    c.run("init", "--apply")
    st = Brewfleet::State.load("#{d}/state-a/brewfleet")
    st.needs_you = { "mas:1" => { "reason" => "password" }, "mas:2" => { "reason" => "password" } }
    st.save
    runner = ->(a, env: {}) { c.notifications << a; Brewfleet::Result.new(true, "", "") }
    t0 = Time.utc(2026, 12, 26, 8, 0, 0)
    [t0, t0 + 3600, t0 + 25 * 3600].each do |now|
      Brewfleet::Notify.maybe(Brewfleet::State.load("#{d}/state-a/brewfleet"), os: "macos", runner: runner, now: now)
    end
    assert_equal 2, c.notifications.size
    text = c.notifications.last.join(" ")
    assert text.include?("2 items"), text
    assert text.include?("brewfleet apply"), text
  end
end

test("sync_status_line_carries_a_timestamp") do
  tmpdir do |d|
    c = CliEnv.new(d, bare(d), "a", items: [fi("x")])
    c.run("init", "--apply")
    _code, out = c.run("sync")
    assert out.match?(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ status: ok$/), out
  end
end

test("sync_reports_not_initialised_and_exits_zero") do
  tmpdir do |d|
    c = CliEnv.new(d, bare(d), "a", items: [fi("x")])
    code, out = c.run("sync")
    assert_equal 0, code
    assert out.include?("uninitialised"), out
  end
end

test("unknown_command_is_usage_error") do
  tmpdir do |d|
    code, = CliEnv.new(d, bare(d), "a").run("frobnicate")
    assert_equal 2, code
  end
end

test("status_pending_removals_skip_excluded_items") do
  tmpdir do |d|
    remote = bare(d)
    a = CliEnv.new(d, remote, "a", items: [fi("jq"), fi("wget")])
    b = CliEnv.new(d, remote, "b")
    a.run("init", "--apply")
    b.run("init", "--apply")
    a.src.installed.clear
    a.run("sync")
    b.run("exclude", "formula:jq")
    _, out = b.run("status")
    assert !out.include?("formula:jq at"), out
    assert out.include?("formula:wget at"), out
  end
end

test("sync_rescans_when_it_installed_something_so_changes_made_meanwhile_are_not_lost") do
  tmpdir do |d|
    remote = bare(d)
    a = CliEnv.new(d, remote, "a", items: [fi("jq"), fi("wget")])
    b = CliEnv.new(d, remote, "b")
    a.run("init", "--apply")
    b.run("init", "--apply")
    a.src.installed << fi("fresh")
    a.run("sync")
    # launchd ignores file events while we run, so a removal made during the install must be caught
    b.src.on_install = ->(_item) { b.src.installed.reject! { |i| i.name == "wget" } }
    b.run("sync")
    _, out = b.run("log", "wget")
    assert out.include?("remove  formula:wget"), out
  end
end

test("apply_says_what_it_is_doing_and_why_a_password_may_be_asked") do
  tmpdir do |d|
    remote = bare(d)
    a = CliEnv.new(d, remote, "a", items: [fi("jq")])
    b = CliEnv.new(d, remote, "b")
    a.run("init", "--apply")
    b.run("init", "--apply")
    a.src.installed << fi("todoist", label: "Todoist")
    a.run("sync")
    _, out = b.run("apply")
    assert out.include?("Installing 1 item"), out
    assert out.include?("[1/1] installing formula:todoist (Todoist)"), out
    assert out.include?("may ask for your macOS password"), out
    assert out.include?("done"), out
  end
end

test("sync_retry_forgets_recorded_failures_first") do
  tmpdir do |d|
    remote = bare(d)
    a = CliEnv.new(d, remote, "a", items: [fi("jq")])
    b = CliEnv.new(d, remote, "b")
    a.run("init", "--apply")
    b.run("init", "--apply")
    a.src.installed << fi("zzz")
    a.run("sync")
    b.src.outcomes["formula:zzz"] = Brewfleet::Source::Outcome.new(:failed, "boom")
    b.run("sync")
    b.src.outcomes["formula:zzz"] = Brewfleet::Source::Outcome.new(:unsupported, "not in Homebrew any more")
    b.run("sync")
    assert b.run("status")[1].include?("zzz: boom"), "a recorded failure is not retried"
    b.run("sync", "--retry")
    _, out = b.run("status")
    assert !out.include?("zzz: boom"), out
    assert out.include?("unsupported here: not in Homebrew any more"), out
  end
end
