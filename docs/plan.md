# brewfleet Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Mirror installed Homebrew and App Store software across machines, unattended, and track dnf installs on Fedora.

**Architecture:** Each host appends add/remove events to its own journal on a data branch; the wanted set is the fold of all journals. A sync run scans, journals local changes against a local baseline, publishes, then converges the machine. Planning is pure functions; brew, mas, dnf and git sit behind a command runner that tests fake.

**Tech Stack:** Ruby 4 standard library, POSIX sh launcher, git, launchd, systemd user units.

**Spec:** `docs/design.md`

## Global Constraints

- Everything lives in the `brewfleet` repository (`git@github.com:pawelniewie/brewfleet.git`, private, branch `main`), checked out in dotfiles as the submodule `brewfleet/`; no dependency on dotbot or other dotfiles files. Paths below are relative to it.
- Ruby standard library only; no gems (minitest is not available on either OS).
- macOS Ruby: `$(brew --repository)/Library/Homebrew/vendor/portable-ruby/current/bin/ruby`; Linux: `/usr/bin/ruby`. Never `brew ruby`.
- Never run `brew uninstall` with `--force` or `--zap`; never `brew autoremove` or `brew upgrade`; never call `sudo`; never `git push --force`.
- Grace period 86_400 s. Batch limit: more than 10 removals needs `confirm`.
- Tests never touch the real brew, mas, dnf, home directory or network.
- Workflow: commit to `main` of the brewfleet repo and push; stage only named files. The dotfiles repo only ever records a new submodule commit (`git add brewfleet`), committed to its `master`; never stage `oh-my-zsh` or other unrelated paths there.
- The code repo holds no data and no host names: the data remote is a required install argument.

## Review Focus

- A newly excluded item is still in the baseline: it must not be journaled as removed.
- A source disappears or returns empty (mas signed out, Spotlight off): not a removal.
- A renamed cask or formula: the old name's removal must not uninstall the new one.
- The machine sleeps or is killed mid-run: the next run must not journal the tool's own half-done work as user changes, nor lose journal events.
- Data branch unreachable or rebase conflict on `exclude.yml`: local state stays intact and `status` says so.

## Shared interfaces

```ruby
module Brewfleet
  Item  = Struct.new(:kind, :name, :label, :aliases, :bins, :stale, :needs_password, keyword_init: true)  # kind: "formula"|"cask"|"mas"|"dnf"; #key => "kind:name"
  Entry = Struct.new(:item, :live_ids, :removed_at, keyword_init: true)   # #wanted? => live_ids.any?
  Result = Struct.new(:ok, :out, :err)
  # runner: ->(argv(Array<String>), env: {}) => Result
end
```

---

### Task 0: Repository

- [ ] In this order: write the design and plan into the new repo with an initial commit on `main`; `gh repo create pawelniewie/brewfleet --private --source brewfleet --push`; in dotfiles `git rm -r --cached brewfleet`, then `git submodule add git@github.com:pawelniewie/brewfleet.git brewfleet` (adopts the existing checkout); commit `.gitmodules` and `brewfleet` to dotfiles `master`. Work on the code inside `dotfiles/brewfleet`.

### Task 1: Launcher, test runner, config

**Files:** Create `bin/brewfleet`, `lib/brewfleet.rb`, `lib/brewfleet/config.rb`, `test/run`, `test/helper.rb`, `test/config_test.rb`.

**Produces:**
- `test(name) { }`, `assert(cond, msg)`, `assert_equal(expected, actual)`, `assert_raises(klass) { }`; `test/run` runs every `*_test.rb`, prints failures, exits 1 on any.
- `Config.load(env = ENV)` with `host`, `remote`, `branch`, `config_dir`, `state_dir`, `data_dir`, `os` (`"macos"|"linux"`). Honors `XDG_CONFIG_HOME`, `XDG_STATE_HOME`. `Config.write(env, host:, remote:, branch:)  # remote = the data remote`.

- [ ] Write `test/helper.rb` and `test/run`.
- [ ] Write failing tests: `config_reads_values_from_yaml`, `config_defaults_branch_to_brewfleet_data`, `data_dir_is_under_state_dir`, `missing_config_raises_Config_NotConfigured`.
- [ ] Run `test/run` with portable Ruby; expect failures naming `Config`.
- [ ] Implement `Config` and the `bin/brewfleet` sh launcher (picks Ruby per Global Constraints, `exec "$ruby" -I "$root/lib" -e 'require "brewfleet"; exit Brewfleet::CLI.run(ARGV)' -- "$@"`, resolving symlinks for `$root`).
- [ ] `test/run` passes. Commit `brewfleet: config, launcher, test runner`.

