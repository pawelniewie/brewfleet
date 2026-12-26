require "json"
require "fileutils"

module Brewfleet
  # This machine's own bookkeeping; never shared. baseline == nil means the machine
  # has not run `init`.
  class State
    FILE = "local.json".freeze
    DEFAULTS = {
      baseline: nil,  # Array<key> as of the last successful run
      held: [],       # keys the fleet removed but this machine still has
      failures: {},   # key => {signature, reason, at}
      needs_you: {},  # key => {action, reason}
      confirmed: [],  # keys the user allowed to be removed in a large batch
      blocked: nil,   # {keys:} local removals waiting for `confirm`
      gated: [],      # keys of due uninstalls waiting for `confirm`
      skipped: {},    # key => reason
      notified: "", # signature of the blocked/needs-you set last announced
      notified_at: nil, # when it was last announced
      last_run: nil, last_push: nil, last_error: nil
    }.freeze

    attr_accessor(*DEFAULTS.keys)
    attr_reader :dir

    def self.load(dir)
      path = File.join(dir, FILE)
      data = File.exist?(path) ? JSON.parse(File.read(path)) : {}
      new(dir, data)
    end

    def initialize(dir, data = {})
      @dir = dir
      DEFAULTS.each do |k, default|
        v = data.key?(k.to_s) ? data[k.to_s] : default
        instance_variable_set("@#{k}", v.dup)
      end
    end

    def save
      FileUtils.mkdir_p(@dir)
      path = File.join(@dir, FILE)
      tmp = "#{path}.tmp#{Process.pid}"
      File.write(tmp, JSON.pretty_generate(DEFAULTS.keys.to_h { |k| [k.to_s, send(k)] }))
      File.rename(tmp, path)
    end
  end
end
