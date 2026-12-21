# launchd and systemd start us without a locale; brew and the journals are UTF-8.
Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = nil

module Brewfleet
  ROOT = File.expand_path("..", __dir__)
end

require "brewfleet/config"
require "brewfleet/item"
require "brewfleet/journal"
require "brewfleet/shell"
require "brewfleet/store"
require "brewfleet/exclusions"
require "brewfleet/planner"
require "brewfleet/state"
require "brewfleet/sync"
require "brewfleet/notify"
require "brewfleet/cli"
require "brewfleet/installer"
require "brewfleet/sources/brew"
require "brewfleet/sources/mas"
require "brewfleet/sources/dnf"
