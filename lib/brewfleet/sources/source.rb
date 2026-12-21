module Brewfleet
  module Source
    class ScanFailed < StandardError; end

    # status: :ok | :needs_you | :failed
    Outcome = Struct.new(:status, :reason)

    NEEDS_YOU = /a (terminal|password) is required|askpass|not signed in|sign in|must be run as root|requires root|root privileges/i

    # The software cannot run on this OS or CPU: not an error, never worth retrying.
    UNSUPPORTED = /No available (formula|cask)|No Cask with this name|No apps found in the App Store|requires macOS|requires Linux|only (supported|available) on|architecture is required|is not supported on/i

    # The line that says what went wrong, not the progress chatter before it.
    def self.reason(text)
      lines = text.lines.map(&:strip).reject(&:empty?)
      lines.find { |l| l.match?(/\A(Error|Warning):/i) } || lines.reject { |l| l.start_with?("==>") }.last || lines.last || "failed"
    end

    def self.outcome(result, ok_reason = nil)
      return Outcome.new(:ok, ok_reason) if result.ok

      text = "#{result.err}\n#{result.out}"
      status = if text.match?(NEEDS_YOU) then :needs_you
               elsif text.match?(UNSUPPORTED) then :unsupported
               else :failed
               end
      Outcome.new(status, reason(text))
    end
  end
end
