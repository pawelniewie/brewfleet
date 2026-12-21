require "helper"
require "fake_runner"
require "json"

FIX = File.expand_path("fixtures", __dir__)
def fixture(n) = File.read(File.join(FIX, n))

def brew_source(runner, dir, interactive: false)
  apps = File.join(dir, "Applications")
  FileUtils.mkdir_p(apps)
  FileUtils.touch(File.join(apps, "1Password.app")) # Linear.app is missing
  FileUtils.touch(File.join(apps, "Renamed.app")) # installed under its target name, not Original.app
  Brewfleet::Source::Brew.new(runner: runner, prefix: dir, app_dirs: [apps], interactive: interactive)
end

def info_runner
  FakeRunner.new(["brew", "info", "--json=v2", "--installed"] => FakeRunner.ok(fixture("brew_info.json")),
                 ["brew", "info", "--json=v2", "--cask"] => ->(argv, _) {
                   cask = JSON.parse(fixture("brew_info.json"))["casks"].find { |c| c["token"] == argv.last }
                   FakeRunner.ok(JSON.generate("casks" => [cask].compact))
                 })
end

test("brew_scan_skips_dependencies") do
  tmpdir do |d|
    names = brew_source(info_runner, d).scan.map(&:name)
    assert !names.include?("oniguruma"), "dependency listed"
    assert names.include?("jq")
  end
end

test("brew_scan_keeps_tap_qualified_names_and_aliases") do
  tmpdir do |d|
    items = brew_source(info_runner, d).scan
    heroku = items.find { |i| i.name == "heroku/brew/heroku" }
    assert heroku, "tap-qualified name missing"
    assert_equal ["heroku-cli"], heroku.aliases
    assert_equal ["rg-old"], items.find { |i| i.name == "ripgrep" }.aliases
    assert_equal ["gpgtools"], items.find { |i| i.name == "gpg-suite" }.aliases
  end
end

test("brew_scan_raises_on_nonzero_exit") do
  tmpdir do |d|
    r = FakeRunner.new(["brew"] => FakeRunner.fail("boom"))
    assert_raises(Brewfleet::Source::ScanFailed) { brew_source(r, d).scan }
  end
end

test("brew_scan_raises_on_invalid_json") do
  tmpdir do |d|
    r = FakeRunner.new(["brew"] => FakeRunner.ok("not json"))
    assert_raises(Brewfleet::Source::ScanFailed) { brew_source(r, d).scan }
  end
end

test("formula_bins_come_from_cellar") do
  tmpdir do |d|
    FileUtils.mkdir_p(File.join(d, "Cellar/ripgrep/14/bin"))
    FileUtils.touch(File.join(d, "Cellar/ripgrep/14/bin/rg"))
    items = brew_source(info_runner, d).scan
    assert_equal ["rg"], items.find { |i| i.name == "ripgrep" }.bins
    assert_equal [], items.find { |i| i.name == "jq" }.bins
  end
end

test("cask_with_missing_app_is_stale") do
  tmpdir do |d|
    items = brew_source(info_runner, d).scan
    assert items.find { |i| i.name == "linear" }.stale
    assert !items.find { |i| i.name == "1password" }.stale
    assert !items.find { |i| i.name == "renamed" }.stale, "an app installed under its target name is present"
    assert !items.find { |i| i.name == "some-cli" }.stale, "binary-only cask must never be stale"
  end
end

test("pkg_cask_is_flagged_and_uninstall_not_attempted_unattended") do
  tmpdir do |d|
    runner = info_runner
    src = brew_source(runner, d)
    gpg = src.scan.find { |i| i.name == "gpg-suite" }
    assert gpg.needs_password
    out = src.uninstall(gpg)
    assert_equal :needs_you, out.status
    assert runner.calls.none? { |argv, _| argv[1] == "uninstall" }, "brew uninstall must not run"
  end
end

test("install_of_unknown_pkg_cask_checks_artifacts_first") do
  tmpdir do |d|
    runner = info_runner
    out = brew_source(runner, d).install(Brewfleet::Item.new(kind: "cask", name: "gpg-suite"))
    assert_equal :needs_you, out.status
    assert runner.calls.none? { |argv, _| argv[1] == "install" }
  end
