# brewfleet: design

Status: approved 2026-12-16. `brewfleet` is a working name.

## Why

Installed software drifts between machines. Five hand-dumped Brewfiles exist and
nothing uses them. Install something on one machine and it should appear on the
others, installed the same way; remove it and it should disappear from them.

## Goals

- Mirror top-level software across machines: Homebrew formulae and casks, and App
  Store apps, keeping the install method.
- Track additions and removals automatically, with a readable history.
- Run unattended; never destroy more than the user meant to.
- Track dnf installs on Fedora.
- Self-contained: its own repository (`pawelniewie/brewfleet`, private at first), mounted in dotfiles as a git submodule at `brewfleet/`.

## Non-goals

- Upgrading packages, syncing app settings, or managing apps installed by hand.
- A pending/approval queue (possible later).
- Per-machine package lists. Exclusions (below) are not lists to install.

## Anti-goals

A sync that mass-uninstalls after a broken scan, silently brings back removed
software, or needs babysitting.

## Approaches

| Approach | Trade-off |
|---|---|
| Shared list plus a per-machine "last synced" record | Smallest; git conflicts on the shared file, little history |
| Per-machine snapshots, shared list derived | Clear history; telling "removed" from "not yet installed" is fiddly |
| **Change journal per machine (chosen)** | History is the data, no git conflicts; slightly more code |

## Layout

Code and data are separate.

```
brewfleet/ (own repo)        code and docs only
  bin/brewfleet              launcher: picks a Ruby, runs lib/
  lib/brewfleet/             journal, state, sources/{brew,mas,dnf}, sync
  templates/                 launchd plists, systemd units
  test/
  docs/design.md
  install                    writes config, installs the timers and watchers

~/.config/brewfleet/config.yml      host id, data remote and branch
~/.local/state/brewfleet/data/      dedicated clone holding the journals
~/.local/state/brewfleet/local.json baseline, held items, failures
```

The data never lives in the dotfiles checkout or on `master`: that checkout
carries unrelated local changes and is shared between sessions. The tool owns its
clone, so fetch, rebase and retry are safe there. It never force-pushes.
The data remote is always given explicitly (`install --data-remote URL`), never
inferred: the tool's own repository holds code only and may become public, while the
journals list what is installed. The default branch is the orphan branch
`brewfleet-data`. For these machines the remote is the dotfiles remote.

The host id is fixed in the config at install time, because macOS hostnames change.

Dotfiles integration is the submodule plus one `shell` line in `install.conf.yaml`
calling `brewfleet/install --data-remote ...`. The tool does not depend on dotbot or
on anything outside its own repository.

## Data

`journal/<host>.jsonl`, append-only, written only by that host. `exclude.yml` is
edited by hand.

```json
{"id":"mini-m4-000042","at":"2026-12-16T10:00:00Z","op":"add","kind":"formula","name":"jq"}
{"id":"mac-000007","at":"2026-12-17T09:00:00Z","op":"remove","kind":"formula","name":"jq","cancels":["mini-m4-000042"]}
```

- `kind` is `formula`, `cask`, `mas` or `dnf`.
- `name` is tap-qualified for third-party taps (`heroku/brew/heroku`), so
  installing it adds the tap. For `mas` it is the numeric app id, plus a `label`.
- A removal lists the add ids it saw (`cancels`). An item is wanted if it has any
  add that no removal cancels. A re-add made meanwhile on another machine
  therefore survives, and merging does not depend on machine clocks. Clocks are
  used only for the grace period and for display.

## What counts as installed

- Formulae: `brew info --json=v2 --installed`, installed-on-request only.
- Casks: the same command. A cask whose app is gone from `/Applications` is a
  stale record: `init` lists it and does not journal it.
- App Store: `mas list`.
- dnf: `dnf repoquery --userinstalled`.

The tool calls these commands and parses their output; it does not load Homebrew
internals. `brewfleet` and what it needs (git, mas) are never removed.

## A sync run

1. Take a lock. Exit if another run holds it.
2. Scan. If any source fails, stop: a failed scan is never a removal.
3. Compare with the baseline; journal additions and removals. If removals exceed
   10 items, stop and ask for `brewfleet confirm`.
