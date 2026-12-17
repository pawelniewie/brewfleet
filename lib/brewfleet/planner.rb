module Brewfleet
  # Pure decisions: what changed here, and what to do about what changed elsewhere.
  module Planner
    GRACE = 86_400
    BATCH_LIMIT = 10
    Plan = Struct.new(:install, :uninstall, :pending, :gated, keyword_init: true)

    NEVER = ->(_key) { false }

    # scan: Array<Item>; baseline: Array<String keys>; fold: Hash{key => Entry}
    # -> [adds Array<Item>, removes Array<[Item, cancels]>]
    def self.local_changes(scan:, baseline:, fold:, excluded: NEVER)
      present = scan.reject(&:stale)
      present_keys = present.map(&:key)
      known = baseline.to_set

      adds = present.reject { |i| known.include?(i.key) || excluded.call(i.key) }

      renamed = present.flat_map { |i| Array(i.aliases).map { |a| "#{i.kind}:#{a}" } }.to_set
      removes = (baseline - present_keys).filter_map do |key|
        next if excluded.call(key)
        next if renamed.include?(key) # the same software under its new name, not a removal

        entry = fold[key]
        cancels = entry ? entry.live_ids : []
        kind, name = key.split(":", 2)
        next if cancels.empty? && kind != "dnf"

        [entry ? entry.item : Item.new(kind: kind, name: name), cancels]
      end
      [adds, removes]
    end

    # The fingerprint of a wanted entry: a recorded failure is retried only when it changes.
    def self.signature(entry)
      entry.live_ids.empty? ? entry.removed_at.to_s : entry.live_ids.sort.join(",")
    end

    def self.converge(fold:, installed:, held:, failures:, now:, confirmed:, excluded: NEVER)
      entries = fold.values.reject { |e| e.item.kind == "dnf" || excluded.call(e.item.key) || held.include?(e.item.key) }
      retry_ok = ->(e) { (f = failures[e.item.key]).nil? || f["signature"] != signature(e) }
      wanted_names = entries.select(&:wanted?).map { |e| [e.item.kind, e.item.name] }.to_set

      install = entries.select(&:wanted?).filter_map do |e|
        next unless retry_ok.call(e)
        next if find_installed(installed, e.item)

        e.item
      end

      due = []
      pending = []
      entries.reject(&:wanted?).each do |e|
        next unless e.removed_at && retry_ok.call(e)

        target = find_installed(installed, e.item)
        next unless target
        next if held.include?(target.key) || excluded.call(target.key)
        next if ([target.name] + Array(target.aliases)).any? { |n| wanted_names.include?([target.kind, n]) }

        due_at = e.removed_at + GRACE
        now >= due_at ? due << target : pending << [target, due_at]
      end

      gated = []
      if due.size > BATCH_LIMIT && !due.all? { |i| confirmed.include?(i.key) }
        gated = due
        due = []
      end
      Plan.new(install: install, uninstall: due, pending: pending.sort_by { |_, at| at }, gated: gated)
    end

    def self.find_installed(installed, item)
      installed.find { |i| i.kind == item.kind && (i.name == item.name || Array(i.aliases).include?(item.name)) }
    end
  end
end
