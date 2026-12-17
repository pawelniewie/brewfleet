require "fileutils"

module Brewfleet
  # The tool's own clone of the data branch. Never force-pushes; on a conflict it
  # aborts the rebase, keeps the local commits and reports :conflict.
  class Store
    attr_reader :dir

    def initialize(dir:, remote:, branch:, runner:)
      @dir = dir
      @remote = remote
      @branch = branch
      @runner = runner
    end

    # -> :ok | :offline (first clone needs the network)
    def ensure!
      return configure && :ok if File.directory?(File.join(@dir, ".git"))

      ls = git_raw(%w[ls-remote --heads], @remote, @branch)
      return :offline unless ls.ok

      FileUtils.mkdir_p(File.dirname(@dir))
      if ls.out.strip.empty?
        git_raw(%w[init -q -b], @branch, @dir)
        git(%w[remote add origin], @remote)
        configure
        commit(["commit", "--allow-empty", "-q", "-m", "brewfleet: initialise data branch"])
        git(%w[push -q -u origin], @branch) # offline is fine; publish pushes later
      else
        return :offline unless git_raw(%w[clone -q --branch], @branch, "--single-branch", @remote, @dir).ok

        configure
      end
      :ok
    end

    # -> :ok | :offline | :conflict
    def refresh
      f = git(%w[fetch -q origin], @branch)
      unless f.ok
        return :ok if f.err.include?("couldn't find remote ref") # nothing published yet

        return :offline
      end
      return :ok if ahead_of_remote_count.zero? && behind_remote_count.zero?

      return :ok if git(%w[rebase -q], "origin/#{@branch}").ok

      git(%w[rebase --abort])
      # Journals are one file per host, so only a shared file (exclude.yml) can conflict.
      # The upstream version of such a file wins; the caller checks that its edit survived.
      return :ok if git(%w[rebase -q -X ours], "origin/#{@branch}").ok

      git(%w[rebase --abort])
      :conflict
    end

    # Commit everything, then push. -> :ok | :offline | :conflict | :clean
    def publish(message)
      git(%w[add -A])
      dirty = !git(%w[status --porcelain]).out.strip.empty?
      commit(["commit", "-q", "-m", message]) if dirty
      3.times do
        state = refresh
        return state unless state == :ok
        return :clean if !dirty && ahead_of_remote_count.zero?
        return :ok if git(%w[push -q origin], "HEAD:#{@branch}").ok
      end
      :offline
    end

    private

    def git_raw(*args)
      @runner.call(["git", *args.flatten], env: env)
    end

    def git(*args)
      @runner.call(["git", "-C", @dir, *args.flatten], env: env)
    end

    def env
      { "GIT_TERMINAL_PROMPT" => "0", "GIT_SSH_COMMAND" => ENV["GIT_SSH_COMMAND"] || "ssh -o BatchMode=yes" }
    end

    def configure
      git(%w[config user.name brewfleet]) if git(%w[config user.name]).out.strip.empty?
      git(%w[config user.email brewfleet@localhost]) if git(%w[config user.email]).out.strip.empty?
      true
    end

    # Signing needs an agent or a card; unattended runs have neither, so fall back
    # to unsigned commits in this clone only.
    def commit(args)
      r = git(args)
      return r if r.ok || !r.err.match?(/sign|gpg|ssh-keygen|key/i)

      git(%w[config commit.gpgsign false])
      git(args)
    end

    def ahead_of_remote_count
      r = git(%w[rev-list --count], "origin/#{@branch}..HEAD")
      r.ok ? r.out.to_i : git(%w[rev-list --count HEAD]).out.to_i
    end

    def behind_remote_count
      r = git(%w[rev-list --count], "HEAD..origin/#{@branch}")
      r.ok ? r.out.to_i : 0
    end
  end
end
