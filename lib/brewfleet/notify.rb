module Brewfleet
  # One macOS notification per change in the set of things that need the user.
  module Notify
    def self.maybe(state, os:, runner:)
      sig = ((state.blocked ? state.blocked["keys"] : []) + state.gated + state.needs_you.keys).sort.join(",")
      return if sig == state.notified

      state.notified = sig
      state.save
      return if sig.empty? || os != "macos"

      runner.call(["osascript", "-e",
                   'display notification "Run brewfleet status" with title "brewfleet needs you"'], env: {})
    end
  end
end
