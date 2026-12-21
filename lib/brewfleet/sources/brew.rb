require "json"
require "brewfleet/sources/source"

module Brewfleet
  module Source
    # Homebrew formulae and casks. Parses `brew info --json=v2 --installed`.
    class Brew
      def initialize(runner:, prefix:, app_dirs: ["/Applications", File.join(Dir.home, "Applications")],
                     interactive: false, brew: "brew")
        @brew = brew
        @runner = runner
        @prefix = prefix
        @app_dirs = app_dirs
        @interactive = interactive
      end

      def kinds = %w[formula cask]

      def available? = @runner.call([@brew, "--version"], env: {}).ok

      def scan
        r = @runner.call([@brew, "info", "--json=v2", "--installed"], env: env)
        raise ScanFailed, "brew info failed: #{r.err.lines.first}" unless r.ok

        data = begin
          JSON.parse(r.out)
        rescue JSON::ParserError => e
          raise ScanFailed, "brew info returned invalid JSON: #{e.message}"
        end
        formulae(data["formulae"] || []) + casks(data["casks"] || [])
      end

      def install(item)
        return needs_password if blocked?(item)

        Source.outcome(act([@brew, "install", "--#{item.kind}", *(item.kind == "cask" ? ["--adopt"] : []), item.name], env(install: true)))
      end

      def uninstall(item)
        return needs_password if blocked?(item)

        Source.outcome(act([@brew, "uninstall", "--#{item.kind}", item.name], env))
      end

      private

      # In a terminal brew shows its own download progress; capturing its output would hide it.
      def act(argv, env) = @interactive ? @runner.call(argv, env: env, tty: true) : @runner.call(argv, env: env)

      def env(install: false)
        e = { "HOMEBREW_NO_AUTO_UPDATE" => "1", "NONINTERACTIVE" => "1" }
        e["HOMEBREW_NO_INSTALL_UPGRADE"] = "1" if install
        if @interactive
          e["SUDO_PROMPT"] = "[brewfleet] macOS password needed (this cask installs or removes a system package): "
        else
          e["SUDO_ASKPASS"] = "/usr/bin/false"
        end
        e
      end

      def needs_password = Outcome.new(:needs_you, "needs a password: run brewfleet apply in a terminal")

      def blocked?(item)
        return false if @interactive || item.kind != "cask"

        flag = item.needs_password
        flag = cask_needs_password?(item.name) if flag.nil?
        flag
      end

      def cask_needs_password?(name)
        r = @runner.call([@brew, "info", "--json=v2", "--cask", name], env: env)
        return false unless r.ok

        cask = JSON.parse(r.out)["casks"]&.first
        cask ? password_artifacts?(cask["artifacts"] || []) : false
      rescue JSON::ParserError
        false
      end

      def formulae(list)
        list.select { |f| (f["installed"] || []).any? { |i| i["installed_on_request"] } }.map do |f|
          Item.new(kind: "formula", name: f["full_name"] || f["name"],
                   aliases: (f["oldnames"] || []) + (f["aliases"] || []), bins: bins_of(f["name"]))
        end
      end

      def bins_of(short)
        Dir[File.join(@prefix, "Cellar", short, "*", "{bin,sbin}", "*")].map { |p| File.basename(p) }.uniq.sort
      end

      def casks(list)
        list.map do |c|
          artifacts = c["artifacts"] || []
          Item.new(kind: "cask", name: c["full_token"] || c["token"], aliases: c["old_tokens"] || [],
                   stale: stale?(artifacts), needs_password: password_artifacts?(artifacts))
        end
      end

      def app_names(artifacts)
        # ["Source.app", {"target" => "Installed.app"}]: the app lands under its target name.
        apps = artifacts.flat_map do |a|
          list = Array(a["app"])
          target = list.grep(Hash).filter_map { |h| h["target"] }.first
          target ? [File.basename(target)] : list.grep(String)
        end
        deleted = artifacts.flat_map { |a| Array(a["uninstall"]).flat_map { |u| Array(u["delete"]) } }
        apps + deleted.grep(/\.app\z/).map { |p| File.basename(p) }
      end

      # A record whose app is gone is not software the user has any more.
      def stale?(artifacts)
        names = app_names(artifacts)
        return false if names.empty?

        names.none? { |n| @app_dirs.any? { |d| File.exist?(File.join(d, n)) } }
      end

      def password_artifacts?(artifacts)
        artifacts.any? do |a|
          a.key?("pkg") || a.key?("installer") || Array(a["uninstall"]).any? { |u| u.is_a?(Hash) && u.key?("pkgutil") }
        end
      end
    end
  end
end
