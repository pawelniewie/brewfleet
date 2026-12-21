require "open3"

module Brewfleet
  # The real command runner. Everything that touches brew, mas, dnf or git goes
  # through a runner so tests can fake it: ->(argv, env: {}) { Result }.
  module Shell
    # tty: true hands the terminal to the command (progress bars, sudo prompts) and keeps no output.
    def self.run(argv, env: {}, tty: false)
      return run_on_terminal(argv, env) if tty

      out, err, status = Open3.capture3(env, *argv, stdin_data: "")
      Result.new(status.success?, out, err)
    rescue SystemCallError => e
      Result.new(false, "", e.message)
    end

    def self.run_on_terminal(argv, env)
      ok = system(env, *argv)
      Result.new(ok == true, "", ok == true ? "" : "#{argv.first} exited with status #{$?&.exitstatus.inspect} (see the output above)")
    rescue SystemCallError => e
      Result.new(false, "", e.message)
    end
  end
end