end

test("uninstall_argv_has_no_force_or_zap") do
  tmpdir do |d|
    runner = FakeRunner.new(["brew"] => FakeRunner.ok)
    src = brew_source(runner, d)
    src.uninstall(Brewfleet::Item.new(kind: "formula", name: "jq"))
    src.uninstall(Brewfleet::Item.new(kind: "cask", name: "linear", needs_password: false))
    runner.calls.each do |argv, _|
      assert (argv & %w[--force --zap -f autoremove]).empty?, argv.inspect
    end
    assert_equal %w[brew uninstall --cask linear], runner.calls.last.first
  end
end

test("brew_calls_set_noninteractive_env_and_block_sudo") do
  tmpdir do |d|
    runner = FakeRunner.new(["brew"] => FakeRunner.ok)
    brew_source(runner, d).install(Brewfleet::Item.new(kind: "formula", name: "jq"))
    argv, env = runner.calls.last
    assert_equal %w[brew install --formula jq], argv
    assert_equal "/usr/bin/false", env["SUDO_ASKPASS"]
    assert_equal "1", env["HOMEBREW_NO_AUTO_UPDATE"]
    assert_equal "1", env["HOMEBREW_NO_INSTALL_UPGRADE"]
    assert_equal "1", env["NONINTERACTIVE"]
  end
end

test("interactive_run_does_not_block_sudo_or_pkg_casks") do
  tmpdir do |d|
    runner = FakeRunner.new(["brew"] => FakeRunner.ok)
    brew_source(runner, d, interactive: true).install(Brewfleet::Item.new(kind: "cask", name: "gpg-suite", needs_password: true))
    argv, env = runner.calls.last
    assert_equal %w[brew install --cask --adopt gpg-suite], argv
    assert !env.key?("SUDO_ASKPASS")
  end
end

test("sudo_prompt_becomes_needs_you") do
  tmpdir do |d|
    runner = FakeRunner.new(["brew"] => FakeRunner.fail("sudo: a terminal is required to read the password"))
    out = brew_source(runner, d).install(Brewfleet::Item.new(kind: "formula", name: "jq"))
    assert_equal :needs_you, out.status
  end
end

test("other_failure_is_failed_with_reason") do
  tmpdir do |d|
    runner = FakeRunner.new(["brew"] => FakeRunner.fail("Error: zzz: checksum mismatch"))
    out = brew_source(runner, d).install(Brewfleet::Item.new(kind: "formula", name: "zzz"))
    assert_equal :failed, out.status
    assert out.reason.include?("checksum mismatch")
  end
end

test("mas_parses_names_with_spaces_and_colons") do
  items = Brewfleet::Source::Mas.new(runner: FakeRunner.new(["mas", "list"] => FakeRunner.ok(fixture("mas_list.txt")))).scan
  assert_equal 5, items.size
  assert_equal "1569813296", items[0].name
  assert_equal "1Password for Safari", items[0].label
  assert_equal "Keynote: Create Presentations", items.last.label
end

test("mas_scan_failure_raises") do
  assert_raises(Brewfleet::Source::ScanFailed) do
    Brewfleet::Source::Mas.new(runner: FakeRunner.new(["mas"] => FakeRunner.fail("x"))).scan
  end
end

test("mas_install_needing_root_is_needs_you") do
  r = FakeRunner.new(["mas", "install"] => FakeRunner.fail("Error: must be run as root"))
  assert_equal :needs_you, Brewfleet::Source::Mas.new(runner: r).install(Brewfleet::Item.new(kind: "mas", name: "1")).status
end

test("dnf_scan_dedups_and_sorts") do
  r = FakeRunner.new(["dnf", "repoquery"] => FakeRunner.ok(fixture("dnf.txt")))
  assert_equal %w[bash curl kernel zsh], Brewfleet::Source::Dnf.new(runner: r).scan.map(&:name)
end

