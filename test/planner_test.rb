require "helper"

P = Brewfleet::Planner
I = Brewfleet::Item
E = Brewfleet::Entry
T0 = Time.utc(2026, 12, 16, 10)

def pi(name, kind: "formula", aliases: []) = I.new(kind: kind, name: name, aliases: aliases)
def keys(items) = items.map(&:key).sort
def wanted(name, ids = ["a-000001"], kind: "formula") = ["#{kind}:#{name}", E.new(item: pi(name, kind: kind), live_ids: ids, removed_at: nil)]
def removed(name, at = T0, kind: "formula", ids: []) = ["#{kind}:#{name}", E.new(item: pi(name, kind: kind), live_ids: ids, removed_at: at)]
def fold(*pairs) = pairs.to_h

def conv(fold:, installed: [], held: [], failures: {}, now: T0 + 90_000, confirmed: [], excluded: ->(_) { false })
  P.converge(fold: fold, installed: installed, held: held, failures: failures, now: now, confirmed: confirmed, excluded: excluded)
end

# ---- local_changes

test("new_item_in_scan_is_an_add") do
  adds, removes = P.local_changes(scan: [pi("jq"), pi("git")], baseline: ["formula:git"], fold: {})
  assert_equal ["formula:jq"], keys(adds)
  assert_equal [], removes
end

test("item_gone_from_scan_is_a_removal_cancelling_the_live_ids") do
  adds, removes = P.local_changes(scan: [], baseline: ["formula:jq"], fold: fold(wanted("jq", %w[a-1 b-2])))
  assert_equal [], adds
  item, cancels = removes.first
  assert_equal "formula:jq", item.key
  assert_equal %w[a-1 b-2], cancels
end

test("removal_with_no_live_ids_is_not_journaled") do
  _, removes = P.local_changes(scan: [], baseline: ["formula:jq"], fold: fold(removed("jq")))
  assert_equal [], removes
  _, removes = P.local_changes(scan: [], baseline: ["formula:unknown"], fold: {})
  assert_equal [], removes
end

test("dnf_removal_is_journaled_even_without_live_ids") do
  _, removes = P.local_changes(scan: [], baseline: ["dnf:htop"], fold: {})
  assert_equal ["dnf:htop"], removes.map { |i, _| i.key }
end

test("reinstall_after_removal_is_an_add") do
  adds, = P.local_changes(scan: [pi("jq")], baseline: [], fold: fold(removed("jq")))
  assert_equal ["formula:jq"], keys(adds)
end

test("excluded_keys_in_baseline_are_not_removals") do
  _, removes = P.local_changes(scan: [], baseline: ["formula:game"], fold: fold(wanted("game")), excluded: ->(k) { k == "formula:game" })
  assert_equal [], removes
end

test("excluded_new_items_are_not_added") do
  adds, = P.local_changes(scan: [pi("game")], baseline: [], fold: {}, excluded: ->(k) { k == "formula:game" })
  assert_equal [], adds
end

test("stale_cask_is_never_added_and_counts_as_gone") do
  stale = I.new(kind: "cask", name: "linear", stale: true)
  adds, = P.local_changes(scan: [stale], baseline: [], fold: {})
  assert_equal [], adds
  _, removes = P.local_changes(scan: [stale], baseline: ["cask:linear"], fold: fold(wanted("linear", kind: "cask")))
  assert_equal ["cask:linear"], removes.map { |i, _| i.key }
end

# ---- converge

test("wanted_but_missing_is_installed") do
  plan = conv(fold: fold(wanted("jq")), installed: [])
  assert_equal ["formula:jq"], keys(plan.install)
end

test("dnf_never_appears_in_a_plan") do
  plan = conv(fold: fold(wanted("htop", kind: "dnf"), removed("nano", kind: "dnf")), installed: [pi("nano", kind: "dnf")])
  assert_equal [], plan.install
  assert_equal [], plan.uninstall
  assert_equal [], plan.pending
end

test("uninstall_waits_until_exactly_24_hours") do
  f = fold(removed("jq"))
  plan = conv(fold: f, installed: [pi("jq")], now: T0 + 86_399)
  assert_equal [], plan.uninstall
  assert_equal [["formula:jq", T0 + 86_400]], plan.pending.map { |i, due| [i.key, due] }
  plan = conv(fold: f, installed: [pi("jq")], now: T0 + 86_400)
  assert_equal ["formula:jq"], keys(plan.uninstall)
  assert_equal [], plan.pending
end

test("removed_but_not_installed_is_nothing_to_do") do
  plan = conv(fold: fold(removed("jq")), installed: [])
  assert_equal [[], [], []], [plan.install, plan.uninstall, plan.pending]
end