### Task 2: Journal and fold

**Files:** Create `lib/brewfleet/item.rb`, `lib/brewfleet/journal.rb`, `test/journal_test.rb`.

**Produces:**
- `Journal.new(data_dir, host, clock: -> { Time.now.utc })`
- `#append(op, item, cancels: []) -> Hash` writes one line to `journal/<host>.jsonl`; id `"<host>-%06d"`, next number from that file.
- `#events -> Array<Hash>` (all hosts, string keys as in the spec); `Journal.fold(events) -> Hash{key => Entry}`.

- [ ] Failing tests:

```ruby
# add then remove that saw it          => wanted? false, removed_at == remove's at
# concurrent add (id not in cancels)   => wanted? true, live_ids == [that id]
# remove arriving before its add in file order => same result (order independent)
# remove dated by a slow clock still cancels the ids it lists
# ids keep increasing after reopening the journal
# a truncated last line (killed mid-write) is ignored, and the next append starts on a new line
```

- [ ] Run; expect failures. Implement. Run; pass. Commit `brewfleet: journal and merge`.

### Task 3: Sources

**Files:** Create `lib/brewfleet/shell.rb`, `lib/brewfleet/sources/{brew,mas,dnf}.rb`, `test/fake_runner.rb`, `test/sources_test.rb`, `test/fixtures/{brew_info.json,mas_list.txt,dnf.txt}`.

**Consumes:** `Item`, `Result`.
**Produces:** `Shell.run` (the real runner); each source has `#kinds`, `#available?`, `#scan -> Array<Item>` (raises `Source::ScanFailed`), `#install(item) -> Outcome`, `#uninstall(item) -> Outcome`. `Outcome = Struct.new(:status, :reason)` with `:ok`, `:needs_you`, `:failed`. `Brew` covers kinds `formula` and `cask`; `Dnf#install/#uninstall` raise `NotImplementedError`.

Values:
- Brew scan: `brew info --json=v2 --installed`; formulae where any `installed[].installed_on_request`; name `full_name`, aliases `oldnames + aliases`; casks name `full_token`, aliases `old_tokens`.
- Formula `bins`: basenames under `<prefix>/Cellar/<short name>/*/{bin,sbin}`; written on add events as `bins`.
- Cask `stale`: it has `app` artifacts (or `.app` paths under `uninstall.delete`) and none exists in `/Applications` or `~/Applications`. Binary-only casks are never stale.
- Cask `needs_password`: it has a `pkg` or `installer` artifact, or an `uninstall` with `pkgutil`. Unattended install and uninstall return `:needs_you` without calling brew.
- Mas: `mas list` lines `<id> <name> (<version>)`; name = id, label = name. Capture real output into the fixture.
- Dnf: `dnf repoquery --userinstalled --qf '%{name}\n'`.
- Every brew call: env `HOMEBREW_NO_AUTO_UPDATE=1`, `NONINTERACTIVE=1`, `SUDO_ASKPASS=/usr/bin/false`. Install: `brew install --formula|--cask <name>`; already installed counts as `:ok` without upgrading (`HOMEBREW_NO_INSTALL_UPGRADE=1`).
- `:needs_you` when stderr matches `/a (terminal|password) is required|askpass|not signed in/i`. `mas` install/uninstall in unattended mode that needs root returns `:needs_you`; check current `mas` behaviour (`mas help install`).

- [ ] Failing tests: `brew_scan_skips_dependencies`, `brew_scan_keeps_tap_qualified_names`, `brew_scan_raises_on_nonzero_exit`, `brew_scan_raises_on_invalid_json`, `mas_parses_names_with_spaces`, `sudo_prompt_becomes_needs_you`, `uninstall_argv_has_no_force_or_zap`, `formula_bins_come_from_cellar`, `cask_with_missing_app_is_stale`, `pkg_cask_uninstall_not_attempted_unattended`.
- [ ] Run; fail. Implement. Pass. Commit `brewfleet: brew, mas and dnf sources`.

### Task 4: Data store

**Files:** Create `lib/brewfleet/store.rb`, `test/store_test.rb`.

