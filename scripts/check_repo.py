#!/usr/bin/env python3
"""Everything that must be true before a commit, in one command.

    python3 scripts/check_repo.py                    # release data, doc links, secrets, script tests, gateway tests
    python3 scripts/check_repo.py --tags             # also compare released versions with git tags
    python3 scripts/check_repo.py --swift "id=<simulator id>"   # also build and test the app (slow)

Each check reports on its own and the run fails if any of them does. The gateway's tests need its
virtual environment (`telephony/gateway/.venv`); if it is missing the run fails and says how to make
it, rather than quietly skipping tests that were meant to run.

The checks this file implements itself:

- **Documentation links.** Every relative Markdown link and `#heading` anchor in the README, the
  changelog and `docs/` resolves.
- **Secret exposure.** No tracked or not-yet-ignored file contains a private key, a provider or cloud
  token, a signed token, a bearer credential or a committed `.env` file. Placeholders and the made-up
  values the tests use are recognised; anything else needs a line in `scripts/secret-scan-allow.txt`
  that says why.

Build validation (that a build for a device contains no demonstration engine and the real inference
resources) is `scripts/validate_build.py`, run against a built app.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ALLOW_FILE = "scripts/secret-scan-allow.txt"
GATEWAY_PYTHON = Path("telephony/gateway/.venv/bin/python")


# MARK: Documentation links

def _slug(heading: str) -> str:
    heading = re.sub(r"`", "", heading.strip().lower())
    heading = re.sub(r"[^\w\s-]", "", heading)
    return re.sub(r"\s", "-", heading)


def _anchors(path: Path) -> set[str]:
    anchors: set[str] = set()
    seen: dict[str, int] = {}
    in_fence = False
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.lstrip().startswith("```"):
            in_fence = not in_fence
        match = None if in_fence else re.match(r"^#{1,6}\s+(.*)$", line)
        if match:
            slug = _slug(match.group(1))
            count = seen.get(slug, 0)
            seen[slug] = count + 1
            anchors.add(slug if count == 0 else f"{slug}-{count}")
    return anchors


def documentation_files(root: Path) -> list[Path]:
    files = [root / "README.md", root / "CHANGELOG.md", *sorted((root / "docs").rglob("*.md")), *sorted((root / "telephony").rglob("README.md"))]
    return [path for path in files if path.exists() and ".venv" not in path.parts]


def check_links(root: Path = ROOT) -> list[str]:
    root = root.resolve()
    problems: list[str] = []
    for file in documentation_files(root):
        text = re.sub(r"```.*?```", "", file.read_text(encoding="utf-8"), flags=re.S)
        for match in re.finditer(r"\[[^\]]*\]\(([^)\s]+)\)", text):
            target = match.group(1)
            if target.startswith(("http://", "https://", "mailto:")):
                continue
            path_part, _, fragment = target.partition("#")
            destination = file if path_part == "" else (file.parent / path_part).resolve()
            relative = file.relative_to(root)
            if not destination.exists():
                problems.append(f"{relative}: the link {target} points at a file that does not exist")
            elif fragment and destination.suffix == ".md" and fragment not in _anchors(destination):
                problems.append(f"{relative}: {destination.relative_to(root)} has no heading #{fragment}")
    return problems


# MARK: Secret exposure

SECRET_PATTERNS: dict[str, re.Pattern] = {
    "a private key": re.compile(r"-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY-----"),
    "an AWS access key": re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
    "a Twilio account or API key identifier": re.compile(r"\b(?:AC|SK)[0-9a-f]{32}\b"),
    "a GitHub token": re.compile(r"\bgh[pousr]_[A-Za-z0-9]{36,}\b"),
    "a Slack token": re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"),
    "a Hugging Face token": re.compile(r"\bhf_[A-Za-z0-9]{30,}\b"),
    "an API key (sk-…)": re.compile(r"\bsk-[A-Za-z0-9_-]{20,}\b"),
    "a signed token (JWT)": re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"),
    "a bearer credential": re.compile(r"\bBearer\s+[A-Za-z0-9._~+/=-]{30,}"),
    "a credential assigned to a name": re.compile(
        r"""(?ix)\b(?:api[_-]?key|secret|token|passw(?:or)?d|auth[_-]?token|private[_-]?key)\b["']?\s*[:=]\s*["']([A-Za-z0-9/+_=-]{20,})["']"""
    ),
}
#: Values that are obviously not real: placeholders, the repository's own examples, and made-up test data.
PLACEHOLDER_WORDS = ("replace_me", "replace-me", "example", "placeholder", "dummy", "fake", "test", "sample", "changeme", "xxxx", "your_", "your-", "<")
BINARY_SUFFIXES = {".png", ".jpg", ".jpeg", ".gif", ".pdf", ".ico", ".icns", ".car", ".zip", ".safetensors", ".json.gz", ".xcresult", ".pyc", ".sqlite3", ".mp3", ".wav", ".m4a", ".ttf", ".otf"}


def _tracked_and_new_files(root: Path) -> list[Path]:
    listing = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"], cwd=root, capture_output=True, check=False)
    if listing.returncode != 0:
        return [path for path in root.rglob("*") if path.is_file() and ".git" not in path.parts and ".venv" not in path.parts]
    names = [name for name in listing.stdout.decode("utf-8", errors="replace").split("\0") if name]
    return [root / name for name in names if (root / name).is_file()]


def _allowances(root: Path) -> list[str]:
    path = root / ALLOW_FILE
    if not path.exists():
        return []
    entries = []
    for line in path.read_text(encoding="utf-8").splitlines():
        entry = line.split("#", 1)[0].strip()
        if entry:
            entries.append(entry)
    return entries


def _looks_like_a_placeholder(value: str, line: str) -> bool:
    lowered = (value + " " + line).lower()
    return any(word in lowered for word in PLACEHOLDER_WORDS)


def scan_secrets(root: Path = ROOT) -> list[str]:
    allowed = _allowances(root)
    problems: list[str] = []
    for path in _tracked_and_new_files(root):
        relative = path.relative_to(root).as_posix()
        name = path.name
        if name.startswith(".env") and name != ".env.example" and not name.endswith(".example"):
            problems.append(f"{relative}: an environment file must never be committed (only .env.example is a template)")
            continue
        if path.suffix.lower() in BINARY_SUFFIXES or path.stat().st_size > 1_000_000 or any(entry in relative for entry in allowed):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for number, line in enumerate(text.splitlines(), 1):
            for kind, pattern in SECRET_PATTERNS.items():
                match = pattern.search(line)
                if match and not _looks_like_a_placeholder(match.group(1) if match.groups() else match.group(0), line):
                    problems.append(f"{relative}:{number}: looks like {kind}")
    return problems


# MARK: Orchestration

def _run(label: str, command: list[str], cwd: Path) -> bool:
    print(f"\n== {label}\n$ {' '.join(command)}", flush=True)
    return subprocess.run(command, cwd=cwd).returncode == 0


def main(argv: list[str] | None = None, root: Path = ROOT) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--tags", action="store_true", help="compare released versions with git tags and commits")
    parser.add_argument("--swift", metavar="DESTINATION", help="also run the app's tests on this xcodebuild destination, for example 'id=<simulator id>'")
    parser.add_argument("--skip-gateway-tests", action="store_true", help="do not run the telephone gateway's tests (they are reported as skipped, not as passed)")
    args = parser.parse_args(argv)

    failures: list[str] = []
    skipped: list[str] = []

    if not _run("Release data, versions and derived files", [sys.executable, "scripts/release.py", "check", *(["--tags"] if args.tags else [])], root):
        failures.append("release data")

    print("\n== Documentation links")
    problems = check_links(root)
    print("\n".join(f"  - {problem}" for problem in problems) if problems else f"  all links and anchors in {len(documentation_files(root))} files resolve")
    if problems:
        failures.append("documentation links")

    print("\n== Secret exposure")
    problems = scan_secrets(root)
    print("\n".join(f"  - {problem}" for problem in problems) if problems else "  nothing that looks like a credential")
    if problems:
        failures.append("secret exposure")

    if not _run("Script tests", [sys.executable, "-m", "unittest", "discover", "-s", "scripts", "-q"], root):
        failures.append("script tests")

    gateway_python = root / GATEWAY_PYTHON
    if args.skip_gateway_tests:
        skipped.append("telephone gateway tests (skipped on request)")
    elif not gateway_python.exists():
        print("\n== Telephone gateway tests\n  The gateway's environment does not exist, so its tests cannot run. Create it with:\n"
              "    python3 -m venv telephony/gateway/.venv && telephony/gateway/.venv/bin/pip install -r telephony/gateway/requirements.txt")
        failures.append("telephone gateway tests (environment missing)")
    elif not _run("Telephone gateway tests and API contract", [str(gateway_python), "-W", "ignore::DeprecationWarning", "-m", "unittest", "discover", "-s", "telephony/gateway", "-q"], root):
        failures.append("telephone gateway tests")

    if args.swift:
        if not _run("App build and tests", ["xcodebuild", "test", "-project", "AiNanBan.xcodeproj", "-scheme", "AiNanBan", "-destination", args.swift], root):
            failures.append("app tests")
    else:
        skipped.append("app tests (run with --swift <destination>)")

    print()
    for item in skipped:
        print(f"skipped: {item}")
    if failures:
        print("FAILED: " + "; ".join(failures))
        return 1
    print("All checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
