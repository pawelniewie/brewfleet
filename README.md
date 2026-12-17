# brewfleet

Keeps the software you installed on several machines in sync: Homebrew formulae and
casks, App Store apps (via `mas`) and, on Fedora, dnf packages (tracked and reported
only). It runs unattended, records every addition and removal in a history, and never
removes more than you meant to.

Design and reasoning: [docs/design.md](docs/design.md). Build plan: [docs/plan.md](docs/plan.md).

## How it works

Each machine appends its own changes (add / remove) to a journal on a **data branch**
of a git remote you choose. A machine's wanted set is the merge of all journals.
A run scans this machine, journals what you added or removed, pushes, then installs
what the others added and, after a 24-hour grace period, uninstalls what they removed.
Merging does not depend on clocks, and a re-install elsewhere within the grace period
keeps the item.

The code repository holds no data. The data lives on the branch `brewfleet-data` of
the remote given to `install --data-remote`, in a clone the tool owns at
`~/.local/state/brewfleet/data`. Use a private remote: the journals list your software.
Pointing the tool at another remote means re-running `install --data-remote URL` and
deleting that clone; history does not move by itself.

## Install

```sh
./install --data-remote git@github.com:you/dotfiles.git [--host NAME]
```

Writes `~/.config/brewfleet/config.yml` (host id and data remote), links
`~/.local/bin/brewfleet`, and loads the triggers: a launchd agent (macOS) or systemd
user units (Fedora) that run `brewfleet sync` when the Cellar, Caskroom or
`/Applications` change, and once a day. Safe to repeat. Needs Homebrew's portable Ruby
on macOS (installed with Homebrew) or `/usr/bin/ruby` on Linux; no gems.

## First run on a machine

Clean the machine up first: joining takes the union of all machines.

```sh
brewfleet exclude formula:some-game   # optional, works before init
brewfleet init                        # preview, changes nothing
brewfleet init --apply                # journal this machine, install what is missing
```

`init --apply` never uninstalls. Something this machine has that the fleet removed
earlier is **held**: left alone and listed by `status` until you decide with
`brewfleet keep X` (add it back for everyone) or `brewfleet drop X` (uninstall here).
Casks whose app is already gone (stale records) are listed and not added.

## Commands

| Command | Does |
|---|---|
| `sync [--dry-run] [--settle S]` | the unattended run |
| `apply [--retry]` | a sync that may prompt for a password; `--retry` forgets recorded failures |
| `init [--apply]` | preview or join the fleet |
| `status` | pending removals, needs-you, held, skipped, failures, last run and push |
| `log [NAME]` | who added or removed what, and when |
| `keep KEY` / `drop KEY` | resolve a held item |
| `confirm` | allow the batch of more than 10 removals waiting on this machine |
| `exclude KEY [--os OS \| --host HOST]` / `include KEY` | edit `exclude.yml` on the data branch |

`KEY` is `kind:name` (`formula:jq`, `cask:iterm2`, `mas:409183694`, `dnf:htop`); a bare
name works when it matches exactly one key.

## Safety rules

- A failed or empty scan (signed out of the App Store, brew broken) is never a removal.
- More than 10 removals at once, in either direction, wait for `brewfleet confirm`.
- Uninstall is plain `brew uninstall`: never `--force`, `--zap` or `autoremove`; a
  package something depends on is kept and reported.
- Casks that need a password (installer packages) and App Store operations that need
  root are listed as "needs you" and done by `brewfleet apply` in a terminal.
- On Linux a formula is skipped when the system already provides its command.
- Excluded items are untouched in both directions. `git`, `mas` and `ruby` are always
  excluded.

## Recovery

- `status` shows the last error and what is waiting. Logs: `~/Library/Logs/brewfleet.log`
  (macOS) or `journalctl --user -u brewfleet` (Linux).
- Undo a removal within 24 hours by reinstalling the item.
- A conflict on `exclude.yml` is reported by `exclude`; run it again.
- Local state is `~/.local/state/brewfleet/local.json`. Deleting it makes the machine
  uninitialised (it does nothing until `init` is run again); the data branch is the
  shared history and is append-only.

## Development

```sh
test/run                 # all tests, no network, no real brew
test/run test/sync_test.rb
```