**Produces:** `Store.new(dir:, remote:, branch:, runner:)`; `#ensure!` (clone, or create the orphan branch with an initial commit when the remote lacks it); `#refresh -> :ok|:offline|:conflict` (fetch, rebase); `#publish(message) -> :ok|:offline|:conflict|:clean` (commit everything in the clone, refresh, push, retry 3 times).

On a signing failure set `commit.gpgsign false` in the clone only and retry. On conflict: `rebase --abort`, keep local commits.

- [ ] Failing tests against a temporary bare repo with the real git runner: `creates_orphan_branch_sharing_no_history`, `two_clones_publishing_different_journals_both_survive`, `unreachable_remote_returns_offline_and_keeps_commit`, `conflicting_exclude_edits_return_conflict_and_leave_clean_tree`.
- [ ] Run; fail. Implement. Pass. Commit `brewfleet: data branch store`.

### Task 5: Exclusions and planner

**Files:** Create `lib/brewfleet/exclusions.rb`, `lib/brewfleet/planner.rb`, `test/planner_test.rb`.

**Produces:**
- `Exclusions.load(path)`, `#excluded?(item, os:, host:)`, `#add(key, os: nil, host: nil)`, `#remove(...)`, `#save`. YAML: `{all: [keys], os: {linux: [keys]}, host: {name: [keys]}}`. `brew` entries `formula:git`, `formula:mas` and `formula:ruby` are built-in and cannot be included.
- `Planner.local_changes(scan:, baseline:, fold:) -> [adds(Array<Item>), removes(Array<[Item, cancels]>)]`
- `Planner.converge(fold:, installed:, held:, failures:, now:, confirmed:) -> Plan(install:, uninstall:, pending: [[item, due]], gated: [items])`

Rules: a removal with no live ids is not journaled, except kind `dnf`; `dnf` never appears in a Plan; due when `now - removed_at >= 86_400`; more than 10 due and not all in `confirmed` → `uninstall` empty, `gated` filled; never uninstall an item whose name or aliases match a wanted name; never install a name found in an installed item's aliases; a failure is skipped while its `signature` (sorted live ids, else removed_at) is unchanged.

- [ ] Failing tests, one per rule above plus: `uninstall_waits_until_exactly_24_hours`, `reinstall_after_removal_is_an_add`, `held_item_is_neither_journaled_nor_uninstalled`, `eleven_due_removals_are_gated_ten_are_not`, `excluded_keys_in_baseline_are_not_removals`.
- [ ] Run; fail. Implement. Pass. Commit `brewfleet: exclusions and planner`.

### Task 6: Sync engine

**Files:** Create `lib/brewfleet/state.rb`, `lib/brewfleet/sync.rb`, `test/sync_test.rb`, `test/fleet.rb` (two simulated hosts sharing a bare repo, fake sources, settable clock).

**Produces:**
- `State.load(state_dir)` / `#save` (atomic rename): `baseline` (nil = not initialised), `held`, `failures`, `confirmed`, `blocked`, `skipped`, `last_run`, `last_push`.
- `Sync.new(config:, sources:, store:, state:, journal:, clock:, lookup: ->(cmd) { path_or_nil })`
- `#run(interactive: false, dry_run: false) -> Report`, `#init_preview -> Report`, `#init_apply -> Report`.

Behaviour: the spec's "A sync run" and "First run". Additionally:
- Lock: `flock(LOCK_EX|LOCK_NB)` on `state_dir/lock`; held → return quietly.
- Scan all sources before writing anything. A source that was in the baseline and is now unavailable, or returns nothing where the baseline had 3 or more of that kind, fails the run.
- More than 10 local removals unconfirmed → set `blocked`, journal nothing, converge nothing.
- Save the baseline after journaling, then again after each successful install or uninstall, so a killed run cannot echo its own work.
- Linux: skip a formula when `lookup` finds any of its `bins` outside the brew prefix. For events without `bins`, use the short formula name, except `ripgrep→rg`, `kubernetes-cli→kubectl`, `awscli→aws`, `httpie→http`, `openssl@3→openssl`. Record in `skipped`.
- Stale casks are not journaled by `init`; the preview lists them separately.
- `interactive: true` retries `needs_you` entries and drops the `SUDO_ASKPASS` override.

