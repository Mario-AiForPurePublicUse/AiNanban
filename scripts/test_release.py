"""Tests for scripts/release.py.

Each test copies the files the script reads into a temporary directory, puts them in a known state
(the newest release unreleased), breaks one thing, and expects the check to say so. The tests do
not depend on which version is current or whether it has been released, so they keep passing after
`release.py release` is run and after every version bump.

Run from the repository root:  python3 -m unittest discover -s scripts -v
"""

from __future__ import annotations

import copy
import io
import json
import shutil
import subprocess
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

import release

REAL_ROOT = Path(__file__).resolve().parent.parent
FILES = [
    release.SOURCE, release.BUNDLED, release.CHANGELOG, release.PBXPROJ, release.README,
    release.CALL_SPEC, release.OPENAPI,
]


def bump_minor(version: str) -> str:
    major, minor, _ = release.semver(version)
    return f"{major}.{minor + 1}.0"


class ReleaseCheckTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        for name in FILES:
            target = self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REAL_ROOT / name, target)
        # Known starting state: the newest release is unreleased, whatever the real repository says.
        data = self.data()
        data["releases"][0]["status"] = "unreleased"
        data["releases"][0].pop("date", None)
        data["releases"][0].pop("evidence", None)
        # Older entries must not be a skipped, unclaimed version either, or releasing the newest
        # would be refused for a reason unrelated to the test.
        for older in data["releases"][1:]:
            if older["status"] == "unreleased" and not older.get("includedIn"):
                older["includedIn"] = data["releases"][0]["version"]
        release.write_derived(data, self.root)
        top = self.data()["releases"][0]
        self.version, self.build = top["version"], top["build"]

    def tearDown(self):
        self.tmp.cleanup()

    # MARK: Helpers

    def data(self) -> dict:
        return release.load(self.root)

    def write_source(self, data: dict) -> None:
        (self.root / release.SOURCE).write_text(release.canonical(data), encoding="utf-8")

    def check(self) -> tuple[int, str]:
        output = io.StringIO()
        with redirect_stdout(output):
            code = release.command_check(self.root, tags=False)
        return code, output.getvalue()

    def edit(self, name: str, old: str, new: str) -> None:
        path = self.root / name
        text = path.read_text(encoding="utf-8")
        self.assertIn(old, text)
        path.write_text(text.replace(old, new), encoding="utf-8")

    def assertFails(self, expected: str) -> None:
        code, output = self.check()
        self.assertEqual(code, 1, output)
        self.assertIn(expected, output)

    def first_released_index(self) -> int:
        return next(i for i, r in enumerate(self.data()["releases"]) if r["status"] == "released")

    # MARK: The repository itself

    def test_the_real_repository_is_consistent(self):
        output = io.StringIO()
        with redirect_stdout(output):
            code = release.command_check(REAL_ROOT, tags=False)
        self.assertEqual(code, 0, output.getvalue())

    def test_the_known_starting_state_is_consistent(self):
        code, output = self.check()
        self.assertEqual(code, 0, output)

    # MARK: Inconsistent versions

    def test_detects_a_marketing_version_that_disagrees_with_the_source(self):
        self.edit(release.PBXPROJ, f"MARKETING_VERSION = {self.version};", "MARKETING_VERSION = 0.0.9;")
        self.assertFails("app target is 0.0.9")

    def test_detects_a_build_number_that_disagrees_with_the_source(self):
        wrong = self.build + 5
        self.edit(release.PBXPROJ, f"CURRENT_PROJECT_VERSION = {self.build};", f"CURRENT_PROJECT_VERSION = {wrong};")
        self.assertFails(f"build {wrong}")

    def test_the_test_target_may_keep_its_own_version(self):
        text = (self.root / release.PBXPROJ).read_text(encoding="utf-8")
        self.assertIn("MARKETING_VERSION = 1.0;", text)
        code, output = self.check()
        self.assertEqual(code, 0, output)

    def test_detects_a_readme_that_shows_another_version(self):
        self.edit(release.README, f"badge/version-{self.version}-informational", "badge/version-0.0.1-informational")
        self.assertFails("version badge shows 0.0.1")

    def test_detects_a_changelog_edited_by_hand(self):
        self.edit(release.CHANGELOG, f"## {self.version} (build {self.build}), unreleased", f"## {self.version} (build {self.build}), 2099-01-01")
        self.assertFails("CHANGELOG.md does not match")

    def test_detects_a_stale_bundled_history(self):
        title = self.data()["releases"][0]["title"]
        self.edit(release.BUNDLED, f'"title": "{title}"', '"title": "Something else"')
        self.assertFails("ReleaseHistory.json does not match")

    def test_detects_a_missing_bundled_history(self):
        (self.root / release.BUNDLED).unlink()
        self.assertFails("ReleaseHistory.json is missing")

    # MARK: Missing or unsuitable release notes

    def test_detects_a_release_with_no_notes(self):
        data = self.data()
        for key, _ in release.CATEGORIES:
            data["releases"][0].pop(key, None)
        self.write_source(data)
        self.assertFails("missing release notes")

    def test_limitations_alone_are_not_release_notes(self):
        data = self.data()
        for key in release.CHANGE_KEYS:
            data["releases"][0].pop(key, None)
        data["releases"][0]["limitations"] = ["Something is missing."]
        self.write_source(data)
        self.assertFails("missing release notes")

    def test_detects_a_missing_title_or_summary(self):
        data = self.data()
        data["releases"][0]["summary"] = " "
        self.write_source(data)
        self.assertFails("missing summary")

    def test_detects_a_misspelled_category_instead_of_silently_dropping_it(self):
        data = self.data()
        data["releases"][0]["feature"] = ["a typo that would otherwise vanish"]
        self.write_source(data)
        self.assertFails("unknown keys ['feature']")

    def test_the_new_command_adds_an_entry_that_fails_until_it_has_notes(self):
        next_version = bump_minor(self.version)
        with redirect_stdout(io.StringIO()):
            self.assertEqual(release.command_new(self.root, next_version), 0)
        added = self.data()["releases"][0]
        self.assertEqual((added["version"], added["build"]), (next_version, self.build + 1))
        self.assertFails("missing release notes")

    # MARK: Customer-facing text

    def test_rejects_internal_detail_in_customer_text(self):
        for text, what in [
            ("Fixed a crash in ChatStore.swift", "a file name"),
            ("Moved data to /Users/mac/Library", "a file path"),
            ("Added the `Unblocked` helper", "code formatting"),
            ("See https://internal.example/ticket", "a web address"),
            ("Pinned to 15fed4eafb456c6fcb2a1165f19ac609670ed14b", "a long hexadecimal string"),
            ("TODO describe this", "placeholder text"),
        ]:
            with self.subTest(what):
                data = self.data()
                data["releases"][0]["improvements"] = [text]
                self.write_source(data)
                self.assertFails(what)

    def test_engineering_notes_may_use_technical_detail_but_never_ship_in_the_app(self):
        data = self.data()
        data["releases"][0]["engineering"] = ["Changed `PersistedValue` in Core/PersistedValue.swift"]
        self.write_source(data)
        release.write_derived(self.data(), self.root)
        code, output = self.check()
        self.assertEqual(code, 0, output)
        bundled = (self.root / release.BUNDLED).read_text(encoding="utf-8")
        self.assertNotIn("PersistedValue", bundled)
        self.assertNotIn("engineering", bundled)
        self.assertIn("PersistedValue", (self.root / release.CHANGELOG).read_text(encoding="utf-8"))

    def test_the_bundled_history_omits_categories_without_entries(self):
        data = self.data()
        data["releases"][0].pop("fixes", None)
        data["releases"][0].pop("security", None)
        self.write_source(data)
        release.write_derived(self.data(), self.root)
        top = json.loads((self.root / release.BUNDLED).read_text(encoding="utf-8"))["releases"][0]
        self.assertNotIn("fixes", top)
        self.assertNotIn("security", top)

    # MARK: Ordering, builds and release status

    def test_detects_versions_out_of_order(self):
        data = self.data()
        data["releases"][0], data["releases"][1] = data["releases"][1], data["releases"][0]
        self.write_source(data)
        self.assertFails("strictly descending")

    def test_detects_a_build_number_that_does_not_increase(self):
        data = self.data()
        data["releases"][0]["build"] = data["releases"][1]["build"]
        self.write_source(data)
        self.assertFails("build numbers must increase")

    def test_detects_an_invalid_version(self):
        data = self.data()
        data["releases"][0]["version"] = "0.4"
        self.write_source(data)
        self.assertFails("MAJOR.MINOR.PATCH")

    def test_a_released_version_needs_a_date_and_evidence(self):
        data = self.data()
        index = self.first_released_index()
        data["releases"][index].pop("date")
        data["releases"][index].pop("evidence")
        self.write_source(data)
        code, output = self.check()
        self.assertEqual(code, 1)
        self.assertIn("needs a date", output)
        self.assertIn("needs evidence", output)

    def test_an_unreleased_version_must_not_pretend_to_have_a_date(self):
        data = self.data()
        data["releases"][0]["date"] = "2099-01-01"
        self.write_source(data)
        self.assertFails("must not have a date")

    def test_a_skipped_unreleased_version_must_say_what_shipped_it(self):
        data = self.data()
        data["releases"][0].update(status="released", date="2099-01-01", evidence={"tag": f"v{self.version}"})
        # Make the next entry down an unreleased one that nothing includes.
        data["releases"][1].update(status="unreleased")
        data["releases"][1].pop("includedIn", None)
        data["releases"][1].pop("date", None)
        data["releases"][1].pop("evidence", None)
        self.write_source(data)
        self.assertFails("unreleased but older than a released version")

    def test_release_marks_the_newest_entry_and_keeps_every_file_in_step(self):
        with redirect_stdout(io.StringIO()):
            self.assertEqual(release.command_release(self.root, self.version, "2099-01-01"), 0)
        top = self.data()["releases"][0]
        self.assertEqual((top["status"], top["date"], top["evidence"]), ("released", "2099-01-01", {"tag": f"v{self.version}"}))
        code, check_output = self.check()
        self.assertEqual(code, 0, check_output)
        self.assertIn("2099-01-01", (self.root / release.CHANGELOG).read_text(encoding="utf-8"))

    def test_release_refuses_to_release_twice(self):
        with redirect_stdout(io.StringIO()):
            self.assertEqual(release.command_release(self.root, self.version, "2099-01-01"), 0)
            self.assertEqual(release.command_release(self.root, self.version, "2099-01-01"), 1)

    def test_release_refuses_to_pass_over_a_version_that_was_neither_released_nor_included(self):
        data = self.data()
        data["releases"][1].update(status="unreleased")
        for key in ("includedIn", "date", "evidence"):
            data["releases"][1].pop(key, None)
        self.write_source(data)
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(release.command_release(self.root, self.version, "2099-01-01"), 1)
        self.assertIn("includedIn", output.getvalue())
        self.assertEqual(self.data()["releases"][0]["status"], "unreleased", "a refused release must change nothing")

    def test_release_refuses_an_older_entry(self):
        older = self.data()["releases"][1]["version"]
        with redirect_stdout(io.StringIO()):
            self.assertEqual(release.command_release(self.root, older, None), 1)

    # MARK: Compatibility information

    def test_detects_a_minimum_ios_that_disagrees_with_the_project(self):
        data = self.data()
        data["compatibility"]["minimumIOS"] = "1.0"
        self.write_source(data)
        self.assertFails("minimumIOS is 1.0")

    def test_detects_a_telephone_spec_version_that_disagrees_with_the_spec_file(self):
        declared = self.data()["compatibility"]["telephonySpec"]
        spec_path = self.root / release.CALL_SPEC
        spec = json.loads(spec_path.read_text(encoding="utf-8"))
        spec["specVersion"] = "9.9.9"
        spec_path.write_text(json.dumps(spec), encoding="utf-8")
        self.assertFails(f"telephonySpec is {declared} but")

    def test_detects_an_api_contract_version_that_disagrees_with_the_contract_file(self):
        declared = self.data()["compatibility"]["apiContract"]
        path = self.root / release.OPENAPI
        contract = json.loads(path.read_text(encoding="utf-8"))
        contract["info"]["version"] = "9.9.9"
        path.write_text(json.dumps(contract), encoding="utf-8")
        self.assertFails(f"apiContract is {declared} but")

    # MARK: Sync

    def test_sync_repairs_every_derived_file(self):
        self.edit(release.PBXPROJ, f"MARKETING_VERSION = {self.version};", "MARKETING_VERSION = 0.0.9;")
        self.edit(release.README, f"badge/version-{self.version}-informational", "badge/version-0.0.1-informational")
        (self.root / release.CHANGELOG).write_text("stale", encoding="utf-8")
        (self.root / release.BUNDLED).write_text("{}", encoding="utf-8")
        with redirect_stdout(io.StringIO()):
            self.assertEqual(release.command_sync(self.root), 0)
        code, output = self.check()
        self.assertEqual(code, 0, output)

    def test_sync_refuses_to_run_on_an_invalid_source(self):
        data = copy.deepcopy(self.data())
        data["releases"][0]["title"] = ""
        self.write_source(data)
        with redirect_stdout(io.StringIO()):
            self.assertEqual(release.command_sync(self.root), 1)


