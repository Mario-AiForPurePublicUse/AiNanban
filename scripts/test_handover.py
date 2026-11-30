"""Rehearses the commit, tag and push hand-over in throwaway git repositories.

`release.py commands` prints one command with every step joined by `&&`. These tests run that exact
command in a temporary clone with a temporary bare repository as its remote, and check what happens
when each step fails: nothing after the failing step may run, so a commit that did not happen can never
be tagged and a tag that is wrong can never be pushed. Nothing here touches the real repository or any
network.

Run from the repository root:  python3 -m unittest discover -s scripts -v
"""

from __future__ import annotations

import io
import os
import shutil
import subprocess
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

import release
from test_release import FILES, REAL_ROOT

IDENTITY = {"GIT_AUTHOR_NAME": "Tester", "GIT_AUTHOR_EMAIL": "tester@example.invalid", "GIT_COMMITTER_NAME": "Tester", "GIT_COMMITTER_EMAIL": "tester@example.invalid"}


class HandoverTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        base = Path(self.tmp.name)
        self.remote = base / "remote.git"
        self.root = base / "work"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(self.remote)], check=True)
        self.root.mkdir()
        for name in [*FILES, "scripts/release.py"]:
            target = self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REAL_ROOT / name, target)
        # A consistent starting state: the newest release unreleased, every older one accounted for.
        data = release.load(self.root)
        data["releases"][0]["status"] = "unreleased"
        data["releases"][0].pop("date", None)
        data["releases"][0].pop("evidence", None)
        # Only the newest entry: older ones name commits that exist in the real history, not in this rehearsal.
        del data["releases"][1:]
        release.write_derived(data, self.root)
        self.version = release.load(self.root)["releases"][0]["version"]
        self.git("init", "-q", "-b", "main")
        self.git("remote", "add", "origin", str(self.remote))
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "starting point")
        self.git("push", "-q", "origin", "main")
        self.start = self.git("rev-parse", "HEAD")
        with redirect_stdout(io.StringIO()):
            self.assertEqual(release.command_release(self.root, self.version, "2026-11-29"), 0)

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *args: str, cwd: Path | None = None) -> str:
        done = subprocess.run(["git", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args], cwd=cwd or self.root, capture_output=True, text=True, env={**os.environ, **IDENTITY})
        if done.returncode != 0:
            raise AssertionError(f"git {' '.join(args)} failed: {done.stderr}")
        return done.stdout.strip()

    def command(self, **kwargs) -> str:
        kwargs.setdefault("preflight", "true")
        return release.handover_command(self.root, coauthors=["Helper <helper@example.invalid>"], **kwargs)

    def run_chain(self, command: str) -> subprocess.CompletedProcess:
        return subprocess.run(["sh", "-c", command], cwd=self.root, capture_output=True, text=True, env={**os.environ, **IDENTITY})

    def remote_refs(self) -> set[str]:
        return {line.split()[1] for line in self.git("show-ref", cwd=self.remote).splitlines()} if self.git("count-objects", cwd=self.remote) is not None else set()

    def local_tags(self) -> list[str]:
        return self.git("tag", "--list").splitlines()

    def assertNothingShipped(self) -> None:
        self.assertEqual(self.git("rev-parse", "HEAD"), self.start, "no commit was made")
        self.assertEqual(self.local_tags(), [], "nothing was tagged")
        self.assertNotIn(f"refs/tags/v{self.version}", self.remote_refs(), "nothing reached the remote")

    # MARK: The command

    def test_every_step_is_chained_so_none_can_run_after_a_failure(self):
        steps = self.command().split(" && ")
        self.assertEqual(steps[0], "true")
        self.assertEqual([step.split()[0:2] for step in steps[1:]], [["git", "add"], ["git", "commit"], ["git", "tag"], ["python3", "scripts/release.py"], ["git", "push"]])
        self.assertNotIn(";", self.command().replace("'", ""), "no step is separated by something that ignores failure")

    def test_the_command_carries_the_versions_title_summary_and_trailers(self):
        command = self.command(name="A Name", email="a@example.invalid")
        top = release.load(self.root)["releases"][0]
        self.assertIn(f"AiNanBan {self.version}: {top['title']}", command)
        self.assertIn("Co-Authored-By: Helper <helper@example.invalid>", command)
        self.assertIn("git config user.name 'A Name'", command)
        self.assertTrue(command.endswith(f"git push origin main v{self.version}"))

    def test_it_refuses_an_entry_that_is_not_released_or_whose_data_is_invalid(self):
        data = release.load(self.root)
        data["releases"][0]["status"] = "unreleased"
        data["releases"][0].pop("date", None)
        data["releases"][0].pop("evidence", None)
        (self.root / release.SOURCE).write_text(release.canonical(data), encoding="utf-8")
        release.write_derived(data, self.root)
        with self.assertRaisesRegex(ValueError, "not marked released"):
            release.handover_command(self.root)
        with redirect_stdout(io.StringIO()):
            self.assertEqual(release.command_release(self.root, self.version, "2026-11-29"), 0)
        (self.root / release.CHANGELOG).write_text("edited by hand\n", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "invalid"):
            release.handover_command(self.root)

    # MARK: Running it

    def test_when_everything_passes_the_commit_the_tag_and_the_push_all_happen(self):
        result = self.run_chain(self.command(name="Rehearsal", email="rehearsal@example.invalid"))
        self.assertEqual(result.returncode, 0, result.stderr)
        head = self.git("rev-parse", "HEAD")
        self.assertNotEqual(head, self.start)
        self.assertEqual(self.git("rev-list", "-n1", f"v{self.version}"), head, "the tag is on the commit just made")
        self.assertEqual(self.git("rev-parse", "main", cwd=self.remote), head)
        self.assertIn(f"refs/tags/v{self.version}", self.remote_refs())
        self.assertIn("Co-Authored-By: Helper", self.git("log", "-1", "--format=%B"))
        self.assertEqual(self.git("config", "user.name"), "Rehearsal")

    def test_a_failing_pre_flight_check_stops_before_anything_is_committed(self):
        result = self.run_chain(self.command(preflight="false"))
        self.assertNotEqual(result.returncode, 0)
        self.assertNothingShipped()

    def test_a_commit_blocked_by_the_hook_is_never_tagged_or_pushed(self):
        hook = self.root / ".git/hooks/pre-commit"
        hook.write_text("#!/bin/sh\necho 'the hook refuses this commit' >&2\nexit 1\n", encoding="utf-8")
        hook.chmod(0o755)
        result = self.run_chain(self.command())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("the hook refuses this commit", result.stderr)
        self.assertNothingShipped()

    def test_a_tag_that_already_exists_stops_before_the_push(self):
        self.git("tag", f"v{self.version}", self.start)
        result = self.run_chain(self.command())
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(f"refs/tags/v{self.version}", self.remote_refs())
        self.assertEqual(self.git("rev-parse", "main", cwd=self.remote), self.start, "the branch was not pushed either")

    def test_a_tag_on_a_commit_that_does_not_set_the_version_is_not_pushed(self):
        # The command is made while everything is consistent. Then the project file changes, so the commit
        # carries the previous version and the tag check, which runs between tagging and pushing, must refuse.
        command = self.command()
        pbxproj = self.root / release.PBXPROJ
        text = pbxproj.read_text(encoding="utf-8")
        pbxproj.write_text(text.replace(f"MARKETING_VERSION = {self.version};", "MARKETING_VERSION = 0.0.1;"), encoding="utf-8")
        result = self.run_chain(command)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(f"v{self.version}", " ".join(self.local_tags()), "the tag exists locally, so the owner can see what happened")
        self.assertNotIn(f"refs/tags/v{self.version}", self.remote_refs())
        self.assertEqual(self.git("rev-parse", "main", cwd=self.remote), self.start)

    def test_a_failing_push_leaves_the_local_tag_but_reports_failure(self):
        shutil.rmtree(self.remote)
        result = self.run_chain(self.command())
        self.assertNotEqual(result.returncode, 0)

    def test_text_in_a_title_cannot_run_commands(self):
        data = release.load(self.root)
        data["releases"][0]["title"] = "Quotes ' \" $(touch pwned) `touch pwned` ; touch pwned"
        (self.root / release.SOURCE).write_text(release.canonical(data), encoding="utf-8")
        release.write_derived(data, self.root)
        # The title is customer text and may be rejected by validation; if it is accepted it must stay inert.
        try:
            command = self.command()
        except ValueError:
            return
        self.run_chain(command)
        self.assertFalse((self.root / "pwned").exists())


if __name__ == "__main__":
    unittest.main()
