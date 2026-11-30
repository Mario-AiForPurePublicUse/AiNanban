#!/usr/bin/env python3
"""Release management for AiNanBan.

`release/releases.json` is the only hand-edited release record. This script validates it and
generates or verifies everything that must agree with it:

  - AiNanBan/Resources/ReleaseHistory.json  the customer-facing history bundled in the app
  - CHANGELOG.md                            the project changelog (adds the engineering notes)
  - AiNanBan.xcodeproj                      marketing version and build number of the app target
  - README.md                               the version badge and the pre-release sentence

Commands (standard library only, Python 3.9+):

  release.py check [--tags]   verify the source and that every derived file agrees; exit 1 if not
  release.py sync             normalise the source and rewrite every derived file
  release.py release VERSION  mark the newest entry released (date, git tag name) and sync
  release.py new VERSION      add an empty entry for the next version; `check` fails until it has notes

Typical flow: edit release/releases.json, run `sync`, run `check`, commit, tag.
"""

from __future__ import annotations

import argparse
import shlex
import datetime
import json
import re
import subprocess
import sys
from pathlib import Path

SOURCE = "release/releases.json"
BUNDLED = "AiNanBan/Resources/ReleaseHistory.json"
CHANGELOG = "CHANGELOG.md"
PBXPROJ = "AiNanBan.xcodeproj/project.pbxproj"
README = "README.md"
CALL_SPEC = "telephony/spec/call-state-machine.json"
OPENAPI = "docs/api/openapi.json"

APP_BUNDLE_ID = "PRODUCT_BUNDLE_IDENTIFIER = com.ainanban.AiNanBan;"

# Display name of each change category, in the order the app and the changelog show them.
CATEGORIES = [
    ("features", "New Features"),
    ("improvements", "Improvements"),
    ("fixes", "Bug Fixes"),
    ("security", "Security Updates"),
    ("compatibility", "Compatibility Changes"),
    ("limitations", "Known Limitations"),
]
CHANGE_KEYS = [key for key, _ in CATEGORIES if key != "limitations"]

RELEASE_KEYS = {"version", "build", "status", "date", "evidence", "includedIn", "title", "summary", "engineering"} | {
    key for key, _ in CATEGORIES
}
COMPATIBILITY_KEYS = {"minimumIOS", "telephonySpec", "apiContract"}

# Release text is customer-facing and ships inside the app, so it must not carry internal detail.
FORBIDDEN_IN_CUSTOMER_TEXT = [
    (r"\.(swift|json|py|plist|pbxproj|xcodeproj|md|xcassets)\b", "a file name"),
    (r"/Users/|/private/|~/|Application Support", "a file path"),
    (r"`", "code formatting"),
    (r"https?://", "a web address"),
    (r"\b[0-9a-fA-F]{32,}\b", "a long hexadecimal string (key or hash)"),
    (r"\b(TODO|FIXME|XXX|lorem)\b", "placeholder text"),
]