PBXPROJ_TEMPLATE = """buildSettings = {{
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tMARKETING_VERSION = {version};
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.ainanban.AiNanBan;
\t\t\t}};
"""


class GitTagTests(unittest.TestCase):
    """`check --tags` against a throwaway git repository."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.git("init", "-q")

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *args: str) -> str:
        result = subprocess.run(
            ["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args],
            cwd=self.root, capture_output=True, text=True, check=True,
        )
        return result.stdout.strip()

    def commit_version(self, version: str) -> str:
        path = self.root / release.PBXPROJ
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(PBXPROJ_TEMPLATE.format(version=version), encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", f"version {version}")
        return self.git("rev-parse", "HEAD")

    def problems(self, releases: list[dict]) -> list[str]:
        return release.tag_problems({"releases": releases}, self.root)

    def released(self, version: str, **evidence) -> dict:
        return {"version": version, "status": "released", "evidence": evidence}

    def test_a_tag_on_the_commit_that_sets_the_version_passes(self):
        self.commit_version("1.0.0")
        self.git("tag", "-a", "v1.0.0", "-m", "1.0.0")
        self.assertEqual(self.problems([self.released("1.0.0", tag="v1.0.0")]), [])

    def test_a_tag_made_before_the_version_commit_is_reported(self):
        self.commit_version("1.0.0")
        self.git("tag", "-a", "v1.1.0", "-m", "too early")  # still on the 1.0.0 commit
        self.commit_version("1.1.0")
        found = self.problems([self.released("1.1.0", tag="v1.1.0")])
        self.assertEqual(len(found), 1)
        self.assertIn("create the tag only after the commit that sets the version", found[0])
        self.assertIn("1.0.0", found[0])

    def test_a_missing_tag_is_reported(self):
        self.commit_version("1.0.0")
        self.assertIn("does not exist", self.problems([self.released("1.0.0", tag="v1.0.0")])[0])

    def test_commit_evidence_must_also_carry_the_version(self):
        old = self.commit_version("1.0.0")
        self.commit_version("1.1.0")
        self.assertEqual(self.problems([self.released("1.0.0", commit=old)]), [])
        self.assertIn("whose Xcode version is ['1.0.0'], not 1.1.0", self.problems([self.released("1.1.0", commit=old)])[0])

    def test_an_unknown_commit_is_reported(self):
        self.commit_version("1.0.0")
        self.assertIn("does not exist", self.problems([self.released("1.0.0", commit="0" * 40)])[0])

    def test_an_unreleased_entry_whose_tag_already_exists_is_reported(self):
        self.commit_version("1.0.0")
        self.git("tag", "-a", "v1.0.0", "-m", "x")
        found = self.problems([{"version": "1.0.0", "status": "unreleased"}])
        self.assertIn("exists but the entry is unreleased", found[0])

    def test_an_unreleased_entry_folded_into_another_is_not_expected_to_have_a_tag(self):
        self.commit_version("1.0.0")
        self.assertEqual(self.problems([{"version": "0.9.0", "status": "unreleased", "includedIn": "1.0.0"}]), [])


if __name__ == "__main__":
    unittest.main()
