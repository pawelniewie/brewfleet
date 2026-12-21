require "helper"
require "stringio"

def run_install(home, argv, os: "macos", extra: {})
  env = { "HOME" => home, "BREWFLEET_NO_LOAD" => "1", "BREWFLEET_OS" => os, "BREWFLEET_BREW_PREFIX" => "/opt/homebrew",
          "XDG_CONFIG_HOME" => "#{home}/.config", "XDG_STATE_HOME" => "#{home}/.local/state" }.merge(extra)
  out = StringIO.new
  code = Brewfleet::Installer.run(argv, env: env, out: out, runner: ->(a, env: {}) { Brewfleet::Result.new(true, "My-Mac.local\n", "") })
  [code, out.string]
end

test("renders_units_with_brew_prefix") do
  tmpdir do |h|
    code, = run_install(h, %w[--host mac-mini --data-remote git@x:y.git])
    assert_equal 0, code
    plist = File.read("#{h}/Library/LaunchAgents/it.brewfleet.plist")
    ["<string>/opt/homebrew/Cellar</string>", "<string>/opt/homebrew/Caskroom</string>", "<string>/Applications</string>",
     "<integer>12</integer>", "<integer>60</integer>", "#{h}/.local/bin/brewfleet", "#{h}/Library/Logs/brewfleet.log"].each do |s|
      assert plist.include?(s), "plist lacks #{s}"
    end
    assert !plist.include?("{{")
    assert_equal File.join(Brewfleet::ROOT, "bin", "brewfleet"), File.readlink("#{h}/.local/bin/brewfleet")
    assert_equal "mac-mini", Brewfleet::Config.load("HOME" => h).host
  end
end

test("renders_systemd_units_on_linux") do
  tmpdir do |h|
    run_install(h, %w[--host fedora --data-remote r], os: "linux", extra: { "BREWFLEET_BREW_PREFIX" => "/home/linuxbrew/.linuxbrew" })
    d = "#{h}/.config/systemd/user"
    assert File.read("#{d}/brewfleet.path").include?("PathChanged=/home/linuxbrew/.linuxbrew/Cellar")
    assert File.read("#{d}/brewfleet.timer").include?("OnCalendar=daily")
    assert File.read("#{d}/brewfleet.timer").include?("Persistent=true")
    assert File.read("#{d}/brewfleet.service").include?("#{h}/.local/bin/brewfleet sync --settle 30")
  end
end

test("second_run_changes_nothing") do
  tmpdir do |h|
    run_install(h, %w[--host a --data-remote r])
    before = Dir["#{h}/**/*"].select { |f| File.file?(f) }.to_h { |f| [f, File.mtime(f)] }
    _, out = run_install(h, [])
    assert out.include?("already installed"), out
    assert_equal before, Dir["#{h}/**/*"].select { |f| File.file?(f) }.to_h { |f| [f, File.mtime(f)] }
  end
end

test("keeps_existing_host_id") do
  tmpdir do |h|
    run_install(h, %w[--host mac-mini --data-remote r])
    run_install(h, [])
    assert_equal "mac-mini", Brewfleet::Config.load("HOME" => h).host
    run_install(h, %w[--host renamed])
    assert_equal "renamed", Brewfleet::Config.load("HOME" => h).host
    assert_equal "r", Brewfleet::Config.load("HOME" => h).remote
  end
end

test("host_defaults_to_lowercased_short_hostname") do
  tmpdir do |h|
    run_install(h, %w[--data-remote r])
    assert_equal "my-mac.local", Brewfleet::Config.load("HOME" => h).host
  end
end

test("first_install_without_data_remote_fails") do
  tmpdir do |h|
    code, out = run_install(h, [])
    assert_equal 2, code
    assert out.include?("--data-remote")
    assert !File.exist?("#{h}/.config/brewfleet/config.yml")
  end
end