SEMVER = re.compile(r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$")


def semver(version: str) -> tuple[int, int, int]:
    match = SEMVER.match(version)
    if not match:
        raise ValueError(f"'{version}' is not MAJOR.MINOR.PATCH")
    return tuple(int(part) for part in match.groups())  # type: ignore[return-value]


# MARK: - Source

def load(root: Path) -> dict:
    return json.loads((root / SOURCE).read_text(encoding="utf-8"))


def canonical(data: dict) -> str:
    return json.dumps(data, indent=2, ensure_ascii=False) + "\n"


def customer_texts(release: dict):
    yield "title", release.get("title", "")
    yield "summary", release.get("summary", "")
    for key, _ in CATEGORIES:
        for index, text in enumerate(release.get(key, [])):
            yield f"{key}[{index}]", text


def validate(data: dict, root: Path) -> list[str]:
    """Problems found in the release source itself and in what it declares about other files."""
    problems: list[str] = []
    if data.get("schema") != 1:
        problems.append("schema must be 1")
    releases = data.get("releases")
    if not isinstance(releases, list) or not releases:
        return problems + ["releases must be a non-empty list"]

    seen: set[str] = set()
    for release in releases:
        version = release.get("version", "?")
        where = f"release {version}"
        unknown = set(release) - RELEASE_KEYS
        if unknown:
            problems.append(f"{where}: unknown keys {sorted(unknown)}")
        try:
            semver(version)
        except ValueError as error:
            problems.append(f"{where}: {error}")
            continue
        if version in seen:
            problems.append(f"{where}: listed twice")
        seen.add(version)
        if not isinstance(release.get("build"), int) or release["build"] < 1:
            problems.append(f"{where}: build must be a positive integer")
        status = release.get("status")
        if status not in ("released", "unreleased"):
            problems.append(f"{where}: status must be 'released' or 'unreleased'")
        if status == "released":
            date = release.get("date")
            try:
                datetime.date.fromisoformat(date or "")
            except ValueError:
                problems.append(f"{where}: a released version needs a date as YYYY-MM-DD")
            evidence = release.get("evidence") or {}
            if not (evidence.get("tag") or evidence.get("commit")):
                problems.append(f"{where}: a released version needs evidence (a git tag or commit)")
            if release.get("includedIn"):
                problems.append(f"{where}: a released version cannot be 'includedIn' another")
        if status == "unreleased" and (release.get("date") or release.get("evidence")):
            problems.append(f"{where}: an unreleased version must not have a date or evidence")
        for field in ("title", "summary"):
            if not str(release.get(field, "")).strip():
                problems.append(f"{where}: missing {field}")
        if not any(release.get(key) for key in CHANGE_KEYS):
            problems.append(f"{where}: missing release notes (no features, improvements, fixes, security or compatibility entries)")
        for key, _ in CATEGORIES:
            value = release.get(key)
            if value is not None and (not isinstance(value, list) or not all(isinstance(t, str) and t.strip() for t in value)):
                problems.append(f"{where}: {key} must be a list of non-empty strings")
        for field, text in customer_texts(release):
            if not isinstance(text, str):
                continue
            for pattern, description in FORBIDDEN_IN_CUSTOMER_TEXT:
                if re.search(pattern, text):
                    problems.append(f"{where}: {field} contains {description}; release text is customer-facing and ships in the app")

    versions = [r.get("version") for r in releases]
    try:
        ordered = [semver(v) for v in versions]
    except ValueError:
        ordered = []
    if ordered:
        for newer, older, newer_r, older_r in zip(ordered, ordered[1:], releases, releases[1:]):
            if newer <= older:
                problems.append(f"versions must be strictly descending: {newer_r['version']} is listed above {older_r['version']}")
            if isinstance(newer_r.get("build"), int) and isinstance(older_r.get("build"), int) and newer_r["build"] <= older_r["build"]:
                problems.append(f"build numbers must increase with the version: {newer_r['version']} has build {newer_r['build']}, {older_r['version']} has {older_r['build']}")
        released_dates = [r["date"] for r in releases if r.get("status") == "released" and r.get("date")]
        if released_dates != sorted(released_dates, reverse=True):
            problems.append("release dates must not increase going down the list")
        # An unreleased version below a released one was skipped unless a later version includes it.
        first_released = next((i for i, r in enumerate(releases) if r.get("status") == "released"), None)
        if first_released is not None:
            for r in releases[first_released + 1:]:
                if r.get("status") == "unreleased" and not r.get("includedIn"):
                    problems.append(f"release {r['version']}: unreleased but older than a released version; mark it includedIn the version that shipped it")
        for r in releases:
            target = r.get("includedIn")
            if target:
                if target not in seen:
                    problems.append(f"release {r['version']}: includedIn names {target}, which is not listed")
                elif semver(target) <= semver(r["version"]):
                    problems.append(f"release {r['version']}: includedIn must name a later version")

    problems += validate_compatibility(data.get("compatibility", {}), root)
    return problems


def validate_compatibility(compat: dict, root: Path) -> list[str]:
    problems: list[str] = []
    unknown = set(compat) - COMPATIBILITY_KEYS
    if unknown:
        problems.append(f"compatibility: unknown keys {sorted(unknown)}")
    pbxproj = root / PBXPROJ
    if pbxproj.exists() and "minimumIOS" in compat:
        targets = set(re.findall(r"IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);", pbxproj.read_text(encoding="utf-8")))
        if targets != {compat["minimumIOS"]}:
            problems.append(f"compatibility.minimumIOS is {compat['minimumIOS']} but the Xcode project targets {sorted(targets)}")
    if "telephonySpec" in compat:
        spec = root / CALL_SPEC
        if not spec.exists():
            problems.append(f"compatibility.telephonySpec names a spec but {CALL_SPEC} does not exist")
        else:
            actual = json.loads(spec.read_text(encoding="utf-8")).get("specVersion")
            if actual != compat["telephonySpec"]:
                problems.append(f"compatibility.telephonySpec is {compat['telephonySpec']} but {CALL_SPEC} is {actual}")
    if "apiContract" in compat:
        contract = root / OPENAPI
        if not contract.exists():
            problems.append(f"compatibility.apiContract names a contract but {OPENAPI} does not exist")
        else:
            actual = json.loads(contract.read_text(encoding="utf-8")).get("info", {}).get("version")
            if actual != compat["apiContract"]:
                problems.append(f"compatibility.apiContract is {compat['apiContract']} but {OPENAPI} info.version is {actual}")
    return problems


# MARK: - Derived files

def render_bundled(data: dict) -> str:
    """The customer-facing history: no engineering notes, no evidence, only categories with entries."""
    releases = []
    for release in data["releases"]:
        item: dict = {"version": release["version"], "build": release["build"], "released": release["status"] == "released"}
        if release.get("date"):
            item["date"] = release["date"]
        if release.get("includedIn"):
            item["includedIn"] = release["includedIn"]
        item["title"] = release["title"]
        item["summary"] = release["summary"]
        for key, _ in CATEGORIES:
            if release.get(key):
                item[key] = list(release[key])
        releases.append(item)
    return json.dumps({"schema": 1, "releases": releases}, indent=2, ensure_ascii=False) + "\n"


CHANGELOG_HEADER = """# Changelog

All notable changes to AiNanBan, newest first. Versions follow [semantic versioning](https://semver.org): while the major version is 0, a minor bump adds or changes features (and may change behaviour, which is listed under Compatibility Changes) and a patch bump fixes defects. Every version has a build number that only ever increases.

This file is generated from `release/releases.json` by `scripts/release.py`. Edit that file, run `python3 scripts/release.py sync`, and see [docs/release-management.md](docs/release-management.md). A version is "unreleased" until its git tag exists; the same text is bundled in the app under Settings → About AiNanBan.

## Compatibility

| | Version |
| --- | --- |
| Minimum iOS | {minimumIOS} |
| Telephone call state machine specification | {telephonySpec} |
| Backend API contract | {apiContract} |
"""


def render_changelog(data: dict) -> str:
    compat = data.get("compatibility", {})
    header = CHANGELOG_HEADER.format(
        minimumIOS=compat.get("minimumIOS", "?"),
        telephonySpec=compat.get("telephonySpec", "?"),
        apiContract=compat.get("apiContract", "?"),
    )
    parts = [header]
    for release in data["releases"]:
        if release["status"] == "released":
            when = release["date"]
        elif release.get("includedIn"):
            when = f"not released on its own; included in {release['includedIn']}"
        else:
            when = "unreleased"
        lines = [f"## {release['version']} (build {release['build']}), {when}", "", f"**{release['title']}.** {release['summary']}", ""]
        for key, label in CATEGORIES:
            if release.get(key):
                lines += [f"### {label}", ""] + [f"- {text}" for text in release[key]] + [""]
        if release.get("engineering"):
            lines += ["### Engineering notes", ""] + [f"- {text}" for text in release["engineering"]] + [""]
        parts.append("\n".join(lines))
    return "\n".join(parts).rstrip("\n") + "\n"


def app_target_blocks(pbxproj: str):
    """Yield the buildSettings blocks that belong to the app target (not the test target)."""
    for match in re.finditer(r"buildSettings = \{\n(.*?)\n\t\t\t\};", pbxproj, re.S):
        if APP_BUNDLE_ID in match.group(1):
            yield match


def read_pbxproj_versions(pbxproj: str) -> list[tuple[str | None, str | None]]:
    found = []
    for block in app_target_blocks(pbxproj):
        version = re.search(r"MARKETING_VERSION = ([^;]+);", block.group(1))
        build = re.search(r"CURRENT_PROJECT_VERSION = ([^;]+);", block.group(1))
        found.append((version.group(1) if version else None, build.group(1) if build else None))
    return found


def sync_pbxproj(pbxproj: str, version: str, build: int) -> str:
    def rewrite(match: re.Match) -> str:
        body = match.group(0)
        if APP_BUNDLE_ID not in body:
            return body
        body = re.sub(r"MARKETING_VERSION = [^;]+;", f"MARKETING_VERSION = {version};", body)
        return re.sub(r"CURRENT_PROJECT_VERSION = [^;]+;", f"CURRENT_PROJECT_VERSION = {build};", body)

    return re.sub(r"buildSettings = \{\n(.*?)\n\t\t\t\};", rewrite, pbxproj, flags=re.S)


# (prefix)(version)(suffix) around each place the README states the version.
README_PATTERNS = [
    (re.compile(r"(badge/version-)([0-9]+\.[0-9]+\.[0-9]+)(-informational)"), "version badge"),
    (re.compile(r"(\*\*pre-release \()([0-9]+\.[0-9]+\.[0-9]+)(\)\*\*)"), "pre-release sentence"),
]


def sync_readme(readme: str, version: str) -> str:
    for pattern, _ in README_PATTERNS:
        readme = pattern.sub(lambda m: f"{m.group(1)}{version}{m.group(3)}", readme)
    return readme


def current(data: dict) -> dict:
    return data["releases"][0]


def drift(data: dict, root: Path) -> list[str]:
    """Where a derived file disagrees with the source."""
    problems: list[str] = []
    top = current(data)
    if (root / SOURCE).read_text(encoding="utf-8") != canonical(data):
        problems.append(f"{SOURCE} is not in canonical format; run `scripts/release.py sync`")
    expected = {BUNDLED: render_bundled(data), CHANGELOG: render_changelog(data)}
    for path, text in expected.items():
        file = root / path
        if not file.exists():
            problems.append(f"{path} is missing; run `scripts/release.py sync`")
        elif file.read_text(encoding="utf-8") != text:
            problems.append(f"{path} does not match {SOURCE}; run `scripts/release.py sync`")

    pbxproj = root / PBXPROJ
    if not pbxproj.exists():
        problems.append(f"{PBXPROJ} is missing")
    else:
        versions = read_pbxproj_versions(pbxproj.read_text(encoding="utf-8"))
        if not versions:
            problems.append(f"{PBXPROJ}: no app target build settings found")
        for version, build in versions:
            if version != top["version"] or build != str(top["build"]):
                problems.append(f"{PBXPROJ}: app target is {version} (build {build}) but {SOURCE} says {top['version']} (build {top['build']})")

    readme = root / README
    if readme.exists():
        text = readme.read_text(encoding="utf-8")
        for pattern, name in README_PATTERNS:
            shown = [m.group(2) for m in pattern.finditer(text)]
            if not shown:
                problems.append(f"{README}: {name} not found")
            elif any(version != top["version"] for version in shown):
                problems.append(f"{README}: {name} shows {shown[0]} but the current version is {top['version']}")
    return problems


def tag_problems(data: dict, root: Path) -> list[str]:
    """Compare released entries with git. Only meaningful in a clone that has the tags."""
    problems: list[str] = []

    def git_ok(*args: str) -> bool:
        return subprocess.run(["git", *args], cwd=root, capture_output=True).returncode == 0

    def xcode_versions_at(commit_ref: str) -> set[str] | None:
        shown = subprocess.run(["git", "show", f"{commit_ref}:{PBXPROJ}"], cwd=root, capture_output=True, text=True)
        if shown.returncode != 0:
            return None
        return {version for version, _ in read_pbxproj_versions(shown.stdout) if version}

    def must_match_version(what: str, commit_ref: str, version: str) -> None:
        # A tag made before the commit that sets the version points at the previous release's code.
        found = xcode_versions_at(commit_ref)
        if found is None:
            problems.append(f"release {version}: cannot read the Xcode project at {what}")
        elif found != {version}:
            problems.append(f"release {version}: {what} points at a commit whose Xcode version is {sorted(found) or 'unknown'}, not {version}; create the tag only after the commit that sets the version")

    for release in data["releases"]:
        version = release["version"]
        if release["status"] == "released":
            evidence = release.get("evidence", {})
            if evidence.get("tag"):
                ref = f"refs/tags/{evidence['tag']}^{{commit}}"
                if not git_ok("rev-parse", "-q", "--verify", ref):
                    problems.append(f"release {version}: git tag {evidence['tag']} does not exist")
                else:
                    must_match_version(f"tag {evidence['tag']}", ref, version)
            if evidence.get("commit"):
                if not git_ok("cat-file", "-e", f"{evidence['commit']}^{{commit}}"):
                    problems.append(f"release {version}: commit {evidence['commit']} does not exist")
                else:
                    must_match_version(f"commit {evidence['commit']}", evidence["commit"], version)
        elif not release.get("includedIn") and git_ok("rev-parse", "-q", "--verify", f"refs/tags/v{version}^{{commit}}"):
            problems.append(f"release {version}: tag v{version} exists but the entry is unreleased; run `scripts/release.py release {version}`")
    return problems


# MARK: - Commands

def write_derived(data: dict, root: Path) -> list[str]:
    changed = []

    def write(path: str, text: str) -> None:
        file = root / path
        if not file.exists() or file.read_text(encoding="utf-8") != text:
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(text, encoding="utf-8")
            changed.append(path)

    top = current(data)
    write(SOURCE, canonical(data))
    write(BUNDLED, render_bundled(data))
    write(CHANGELOG, render_changelog(data))
    pbxproj = root / PBXPROJ
    if pbxproj.exists():
        write(PBXPROJ, sync_pbxproj(pbxproj.read_text(encoding="utf-8"), top["version"], top["build"]))
    readme = root / README
    if readme.exists():
        write(README, sync_readme(readme.read_text(encoding="utf-8"), top["version"]))
    return changed


def command_check(root: Path, tags: bool) -> int:
    data = load(root)
    problems = validate(data, root)
    if not problems:
        problems += drift(data, root)
    if tags:
        problems += tag_problems(data, root)
    if problems:
        print("Release check failed:")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    top = current(data)
    print(f"Release check passed: {top['version']} (build {top['build']}), {len(data['releases'])} releases, every derived file matches {SOURCE}.")
    return 0


def command_sync(root: Path) -> int:
    data = load(root)
    problems = validate(data, root)
    if problems:
        print("Cannot sync, the release source is invalid:")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    changed = write_derived(data, root)
    print("Updated: " + ", ".join(changed) if changed else "Everything already matches.")
    return 0


def command_release(root: Path, version: str, date: str | None) -> int:
    data = load(root)
    top = current(data)
    if top["version"] != version:
        print(f"Only the newest entry can be released; the newest is {top['version']}.")
        return 1
    if top["status"] == "released":
        print(f"{version} is already released.")
        return 1
    top["status"] = "released"
    top["date"] = date or datetime.date.today().isoformat()
    top["evidence"] = {"tag": f"v{version}"}
    problems = validate(data, root)
    if problems:
        print("Cannot release:")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print("Updated: " + ", ".join(write_derived(data, root)))
    print(f"Marked {version} released on {top['date']}. Commit, then create the tag v{version}.")
    return 0


def handover_command(
    root: Path, *, remote: str = "origin", branch: str = "main", name: str | None = None, email: str | None = None,
    coauthors: list[str] = (), preflight: str = "python3 scripts/check_repo.py",
) -> str:
    """The one shell command that commits, tags and pushes the newest release.

    Every step is joined with `&&`, so the first failure (a failing check, a commit blocked by the
    hook, a tag that already exists, a tag on the wrong commit) stops everything after it: nothing is
    tagged unless the commit succeeded, and nothing is pushed unless the tag is on the commit that
    sets the version. Raises ValueError, saying why, if the newest entry is not ready to ship.
    """
    data = load(root)
    problems = validate(data, root)
    if not problems:
        problems += drift(data, root)
    if problems:
        raise ValueError("the release data is invalid: " + "; ".join(problems))
    top = current(data)
    version = top["version"]
    if top["status"] != "released":
        raise ValueError(f"{version} is not marked released; run `scripts/release.py release {version}` first")
    if top.get("evidence", {}).get("tag") != f"v{version}":
        raise ValueError(f"{version} names no tag as evidence (expected v{version})")
    subject = f"AiNanBan {version}: {top['title']}"
    steps = [preflight]
    if name:
        steps.append(f"git config user.name {shlex.quote(name)}")
    if email:
        steps.append(f"git config user.email {shlex.quote(email)}")
    message = ["git commit", "-m", shlex.quote(subject), "-m", shlex.quote(top["summary"])]
    for coauthor in coauthors:
        message += ["-m", shlex.quote(f"Co-Authored-By: {coauthor}")]
    steps += [
        "git add -A",
        " ".join(message),
        f"git tag -a v{version} -m {shlex.quote(f'AiNanBan {version}')}",
        "python3 scripts/release.py check --tags",
        f"git push {shlex.quote(remote)} {shlex.quote(branch)} v{version}",
    ]
    return " && ".join(steps)


def command_commands(root: Path, args: argparse.Namespace) -> int:
    try:
        print(handover_command(root, remote=args.remote, branch=args.branch, name=args.name, email=args.email, coauthors=args.coauthor, preflight=args.preflight))
    except ValueError as error:
        print(f"Cannot print the commands: {error}")
        return 1
    return 0


def command_new(root: Path, version: str) -> int:
    data = load(root)
    top = current(data)
    try:
        if semver(version) <= semver(top["version"]):
            print(f"{version} must be higher than {top['version']}.")
            return 1
    except ValueError as error:
        print(error)
        return 1
    data["releases"].insert(0, {"version": version, "build": top["build"] + 1, "status": "unreleased", "title": "", "summary": ""})
    (root / SOURCE).write_text(canonical(data), encoding="utf-8")
    print(f"Added {version} (build {top['build'] + 1}) to {SOURCE}. Write its notes, then run `scripts/release.py sync`.")
    return 0


def main(argv: list[str] | None = None, root: Path | None = None) -> int:
    root = root or Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    check = sub.add_parser("check", help="verify the source and every derived file")
    check.add_argument("--tags", action="store_true", help="also compare released entries with git tags and commits")
    sub.add_parser("sync", help="normalise the source and rewrite every derived file")
    release = sub.add_parser("release", help="mark the newest entry released")
    release.add_argument("version")
    release.add_argument("--date", help="YYYY-MM-DD, default today")
    new = sub.add_parser("new", help="add an entry for the next version")
    new.add_argument("version")
    commands = sub.add_parser("commands", help="print the single command that commits, tags and pushes the newest released entry")
    commands.add_argument("--remote", default="origin")
    commands.add_argument("--branch", default="main")
    commands.add_argument("--name", help="git user.name to set for the commit")
    commands.add_argument("--email", help="git user.email to set for the commit")
    commands.add_argument("--coauthor", action="append", default=[], help="a Co-Authored-By trailer value, e.g. 'Name <address>'; repeatable")
    commands.add_argument("--preflight", default="python3 scripts/check_repo.py", help="the command that must succeed before anything is committed")
    args = parser.parse_args(argv)
    if args.command == "check":
        return command_check(root, args.tags)
    if args.command == "sync":
        return command_sync(root)
    if args.command == "release":
        return command_release(root, args.version, args.date)
    if args.command == "commands":
        return command_commands(root, args)
    return command_new(root, args.version)


if __name__ == "__main__":
    sys.exit(main())
