require "json"
require "time"
require "fileutils"

module Brewfleet
  # Append-only per-host event log plus the merge ("fold") of all hosts' logs.
  class Journal
    def initialize(data_dir, host, clock: -> { Time.now.utc })
      @dir = File.join(data_dir, "journal")
      @host = host
      @clock = clock
      @path = File.join(@dir, "#{host}.jsonl")
    end

    def append(op, item, cancels: [])
      FileUtils.mkdir_p(@dir)
      event = { "id" => format("%s-%06d", @host, last_number + 1), "at" => @clock.call.utc.iso8601,
                "op" => op.to_s, "kind" => item.kind, "name" => item.name }
      event["label"] = item.label if item.label
      event["bins"] = item.bins if item.bins && !item.bins.empty?
      event["cancels"] = cancels.to_a if op.to_s == "remove"
      File.open(@path, "a") do |f|
        f.write("\n") if File.size?(@path) && !File.read(@path, 1, File.size(@path) - 1).eql?("\n")
        f.write(JSON.generate(event) + "\n")
        f.flush
        f.fsync
      end
      event
    end

    def events
      Dir[File.join(@dir, "*.jsonl")].sort.flat_map { |f| read(f) }
    end

    def self.fold(events)
      adds = events.select { |e| e["op"] == "add" }
      removes = events.select { |e| e["op"] == "remove" }
      cancelled = removes.flat_map { |e| e["cancels"] || [] }
      entries = {}
      (adds + removes).each do |e|
        key = "#{e["kind"]}:#{e["name"]}"
        entries[key] ||= Entry.new(item: Item.new(kind: e["kind"], name: e["name"], label: e["label"]),
                                   live_ids: [], removed_at: nil)
        entries[key].item.label ||= e["label"]
        entries[key].item.bins ||= e["bins"]
      end
      adds.each do |e|
        next if cancelled.include?(e["id"])

        entries["#{e["kind"]}:#{e["name"]}"].live_ids << e["id"]
      end
      removes.each do |e|
        entry = entries["#{e["kind"]}:#{e["name"]}"]
        at = Time.iso8601(e["at"])
        entry.removed_at = at if entry.removed_at.nil? || at > entry.removed_at
      end
      entries.each_value { |en| en.live_ids.sort! }
      entries
    end

    private

    def read(file)
      File.readlines(file).filter_map do |line|
        JSON.parse(line)
      rescue JSON::ParserError
        nil
      end
    end

    def last_number
      return 0 unless File.exist?(@path)

      read(@path).filter_map { |e| e["id"].to_s[/-(\d+)\z/, 1]&.to_i }.max || 0
    end
  end
end
