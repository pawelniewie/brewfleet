require "helper"

def git(dir, *args)
  r = Brewfleet::Shell.run(["git", "-C", dir, *args])
  raise "git #{args.join(" ")}: #{r.err}" unless r.ok

  r.out
end

# A bare remote seeded with an unrelated master branch, to prove the data branch shares no history.
def bare_remote(root)
  bare = File.join(root, "remote.git")
  Brewfleet::Shell.run(["git", "init", "-q", "--bare", "-b", "master", bare])
  seed = File.join(root, "seed")
  Brewfleet::Shell.run(["git", "init", "-q", "-b", "master", seed])
  File.write(File.join(seed, "README"), "dotfiles")
  git(seed, "add", ".")
  git(seed, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "seed")
  git(seed, "push", "-q", bare, "master")
  bare
end

def store(root, name, remote)
  Brewfleet::Store.new(dir: File.join(root, name), remote: remote, branch: "brewfleet-data", runner: Brewfleet::Shell.method(:run))
end

test("creates_orphan_branch_sharing_no_history") do
  tmpdir do |d|
    remote = bare_remote(d)
    s = store(d, "a", remote)
    assert_equal :ok, s.ensure!
    File.write(File.join(s.dir, "x"), "1")
    assert_equal :ok, s.publish("first")
    assert git(remote, "rev-parse", "--verify", "brewfleet-data").strip.size == 40
    assert_equal "", Brewfleet::Shell.run(["git", "-C", remote, "merge-base", "master", "brewfleet-data"]).out.strip
    assert git(remote, "rev-parse", "master").strip == git(d + "/seed", "rev-parse", "master").strip, "master untouched"
  end
end

test("two_clones_publishing_different_journals_both_survive") do
  tmpdir do |d|
    remote = bare_remote(d)
    a = store(d, "a", remote)
    b = store(d, "b", remote)
    a.ensure!
    b.ensure!
    FileUtils.mkdir_p(File.join(a.dir, "journal"))
    FileUtils.mkdir_p(File.join(b.dir, "journal"))
    File.write(File.join(a.dir, "journal/a.jsonl"), "a\n")
    File.write(File.join(b.dir, "journal/b.jsonl"), "b\n")
    assert_equal :ok, a.publish("a")
    assert_equal :ok, b.publish("b")
    assert_equal :ok, a.refresh
    assert File.exist?(File.join(a.dir, "journal/b.jsonl"))
    assert File.exist?(File.join(b.dir, "journal/a.jsonl"))
  end
end

test("clean_publish_returns_clean") do
  tmpdir do |d|
    s = store(d, "a", bare_remote(d))
    s.ensure!
    File.write(File.join(s.dir, "x"), "1")
    s.publish("one")
    assert_equal :clean, s.publish("nothing")
  end
end

test("unreachable_remote_returns_offline_and_keeps_commit") do
  tmpdir do |d|
    remote = bare_remote(d)
    s = store(d, "a", remote)
    s.ensure!
    File.rename(remote, remote + ".gone")
    File.write(File.join(s.dir, "x"), "1")
    assert_equal :offline, s.publish("while offline")
    assert git(s.dir, "log", "--format=%s").include?("while offline")
    File.rename(remote + ".gone", remote)
    assert_equal :ok, s.publish("later")
    assert git(remote, "log", "--format=%s", "brewfleet-data").include?("while offline")
  end
end

test("conflicting_exclude_edits_keep_the_remote_version_and_still_publish") do
  tmpdir do |d|
    remote = bare_remote(d)
    a = store(d, "a", remote)
    b = store(d, "b", remote)
    a.ensure!
    b.ensure!
    File.write(File.join(a.dir, "exclude.yml"), "all: [a]\n")
    File.write(File.join(b.dir, "exclude.yml"), "all: [b]\n")
    File.write(File.join(b.dir, "journal-b"), "j\n")
    assert_equal :ok, a.publish("a")
    assert_equal :ok, b.publish("b")
    assert_equal "", git(b.dir, "status", "--porcelain").strip
    assert_equal "all: [a]\n", File.read(File.join(b.dir, "exclude.yml")), "upstream wins on a conflicting file"
    assert git(remote, "show", "brewfleet-data:journal-b").include?("j"), "b's other files reach the remote"
  end
end

test("signing_failure_falls_back_to_unsigned_in_the_clone_only") do
  tmpdir do |d|
    s = store(d, "a", bare_remote(d))
    s.ensure!
    git(s.dir, "config", "commit.gpgsign", "true")
    git(s.dir, "config", "gpg.format", "openpgp")
    git(s.dir, "config", "gpg.program", "/usr/bin/false")
    File.write(File.join(s.dir, "x"), "1")
    assert_equal :ok, s.publish("signed?")
    assert_equal "false", git(s.dir, "config", "--local", "commit.gpgsign").strip
  end
end

test("ensure_offline_on_first_clone_returns_offline") do
  tmpdir do |d|
    assert_equal :offline, store(d, "a", File.join(d, "nope.git")).ensure!
  end
end

test("existing_clone_is_reused") do
  tmpdir do |d|
    remote = bare_remote(d)
    store(d, "a", remote).ensure!
    s = store(d, "a", remote)
    assert_equal :ok, s.ensure!
  end
end
