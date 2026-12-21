module Brewfleet
  module Source
    class ScanFailed < StandardError; end

    # status: :ok | :needs_you | :failed
    Outcome = Struct.new(:status, :reason)

    NEEDS_YOU = /a (terminal|password) is required|askpass|not signed in|sign in|must be run as root|requires root|root privileges/i

    # The software cannot run on this OS or CPU: not an error, never worth retrying.
    UNSUPPORTED = /requires macOS|requires Linux|only (supported|available) on|architecture is required|is not supported on/i

    def self.outcome(result, ok_reason = nil)
      return Outcome.new(:ok, ok_reason) if result.ok

      text = "#{result.err}\n#{result.out}"
      status = if text.match?(NEEDS_YOU) then :needs_you
               elsif text.match?(UNSUPPORTED) then :unsupported
               else :failed
               end
      Outcome.new(status, text.lines.map(&:strip).reject(&:empty?).first || "failed")
    end
  end
end
