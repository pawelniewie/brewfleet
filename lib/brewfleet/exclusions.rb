require "yaml"
require "fileutils"

module Brewfleet
  # Items this host never journals, installs or uninstalls. Edited with
  # `brewfleet exclude`; lives on the data branch as exclude.yml.
  class Exclusions
    class Protected < StandardError; end

    # The tool needs these on every machine.
    BUILTIN = %w[formula:git formula:mas formula:ruby].freeze

    def self.load(path)
      data = File.exist?(path) ? (YAML.safe_load(File.read(path)) || {}) : {}
      new(path, data)
    end

    def initialize(path, data)
      @path = path
      @all = Array(data["all"]).dup
      @os = (data["os"] || {}).transform_values { |v| Array(v).dup }
      @host = (data["host"] || {}).transform_values { |v| Array(v).dup }
    end

    def excluded?(item, os:, host:) = excluded_key?(item.key, os: os, host: host)

    def excluded_key?(key, os:, host:)
      BUILTIN.include?(key) || @all.include?(key) || Array(@os[os]).include?(key) || Array(@host[host]).include?(key)
    end

    def add(key, os: nil, host: nil)
      list(os, host) << key unless list(os, host).include?(key)
    end

    def remove(key, os: nil, host: nil)
      raise Protected, "#{key} is always excluded" if BUILTIN.include?(key)

      list(os, host).delete(key)
    end

    def listed?(key, os: nil, host: nil) = list(os, host).include?(key)

    def save
      data = {}
      data["all"] = @all.sort unless @all.empty?
      data["os"] = @os.reject { |_, v| v.empty? }.transform_values(&:sort) unless @os.reject { |_, v| v.empty? }.empty?
      data["host"] = @host.reject { |_, v| v.empty? }.transform_values(&:sort) unless @host.reject { |_, v| v.empty? }.empty?
      FileUtils.mkdir_p(File.dirname(@path))
      File.write(@path, data.to_yaml)
    end

    private

    def list(os, host)
      return (@os[os] ||= []) if os
      return (@host[host] ||= []) if host

      @all
    end
  end
end
