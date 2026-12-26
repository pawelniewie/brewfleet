module Brewfleet
  # A macOS notification when something needs the user: once per change in that set, then
  # again once a day while it stays unresolved, so a skipped notification is not the end of it.
  module Notify
    REMINDER = 24 * 3600

    def self.maybe(state, os:, runner:, now: Time.now.utc)
      keys = (state.blocked ? state.blocked["keys"] : []) + state.gated
      sig = (keys + state.needs_you.keys).sort.join(",")
      last = state.notified_at && Time.parse(state.notified_at)
      return if sig == state.notified && (sig.empty? || (last && now - last < REMINDER))

      state.notified = sig
      state.notified_at = now.utc.iso8601
      state.save
      return if sig.empty? || os != "macos"

      runner.call(["osascript", "-e",
                   "display notification #{message(state, keys).inspect} with title \"brewfleet needs you\""], env: {})
    end

    def self.message(state, removals)
      n = state.needs_you.size
      parts = []
      parts << "#{n} item#{"s" unless n == 1} need#{"s" if n == 1} a password: run `brewfleet apply` in a terminal" if n.positive?
      parts << "#{removals.size} removal#{"s" unless removals.size == 1} waiting: run `brewfleet status`" if removals.any?
      parts.join(". ")
    end
  end
end
