require "open3"

module Brewfleet
  # The real command runner. Everything that touches brew, mas, dnf or git goes
  # through a runner so tests can fake it: ->(argv, env: {}) { Result }.
  module Shell
    def self.run(argv, env: {})
      out, err, status = Open3.capture3(env, *argv, stdin_data: "")
      Result.new(status.success?, out, err)
    rescue SystemCallError => e
      Result.new(false, "", e.message)
    end
  end
end
