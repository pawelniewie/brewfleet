module Brewfleet
  module Source
    class ScanFailed < StandardError; end

    # status: :ok | :needs_you | :failed
    Outcome = Struct.new(:status, :reason)

    NEEDS_YOU = /a (terminal|password) is required|askpass|not signed in|sign in|must be run as root|requires root|root privileges/i

    def self.outcome(result, ok_reason = nil)
      return Outcome.new(:ok, ok_reason) if result.ok

      text = "#{result.err}\n#{result.out}"
      status = text.match?(NEEDS_YOU) ? :needs_you : :failed
      Outcome.new(status, text.lines.map(&:strip).reject(&:empty?).first || "failed")
    end
  end
end
