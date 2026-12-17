require "brewfleet/sources/source"

module Brewfleet
  module Source
    # App Store apps through `mas`. name is the numeric app id, label the title.
    class Mas
      LINE = /\A\s*(\d+)\s+(.+?)\s+\(([^)]*)\)\s*\z/

      def initialize(runner:)
        @runner = runner
      end

      def kinds = %w[mas]

      def available? = @runner.call(%w[mas version], env: {}).ok

      def scan
        r = @runner.call(%w[mas list], env: {})
        raise ScanFailed, "mas list failed: #{r.err.lines.first}" unless r.ok

        r.out.lines.filter_map do |line|
          m = LINE.match(line)
          Item.new(kind: "mas", name: m[1], label: m[2]) if m
        end
      end

      # mas needs root for these; an unattended run reports needs_you.
      def install(item) = Source.outcome(@runner.call(["mas", "install", item.name], env: {}))

      def uninstall(item) = Source.outcome(@runner.call(["mas", "uninstall", item.name], env: {}))
    end
  end
end
