require "fake_runner"

# In-memory stand-in for brew/mas/dnf.
class FakeSource
  attr_accessor :installed, :fail_scan, :unavailable, :outcomes, :on_install, :calls
  attr_reader :kinds

  def initialize(kinds, installed = [])
    @kinds = kinds
    @installed = installed
    @calls = []
    @outcomes = {}
  end

  def available? = !@unavailable

  def scan
    raise Brewfleet::Source::ScanFailed, "scan failed" if @fail_scan

    @installed.map(&:dup)
  end

  def install(item)
    @calls << [:install, item.key]
    out = @outcomes[item.key]
    return out if out

    @on_install&.call(item)
    @installed << Brewfleet::Item.new(kind: item.kind, name: item.name, label: item.label)
    Brewfleet::Source::Outcome.new(:ok)
  end

  def uninstall(item)
    @calls << [:uninstall, item.key]
    out = @outcomes[item.key]
    return out if out

    @installed.reject! { |i| i.key == item.key }
    Brewfleet::Source::Outcome.new(:ok)
  end
end

def fi(name, kind: "formula", **kw) = Brewfleet::Item.new(kind: kind, name: name, **kw)

# Several simulated hosts sharing one bare remote and one settable clock.
class Fleet
  attr_accessor :now
  attr_reader :root, :remote

  Host = Struct.new(:name, :sync, :src, :state, :journal, :store, :dir, :extra, keyword_init: true)

  def initialize(root)
    @root = root
    @now = Time.utc(2026, 12, 16, 10)
    @remote = File.join(root, "remote.git")
    Brewfleet::Shell.run(["git", "init", "-q", "--bare", "-b", "master", @remote])
    @hosts = {}
  end

  def host(name, items: [], os: "macos", lookup: ->(_) {}, kinds: %w[formula cask])
    src = FakeSource.new(kinds, items)
    extra = []
    dir = File.join(@root, name)
    build(name, dir, os, [src] + extra, src, lookup)
  end

  # Rebuild a host's Sync from files on disk, as a new process would.
  def restart(h)
    build(h.name, h.dir, h.sync.config.os, h.sync.sources, h.src, h.sync.lookup)
  end

  def build(name, dir, os, sources, src, lookup)
    store = Brewfleet::Store.new(dir: File.join(dir, "data"), remote: @remote, branch: "brewfleet-data",
                                 runner: Brewfleet::Shell.method(:run))
    cfg = Brewfleet::Config.new(host: name, remote: @remote, branch: "brewfleet-data", config_dir: File.join(dir, "cfg"),
                                state_dir: dir)
    # os is injected: Config#os reads the platform, so wrap it.
    cfg.define_singleton_method(:os) { os }
    state = Brewfleet::State.load(dir)
    store.ensure!
    journal = Brewfleet::Journal.new(store.dir, name, clock: -> { now })
    sync = Brewfleet::Sync.new(config: cfg, sources: sources, store: store, state: state, journal: journal,
                               clock: -> { now }, lookup: lookup)
    Host.new(name: name, sync: sync, src: src, state: state, journal: journal, store: store, dir: dir)
  end
end