test("dnf_never_installs") do
  assert_raises(NotImplementedError) { Brewfleet::Source::Dnf.new(runner: FakeRunner.new).install(nil) }
end

test("shell_returns_failure_for_missing_command") do
  r = Brewfleet::Shell.run(["/nonexistent/cmd"])
  assert !r.ok
end

test("platform_errors_are_unsupported_not_failed") do
  r = Brewfleet::Result.new(false, "", "Error: pinentry-mac: This formula requires macOS.\n")
  assert_equal :unsupported, Brewfleet::Source.outcome(r).status
  r = Brewfleet::Result.new(false, "", "Error: apfel: The arm64 architecture is required for this software.\n")
  assert_equal :unsupported, Brewfleet::Source.outcome(r).status
  r = Brewfleet::Result.new(false, "", "Error: no such formula\n")
  assert_equal :failed, Brewfleet::Source.outcome(r).status
end

test("interactive_mas_and_brew_say_why_sudo_asks_for_a_password") do
  r = FakeRunner.new(["mas", "install"] => FakeRunner.ok)
  Brewfleet::Source::Mas.new(runner: r, interactive: true).install(Brewfleet::Item.new(kind: "mas", name: "1", label: "Todoist"))
  assert r.calls.last[1]["SUDO_PROMPT"].include?("brewfleet")
  assert r.calls.last[1]["SUDO_PROMPT"].include?("Todoist")
  r = FakeRunner.new(["mas", "install"] => FakeRunner.ok)
  Brewfleet::Source::Mas.new(runner: r).install(Brewfleet::Item.new(kind: "mas", name: "1"))
  assert r.calls.last[1]["SUDO_PROMPT"].nil?, "unattended runs never prompt"
end

test("interactive_installs_run_on_the_terminal_so_progress_is_visible") do
  seen = []
  r = ->(argv, env: {}, tty: false) { seen << [argv.first(2), tty]; Brewfleet::Result.new(true, "", "") }
  item = Brewfleet::Item.new(kind: "mas", name: "1")
  Brewfleet::Source::Mas.new(runner: r, interactive: true).install(item)
  Brewfleet::Source::Mas.new(runner: r).install(item)
  assert_equal [[%w[mas install], true], [%w[mas install], false]], seen
end

test("shell_tty_mode_passes_the_exit_status_through") do
  ok = Brewfleet::Shell.run(%w[true], tty: true)
  bad = Brewfleet::Shell.run(%w[false], tty: true)
  assert ok.ok
  assert !bad.ok
  assert bad.err.include?("status 1"), bad.err
end

test("failure_reason_is_the_error_line_not_the_first_progress_line") do
  r = Brewfleet::Result.new(false, "==> Fetching downloads for: cyberduck\n", "Error: cyberduck: It seems there is already an App at '/Applications/Cyberduck.app'.\n")
  out = Brewfleet::Source.outcome(r)
  assert_equal :failed, out.status
  assert out.reason.start_with?("Error: cyberduck: It seems"), out.reason
end

test("software_that_no_longer_exists_is_unsupported_not_failed") do
  [%(Warning: No available formula with the name "tflint". Did you mean flint?),
   "Error: No apps found in the App Store for ADAM ID 1659992476",
   "Error: Cask 'foo' is unavailable: No Cask with this name exists."].each do |msg|
    assert_equal :unsupported, Brewfleet::Source.outcome(Brewfleet::Result.new(false, "", msg)).status, msg
  end
end

test("cask_installs_adopt_apps_that_are_already_there") do
  r = FakeRunner.new(["brew", "install"] => FakeRunner.ok, ["brew", "info"] => FakeRunner.ok(%q({"casks":[]})))
  src = Brewfleet::Source::Brew.new(runner: r, prefix: "/x", interactive: false)
  src.install(Brewfleet::Item.new(kind: "cask", name: "vlc"))
  src.install(Brewfleet::Item.new(kind: "formula", name: "jq"))
  installs = r.calls.map(&:first).select { |a| a[1] == "install" }
  assert installs[0].include?("--adopt"), installs[0].inspect
  assert !installs[1].include?("--adopt")
end
