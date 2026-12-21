require "helper"

def with_env(dir, extra = {})
  { "HOME" => dir, "XDG_CONFIG_HOME" => "#{dir}/cfg", "XDG_STATE_HOME" => "#{dir}/state" }.merge(extra)
end

test("config_reads_values_from_yaml") do
  tmpdir do |d|
    env = with_env(d)
    Brewfleet::Config.write(env, host: "mac-mini", remote: "git@example.com:x/y.git", branch: "data")
    c = Brewfleet::Config.load(env)
    assert_equal "mac-mini", c.host
    assert_equal "git@example.com:x/y.git", c.remote
    assert_equal "data", c.branch
    assert_equal "#{d}/cfg/brewfleet", c.config_dir
  end
end

test("config_defaults_branch_to_brewfleet_data") do
  tmpdir do |d|
    env = with_env(d)
    Brewfleet::Config.write(env, host: "h", remote: "r")
    assert_equal "brewfleet-data", Brewfleet::Config.load(env).branch
  end
end

test("data_dir_is_under_state_dir") do
  tmpdir do |d|
    env = with_env(d)
    Brewfleet::Config.write(env, host: "h", remote: "r")
    c = Brewfleet::Config.load(env)
    assert_equal "#{d}/state/brewfleet", c.state_dir
    assert_equal "#{d}/state/brewfleet/data", c.data_dir
    assert %w[macos linux].include?(c.os)
  end
end

test("missing_config_raises_Config_NotConfigured") do
  tmpdir do |d|
    assert_raises(Brewfleet::Config::NotConfigured) { Brewfleet::Config.load(with_env(d)) }
  end
end

test("xdg_vars_default_under_home") do
  tmpdir do |d|
    env = { "HOME" => d }
    Brewfleet::Config.write(env, host: "h", remote: "r")
    assert_equal "#{d}/.config/brewfleet", Brewfleet::Config.load(env).config_dir
    assert_equal "#{d}/.local/state/brewfleet", Brewfleet::Config.load(env).state_dir
  end
end

test("utf8_is_read_correctly_without_a_locale") do
  # launchd and systemd start us with no LANG: Ruby would then read brew's UTF-8 output as US-ASCII.
  lib = File.expand_path("../lib", __dir__)
  out = IO.popen({ "LC_ALL" => "C", "LANG" => nil }, [RbConfig.ruby, "-I", lib, "-e",
                 'require "brewfleet"; print Encoding.default_external.name'], &:read)
  assert_equal "UTF-8", out
end
