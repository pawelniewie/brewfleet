require "brewfleet/sources/source"

module Brewfleet
  module Source
    # App Store apps through `mas`. name is the numeric app id, label the title.
    class Mas
      LINE = /\A\s*(\d+)\s+(.+?)\s+\(([^)]*)\)\s*\z/

      def initialize(runner:, interactive: false)
        @runner = runner
        @interactive = interactive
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
      def install(item) = Source.outcome(call(["mas", "install", item.name], env(item, "install")))

      def uninstall(item) = Source.outcome(call(["mas", "uninstall", item.name], env(item, "remove")))

      private

      # In a terminal mas draws its own download progress; capturing its output would hide it.
      def call(argv, env) = @interactive ? @runner.call(argv, env: env, tty: true) : @runner.call(argv, env: env)

      # In a terminal, say why sudo is asking: mas runs it without any explanation.
      def env(item, verb)
        return {} unless @interactive

        { "SUDO_PROMPT" => "[brewfleet] macOS password needed to #{verb} #{item.label || item.name} (App Store apps need root): " }
      end
    end
  end
end