- [ ] Failing tests: `install_on_A_appears_on_B`, `removal_reaches_B_only_after_24h`, `reinstall_on_A_within_grace_keeps_it_on_B`, `tools_own_installs_are_not_journaled`, `manual_install_during_apply_is_journaled_next_run`, `failed_scan_journals_nothing`, `signed_out_mas_is_not_removal`, `killed_after_first_install_does_not_echo`, `rename_on_A_keeps_app_on_B`, `long_offline_B_is_gated`, `offline_run_publishes_later`, `init_preview_changes_nothing`, `init_never_uninstalls`, `init_holds_previously_removed_item`, `init_skips_stale_cask_record`, `uninitialised_run_does_nothing`, `linux_skips_system_provided_formula`, `dnf_baseline_records_nothing`.
- [ ] Run; fail. Implement. Pass. Commit `brewfleet: sync engine`.

### Task 7: Commands

**Files:** Create `lib/brewfleet/cli.rb`, `lib/brewfleet/notify.rb`, `test/cli_test.rb`.

**Consumes:** everything above. **Produces:** `CLI.run(argv, env: ENV, out: $stdout, **deps) -> Integer` with `sync [--dry-run] [--settle SECONDS]`, `apply [--retry]`, `init [--apply]`, `status`, `log [NAME]`, `keep KEY`, `drop KEY`, `confirm`, `exclude KEY [--os X|--host X]`, `include KEY ...`. A bare name is accepted when it matches one key. `exclude`/`include` work before `init` and publish.

Exit 0 on success and on "not initialised"/"locked" for `sync`; 1 on a failed scan or block; 2 on usage. macOS notification through `osascript` only when the set of blocked or needs-you items changes.

- [ ] Failing tests: `status_lists_pending_needs_you_held_skipped_and_blocked`, `log_shows_who_and_when`, `keep_journals_add_and_clears_hold`, `drop_uninstalls_and_clears_hold`, `confirm_releases_exactly_the_blocked_set`, `ambiguous_name_is_rejected`, `notification_not_repeated`.
- [ ] Run; fail. Implement. Pass. Commit `brewfleet: command line`.

### Task 8: Triggers, install, documentation

**Files:** Create `install`, `templates/it.brewfleet.plist`, `templates/brewfleet.{service,timer,path}`, `README.md`, `test/install_test.rb`. Dotfiles side (Task 9): `install.conf.yaml` gets a `shell` step running `brewfleet/install --data-remote <dotfiles remote>`.

**Produces:** `install [--host NAME] [--data-remote URL]`: idempotent; host defaults to the existing config value, else lowercased `hostname -s`; `--data-remote URL` is required on first install and kept in the config afterwards; links `~/.local/bin/brewfleet`; renders and loads the units. `BREWFLEET_NO_LOAD=1` renders without loading.

Values: launchd `WatchPaths` `<prefix>/Cellar`, `<prefix>/Caskroom`, `/Applications`; `StartCalendarInterval` 12:00; `ThrottleInterval` 60; command `brewfleet sync --settle 30`; `PATH` includes `<prefix>/bin`; logs to `~/Library/Logs/brewfleet.log`. systemd: `PathChanged=<prefix>/Cellar`, `OnCalendar=daily`, `Persistent=true`.

- [ ] Failing tests with a temporary HOME: `renders_units_with_brew_prefix`, `second_run_changes_nothing`, `keeps_existing_host_id`, `first_install_without_data_remote_fails`.
- [ ] Run; fail. Implement, write README (commands, first run, recovery, what the data branch is and how to point it at another remote). Pass.
- [ ] `plutil -lint` the rendered plist; on fedora `systemd-analyze --user verify` the units.
- [ ] Commit `brewfleet: triggers, installer, docs`.

### Task 9: Rollout

- [ ] Add the `install.conf.yaml` step. On every machine a pull of the submodule needs `git submodule update --init brewfleet` (dotfiles `./install` already updates submodules; check, and add it if not). Update the "Every change reaches every machine" notes in `CLAUDE.md` if the submodule changes the rollout steps.

- [ ] `./install` here; confirm `brewfleet status` says not initialised and the log is clean.
- [ ] Push; pull and `./install` on macbook-m4 and fedora (uninitialised machines do nothing).
- [ ] Run `brewfleet init` (preview only) on all three and show the user each preview, plus per host what it would gain: the other hosts' items minus its own. Flag `heroku`, `agg`, `asciinema`, `googleworkspace-cli` and any stale cask still present anywhere.
- [ ] Have a fresh reviewer read the planner and sync code before any `init --apply`.
- [ ] **Stop.** `init --apply` installs software; run it only after the user approves the previews, one machine at a time, then check `status`.
- [ ] Delete `../brewfiles/` once all three are initialised.
