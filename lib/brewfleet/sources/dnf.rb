require "brewfleet/sources/source"

module Brewfleet
  module Source
    # Fedora packages the user asked for. Tracked and reported only.
    class Dnf
      def initialize(runner:)
        @runner = runner
      end

      def kinds = %w[dnf]

      def available? = @runner.call(%w[dnf --version], env: {}).ok

      def scan
        r = @runner.call(["dnf", "repoquery", "--userinstalled", "--qf", "%{name}\\n"], env: {})
        raise ScanFailed, "dnf repoquery failed: #{r.err.lines.first}" unless r.ok

        r.out.lines.map(&:strip).reject(&:empty?).uniq.sort.map { |n| Item.new(kind: "dnf", name: n) }
      end

      def install(_item) = raise(NotImplementedError, "dnf installs are not applied")

      def uninstall(_item) = raise(NotImplementedError, "dnf removals are not applied")
    end
  end
end
