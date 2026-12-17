require "helper"

def jitem(name = "jq", kind = "formula") = Brewfleet::Item.new(kind: kind, name: name)
def jclock(t) = -> { Time.utc(*t) }

test("add_then_remove_that_saw_it_is_not_wanted") do
  tmpdir do |d|
    a = Brewfleet::Journal.new(d, "a", clock: jclock([2026, 12, 16, 10]))
    b = Brewfleet::Journal.new(d, "b", clock: jclock([2026, 12, 17, 9]))
    add = a.append(:add, jitem)
    b.append(:remove, jitem, cancels: [add["id"]])
    e = Brewfleet::Journal.fold(a.events)["formula:jq"]
    assert !e.wanted?
    assert_equal Time.utc(2026, 12, 17, 9), e.removed_at
  end
end

test("concurrent_add_survives_a_remove_that_did_not_see_it") do
  tmpdir do |d|
    a = Brewfleet::Journal.new(d, "a")
    b = Brewfleet::Journal.new(d, "b")
    first = a.append(:add, jitem)
    second = b.append(:add, jitem)
    a.append(:remove, jitem, cancels: [first["id"]])
    e = Brewfleet::Journal.fold(a.events)["formula:jq"]
    assert e.wanted?
    assert_equal [second["id"]], e.live_ids
  end
end

test("fold_does_not_depend_on_event_order") do
  tmpdir do |d|
    a = Brewfleet::Journal.new(d, "a")
    add = a.append(:add, jitem)
    a.append(:remove, jitem, cancels: [add["id"]])
    ev = a.events
    assert_equal Brewfleet::Journal.fold(ev).transform_values(&:live_ids),
                 Brewfleet::Journal.fold(ev.reverse).transform_values(&:live_ids)
    assert !Brewfleet::Journal.fold(ev.reverse)["formula:jq"].wanted?
  end
end

test("remove_from_a_slow_clock_still_cancels_listed_ids") do
  tmpdir do |d|
    a = Brewfleet::Journal.new(d, "a", clock: jclock([2026, 12, 17]))
    b = Brewfleet::Journal.new(d, "b", clock: jclock([2020, 1, 1]))
    add = a.append(:add, jitem)
    b.append(:remove, jitem, cancels: [add["id"]])
    assert !Brewfleet::Journal.fold(a.events)["formula:jq"].wanted?
  end
end

test("ids_keep_increasing_after_reopening") do
  tmpdir do |d|
    Brewfleet::Journal.new(d, "a").append(:add, jitem("x"))
    e = Brewfleet::Journal.new(d, "a").append(:add, jitem("y"))
    assert_equal "a-000002", e["id"]
  end
end

test("truncated_last_line_is_ignored_and_next_append_starts_a_new_line") do
  tmpdir do |d|
    j = Brewfleet::Journal.new(d, "a")
    j.append(:add, jitem("x"))
    File.open(File.join(d, "journal", "a.jsonl"), "a") { |f| f.write('{"id":"a-000002","at":"2026') }
    assert_equal 1, j.events.size
    e = j.append(:add, jitem("y"))
    assert_equal 2, j.events.size
    assert_equal "a-000002", e["id"]
  end
end

test("labels_survive_the_fold") do
  tmpdir do |d|
    j = Brewfleet::Journal.new(d, "a")
    j.append(:add, Brewfleet::Item.new(kind: "mas", name: "409183694", label: "Keynote"))
    assert_equal "Keynote", Brewfleet::Journal.fold(j.events)["mas:409183694"].item.label
  end
end

test("bins_are_journaled_and_survive_the_fold") do
  tmpdir do |d|
    j = Brewfleet::Journal.new(d, "a")
    j.append(:add, Brewfleet::Item.new(kind: "formula", name: "ripgrep", bins: ["rg"]))
    assert_equal ["rg"], Brewfleet::Journal.fold(j.events)["formula:ripgrep"].item.bins
  end
end
