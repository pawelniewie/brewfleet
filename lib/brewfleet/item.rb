module Brewfleet
  # A top-level piece of software. kind: "formula" | "cask" | "mas" | "dnf".
  Item = Struct.new(:kind, :name, :label, :aliases, :bins, :stale, :needs_password, keyword_init: true) do
    def key = "#{kind}:#{name}"
  end

  # One item's merged state. wanted? is true while any add is not cancelled.
  Entry = Struct.new(:item, :live_ids, :removed_at, keyword_init: true) do
    def wanted? = !live_ids.empty?
  end

  Result = Struct.new(:ok, :out, :err)
end
