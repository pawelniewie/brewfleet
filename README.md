# brewfleet

**Keep the apps and command-line tools on all your computers the same, automatically.**

Install something with `brew install` or from the App Store on one machine and it
turns up on your others. Remove it and it goes away everywhere, after a day's grace.
brewfleet covers Homebrew formulae and casks, Mac App Store apps (via
[`mas`](https://github.com/mas-cli/mas)) and, on Fedora, dnf packages (tracked and
reported, never changed). It runs in the background, keeps a readable history of who
added or removed what, and refuses to act on anything that looks like a mistake.

It is a small Ruby program with no gems and no server: the only thing you host is a git
remote.

- [What it does](#what-it-does) · [How it works](#how-it-works) · [Install](#install) ·
  [Joining a machine](#joining-a-machine) · [Everyday use](#everyday-use) ·
  [Commands](#commands) · [Safety rules](#safety-rules) · [Troubleshooting](#troubleshooting) ·
  [FAQ](#faq) · [Development](#development) · [License](#license)

## What it does

You own a Mac mini, a MacBook and a Linux box. Today you add `ripgrep` on one of them,
and a month later wonder why the others don't have it. With brewfleet:

```text
MacBook:   brew install ripgrep
              │   (a file watcher notices, ~1 minute later)
              ▼
         journal: "macbook added formula:ripgrep"  ──► pushed to your git remote
              ▼
Mac mini:  next run installs ripgrep        Linux box: ripgrep is already provided
                                                       by the system, so it is skipped

MacBook:   brew uninstall ripgrep
              │
              ▼
         journal: "macbook removed formula:ripgrep"
              ▼  24 hours later, on every other machine:
         brew uninstall ripgrep
```

What you get:

- **One list of software, per kind of install.** Formulae, casks, App Store apps and
  dnf packages are tracked side by side.
- **Changes in both directions.** Additions and removals both travel; nothing is a
  one-off export you have to remember to refresh.
- **A history.** `brewfleet log jq` shows who added or removed it, and when.
- **No surprises.** A broken scan is never read as "you removed everything", mass
  removals wait for your confirmation, and a removal has a 24-hour grace period.

## How it works

Every machine appends its own changes to a **journal** (a small JSON-lines file named
after the machine) kept on a dedicated branch, `brewfleet-data`, of a git remote you
choose. The wanted set is the merge of all journals. A run does four things:

1. **Scan** this machine (`brew info`, `mas list`, `dnf repoquery --userinstalled`).
2. **Journal** what you added or removed since the last run, and push it.
3. **Install** what other machines added and you don't have yet.
4. **Uninstall** what other machines removed, once the 24-hour grace period has passed.

```text
 ┌──────────┐   push / pull    ┌──────────────────────────────┐   push / pull   ┌──────────┐
 │ MacBook  │ ───────────────► │ your git remote              │ ◄────────────── │ Mac mini │
 │ journal  │ ◄─────────────── │ branch brewfleet-data        │ ───────────────►│ journal  │
 └──────────┘                  │  journal/macbook.jsonl       │                 └──────────┘
                               │  journal/mac-mini.jsonl      │
                               │  exclude.yml                 │
                               └──────────────────────────────┘
```

Things worth knowing:

- **Merging doesn't depend on clocks.** A removal names the exact additions it saw, so
  machines with wrong clocks cannot undo each other. Reinstalling something within the
  grace period keeps it.
- **The code repository holds no data.** Your software list lives on the data branch of
  the remote you pass to `install --data-remote`, in a clone brewfleet owns at
  `~/.local/state/brewfleet/data`. **Use a private remote**: the journals list your
  software.
- **Triggers.** On macOS a launchd agent runs `brewfleet sync` when the Cellar,
  Caskroom or `/Applications` change, plus once a day at 12:00. On Fedora, systemd user
  units do the same. If another change happens while a run is in progress, the run looks
  again before it finishes.
- **Platform differences are handled.** On Linux a formula is skipped when the system
  already provides its command (`jq`, `ripgrep`, …), and software that cannot run on a
  platform (`pinentry-mac` on Linux, Homebrew formulae that no longer exist) is shown as
  *skipped*, not as an error.

More detail and the reasoning behind each decision: [docs/design.md](docs/design.md).

## Install

You need a git remote you can push to (a private repository on GitHub is fine) and
Homebrew on each machine. On macOS brewfleet runs on the portable Ruby that ships with
Homebrew; on Linux it uses `/usr/bin/ruby`. No gems.

```sh
git clone git@github.com:pawelniewie/brewfleet.git
cd brewfleet
./install --data-remote git@github.com:you/some-private-repo.git [--host NAME]
```

`install` is safe to repeat. It writes `~/.config/brewfleet/config.yml` (this machine's
id and the data remote), links `~/.local/bin/brewfleet` (put that directory on your
`PATH`), and loads the launchd agent or systemd units. Nothing is synced yet: a new
machine does nothing until you join it.

## Joining a machine

Clean the machine up first: joining takes the union of all machines.

```sh
brewfleet exclude formula:some-game   # optional; works before init
brewfleet init                        # preview: what would be added and installed
brewfleet init --apply                # journal this machine and install what is missing
```

`init --apply` never uninstalls anything. If this machine has something the fleet
removed earlier, that item is **held**: left alone and listed by `brewfleet status`
until you decide with `brewfleet keep X` (add it back for everyone) or
`brewfleet drop X` (uninstall it here).

Some installs need your password (installer-package casks, App Store apps, taking over
an app that is already in `/Applications`). A background run can't ask, so these are
listed under **needs you**. Finish them in a terminal with `brewfleet apply`; it prints
each step and explains every `Password:` prompt.

## Everyday use

You mostly do nothing. Install and remove software the way you always do.

```sh
brewfleet status          # what is pending, held, needs you, skipped or failed
brewfleet log ripgrep     # who added/removed it and when
brewfleet apply           # in a terminal: finish the installs that need a password
brewfleet exclude cask:steam --host mac-mini   # never touch it on one machine/OS
```

The status output groups what needs attention:

| Section | Meaning | What to do |
|---|---|---|
| `needs you` | An install needs a password or an App Store sign-in | `brewfleet apply` in a terminal |
| `held` | The fleet removed it but this machine still has it | `keep` or `drop` it |
| `pending removals` | Removed elsewhere, waiting out the 24 hours | Reinstall it to keep it |
| `waiting for confirm` | More than 10 removals queued | Look, then `brewfleet confirm` |
| `failed` | An install or uninstall failed; the reason is shown | Fix it, then `apply --retry` |
| `skipped` | Not applicable here (already provided by the system, no longer in Homebrew, not available in your App Store account) | Nothing |

## Commands

| Command | Does |
|---|---|
| `sync [--dry-run] [--retry] [--settle S]` | the unattended run; `--retry` forgets recorded failures first |
| `apply [--retry]` | a sync you run in a terminal: shows progress and may ask for your password |
| `init [--apply]` | preview, or join the fleet |
| `status` | pending removals, needs-you, held, skipped, failures, last run and last push |
| `log [NAME]` | who added or removed what, and when |
| `keep KEY` / `drop KEY` | resolve a held item |
| `confirm` | allow the batch of more than 10 removals waiting on this machine |
| `exclude KEY [--os OS \| --host HOST]` / `include KEY` | edit `exclude.yml` on the data branch |

`KEY` is `kind:name` (`formula:jq`, `cask:iterm2`, `mas:409183694`, `dnf:htop`). A bare
name works when it matches exactly one key.

## Safety rules

- A failed or empty scan (signed out of the App Store, brew broken) is never a removal.
- More than 10 removals at once, in either direction, wait for `brewfleet confirm`.
- Uninstall is plain `brew uninstall`: never `--force`, `--zap` or `autoremove`; a
  package something depends on is kept and reported.
- Casks are installed with `--adopt`, so an app already in `/Applications` is taken
  over in place when it is identical, never overwritten.
- Casks that need a password and App Store operations that need root are listed as
  "needs you" and done by `brewfleet apply` in a terminal, never silently.
- Excluded items are untouched in both directions. `git`, `mas` and `ruby` are always
  excluded.

## Troubleshooting

- **See the last error and what is waiting:** `brewfleet status`. Background logs are in
  `~/Library/Logs/brewfleet.log` (macOS) or `journalctl --user -u brewfleet` (Linux).
- **A failure that has since been fixed:** `brewfleet sync --retry` forgets recorded
  failures and tries again unattended; `brewfleet apply --retry` does the same in a
  terminal.
- **Undo a removal:** reinstall the item within 24 hours.
- **`exclude` says a concurrent edit won:** another machine changed `exclude.yml` at the
  same moment; run it again.
- **Start over on one machine:** delete `~/.local/state/brewfleet/local.json`. The
  machine becomes uninitialised and does nothing until `brewfleet init` is run again;
  the data branch is the shared, append-only history and is untouched.
- **Change the data remote:** re-run `./install --data-remote URL` and delete the clone
  at `~/.local/state/brewfleet/data`; history does not move by itself.

## FAQ

**How is this different from a Brewfile (`brew bundle`)?** A Brewfile is a file you keep
up to date by hand and apply with a command. brewfleet notices changes itself, records
removals as well as additions, handles App Store apps and Fedora, and merges what
several machines did independently.

**Does it need a server or account?** No. Any git remote you can push to works.

**Will it ever uninstall something I want?** Only if another machine removed it, the
24-hour grace period passed, and you haven't excluded it. A reinstall in the meantime
cancels the removal, and large batches ask first.

**What about apps I installed by dragging them into `/Applications`?** They are ignored
until a cask for them is installed; an existing app is adopted when a cask install finds
an identical one.

**Can I use it with one machine?** Yes, but the history is the only benefit. Its value
starts at two.

## Development

```sh
test/run                       # all tests; no network, no real brew
test/run test/sync_test.rb     # one file
```

Layout: `lib/brewfleet/` holds the sources (`sources/brew.rb`, `mas.rb`, `dnf.rb`), the
journal and its merge (`journal.rb`), the planner (`planner.rb`), the sync run
(`sync.rb`) and the CLI (`cli.rb`). Tests use a scripted runner and an in-memory fleet,
so they never touch your real machine. The build plan that produced it is in
[docs/plan.md](docs/plan.md).

## License

[MIT](LICENSE) © 2026 Pawel Niewiadomski.