test("held_item_is_neither_journaled_nor_uninstalled") do
  plan = conv(fold: fold(removed("jq")), installed: [pi("jq")], held: ["formula:jq"])
  assert_equal [], plan.uninstall
  assert_equal [], plan.pending
  adds, removes = P.local_changes(scan: [pi("jq")], baseline: ["formula:jq"], fold: fold(removed("jq")))
  assert_equal [[], []], [adds, removes]
end

test("eleven_due_removals_are_gated_ten_are_not") do
  names = (1..11).map { |n| "p#{n}" }
  f = fold(*names.map { |n| removed(n) })
  inst = names.map { |n| pi(n) }
  plan = conv(fold: f, installed: inst)
  assert_equal [], plan.uninstall
  assert_equal 11, plan.gated.size
  plan = conv(fold: fold(*names.first(10).map { |n| removed(n) }), installed: inst.first(10))
  assert_equal 10, plan.uninstall.size
  assert_equal [], plan.gated
end

test("confirmed_batch_is_released_but_only_exactly_that_set") do
  names = (1..11).map { |n| "p#{n}" }
  f = fold(*names.map { |n| removed(n) })
  inst = names.map { |n| pi(n) }
  plan = conv(fold: f, installed: inst, confirmed: names.map { |n| "formula:#{n}" })
  assert_equal 11, plan.uninstall.size
  plan = conv(fold: f, installed: inst, confirmed: names.first(10).map { |n| "formula:#{n}" })
  assert_equal [], plan.uninstall
end

test("renamed_item_is_not_uninstalled_when_its_alias_is_wanted") do
  # A removed `old` and added `new`; B has `old`, which brew now knows as `new`'s predecessor.
  f = fold(removed("old"), wanted("new"))
  plan = conv(fold: f, installed: [pi("old", aliases: ["new"])])
  assert_equal [], plan.uninstall
  assert_equal [], plan.install
end

test("wanted_name_found_in_an_installed_items_aliases_is_not_installed") do
  plan = conv(fold: fold(wanted("old")), installed: [pi("new", aliases: ["old"])])
  assert_equal [], plan.install
end

test("removal_of_an_old_name_finds_the_installed_item_through_its_alias") do
  plan = conv(fold: fold(removed("old")), installed: [pi("new", aliases: ["old"])])
  assert_equal ["formula:new"], keys(plan.uninstall)
end

test("failure_is_skipped_while_its_signature_is_unchanged") do
  e = wanted("jq").last
  f = fold(["formula:jq", e])
  failures = { "formula:jq" => { "signature" => P.signature(e) } }
  assert_equal [], conv(fold: f, failures: failures).install
  e2 = E.new(item: e.item, live_ids: ["a-000001", "b-000001"], removed_at: nil)
  assert_equal ["formula:jq"], keys(conv(fold: fold(["formula:jq", e2]), failures: failures).install)
end

test("excluded_items_are_untouched") do
  ex = ->(k) { k == "formula:game" || k == "formula:old" }
  plan = conv(fold: fold(wanted("game"), removed("old")), installed: [pi("old")], excluded: ex)
  assert_equal [[], []], [plan.install, plan.uninstall]
end

# ---- exclusions

def excl(dir) = Brewfleet::Exclusions.load(File.join(dir, "exclude.yml"))

test("exclusions_match_all_os_and_host_scopes") do
  tmpdir do |d|
    x = excl(d)
    x.add("formula:a")
    x.add("formula:b", os: "linux")
    x.add("formula:c", host: "mac-mini")
    jq = ->(n) { pi(n) }
    assert x.excluded?(jq.("a"), os: "macos", host: "h")
    assert x.excluded?(jq.("b"), os: "linux", host: "h")
    assert !x.excluded?(jq.("b"), os: "macos", host: "h")
    assert x.excluded?(jq.("c"), os: "macos", host: "mac-mini")
    assert !x.excluded?(jq.("c"), os: "macos", host: "other")
  end
end

test("exclusions_round_trip_through_yaml") do
  tmpdir do |d|
    x = excl(d)
    x.add("formula:a")
    x.add("cask:b", host: "h")
    x.save
    y = excl(d)
    assert y.excluded?(pi("a"), os: "macos", host: "z")
    assert y.excluded?(pi("b", kind: "cask"), os: "macos", host: "h")
    y.remove("formula:a")
    y.save
    assert !excl(d).excluded?(pi("a"), os: "macos", host: "z")
  end
end

test("git_mas_and_ruby_are_builtin_excluded_and_cannot_be_included") do
  tmpdir do |d|
    x = excl(d)
    %w[git mas ruby].each { |n| assert x.excluded?(pi(n), os: "macos", host: "h"), n }
    assert_raises(Brewfleet::Exclusions::Protected) { x.remove("formula:git") }
  end
end