4. Commit, fetch, rebase, push. Offline is fine: it pushes next time.
5. Fold all journals into the wanted set.
6. Install wanted items that are missing. Uninstall present items whose removal is
   at least 24 hours old. If more
   than 10 such uninstalls are due, for example on a machine that was offline for
   months, do none of them until `brewfleet confirm` on this machine.
7. Set the baseline to the step 2 scan plus the changes this run made
   successfully. So the tool's own installs are not journaled, and anything the
   user installs while it runs is picked up next time.

Undoing a mistaken removal: reinstall within 24 hours.

### Unattended limits

The background job never asks for a password. Operations that need one (casks with
installer packages, decided from the cask's artifacts before starting, so none
is left half-removed; some `mas` operations) or an App Store sign-in are listed as
"needs you" and run by `brewfleet apply` in a terminal.

- Uninstall is plain `brew uninstall`: never `--force`, `--zap` or `autoremove`.
  If something depends on the package, it is kept and reported.
- Installs never upgrade what is already there.
- An install that fails (not available on this OS, app already present from
  another source) is reported once and retried only when the user asks or the
  wanted entry changes. It is not a removal.
- Before uninstalling, names are resolved to current names, so a renamed cask or
  formula cannot uninstall its own replacement.

## First run on a machine

Two steps, so nothing changes before it has been seen.

1. `brewfleet init` shows what would be added to the fleet and what would be
   installed here. It changes nothing.
2. `brewfleet init --apply` journals this machine's items as additions, then
   installs what is missing. It never uninstalls.

If this machine still has something the fleet removed earlier, it is **held**:
left installed, not re-added, and listed until the user runs `brewfleet keep X`
(add it back for everyone) or `brewfleet drop X` (uninstall it here).

Because the first runs take the union of all machines, clean each machine up
before initialising it. A machine joins only by running `init`.

## Exclusions

`exclude.yml` lists items never journaled or installed, for everywhere, for an OS,
or for a host. It exists for things like a game or a media server that belong on
one machine.

Excluded means untouched there: not journaled, installed or uninstalled, even if
the fleet removed it earlier. `exclude.yml` lives on the data branch and is edited
with `brewfleet exclude`, which works before the machine has run `init`, so
exclusions can be in place before the first `init --apply`.

## Linux

- Formulae are mirrored, except one whose command the system already provides
  (from dnf or elsewhere): it is skipped and listed in `status`. Casks and `mas`
  do not apply.
- dnf installs are journaled from a first baseline, which records nothing, and are
  reported only. Mirroring them waits for a second Linux machine.

## Triggers

- macOS: a launchd agent with `WatchPaths` on the Cellar, Caskroom and
  `/Applications`, plus a daily schedule.
- Fedora: a systemd user `.path` unit on the Cellar, plus a daily timer.
- Each run waits briefly so a burst of installs becomes one run.
- dnf changes, and a dependency becoming user-requested, change no watched
  directory and are caught by the daily run.

## Commands

| Command | Does |
|---|---|
| `sync [--dry-run]` | the unattended run |
| `apply` | a sync that may prompt for a password |
| `init [--apply]` | join a machine |
| `status` | pending removals, needs-you, held, failures, last run, last push |
| `log [name]` | history: who added or removed what, and when |
| `keep` / `drop` | resolve a held item |
| `confirm` | allow this machine's large batch of removals (journaling or uninstalling) |
| `exclude X` / `include X` | edit `exclude.yml` (`--os`, `--host`), commit and push |

When something needs the user, macOS shows a notification and `status` says why.

## Runtime

Ruby, standard library only. macOS: Homebrew's portable Ruby
(`$(brew --repository)/Library/Homebrew/vendor/portable-ruby/current/bin/ruby`),
never `/usr/bin/ruby` (2.6). Fedora: `/usr/bin/ruby`, which Homebrew uses there.
Never `brew ruby`: it switches on Homebrew developer mode.

Unattended commits are signed with the existing git setup (checked on mini-m4 with
no SSH agent); the builder verifies the other machines and, if signing fails,
turns it off in the data clone only.

## Testing

Sources are behind an interface, so tests use fake `brew`, `mas` and `dnf` with
temporary git repositories: two simulated hosts covering add, remove, grace,
concurrent re-add, failed scan, large removal, first run, held items, offline.

## Left to the builder

Internal class design, output formatting, the test framework (whatever the chosen
Ruby provides), and checking current `mas` and `brew` behaviour around passwords
and tap trust.
