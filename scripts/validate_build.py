#!/usr/bin/env python3
"""Validates a built AiNanBan.app so a stub-only or simulator-only build cannot be distributed.

    python3 scripts/validate_build.py path/to/AiNanBan.app

The platform is read from the app's own Info.plist, so the same command checks either build:

  Device build (iphoneos)
    - the real MLX engine and the MLX packages are linked
    - the MLX shader library (default.metallib) is bundled
    - the demonstration engine is NOT present (it is compiled out of device builds)
  Simulator build (iphonesimulator)
    - the demonstration engine is present, because the simulator cannot run MLX
  Both
    - no scratch-harness stub engine (the phrase behind the 0.4.0 simulator error)
    - the version and build in Info.plist equal the bundled release history and release/releases.json
    - every usage description the app needs is present in Info.plist

Exit status 0 when the build is valid, 1 otherwise, with every problem listed.
"""

from __future__ import annotations

import json
import plistlib
import sys
from pathlib import Path

DEMO_MARKER = b"AINANBAN_DEMONSTRATION_ENGINE_V1"
DEMO_LABEL = b"Demonstration response (no language model is running)"
STUB_PHRASES = [b"not linked in this scratch build", b"SCRATCH STUB"]
MLX_REQUIRED = [b"MLXInferenceEngine", b"LLMModelFactory", b"MLXLMCommon"]
MIN_METALLIB_BYTES = 1_000_000

# Info.plist keys the app cannot work without. Added as the features that need them land.
REQUIRED_USAGE_KEYS = [
    "NSFaceIDUsageDescription",
    "NSContactsUsageDescription",
    "NSCalendarsFullAccessUsageDescription",
    "NSCalendarsWriteOnlyAccessUsageDescription",
    "NSRemindersFullAccessUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSSpeechRecognitionUsageDescription",
]


def code_files(app: Path) -> list[Path]:
    """The executable and the debug dylibs that hold the app's code in a Debug build."""
    found = [p for p in app.iterdir() if p.is_file() and (p.name == app.stem or p.suffix == ".dylib" and p.name.startswith(app.stem))]
    return found


def read_all(paths: list[Path]) -> bytes:
    return b"\n".join(p.read_bytes() for p in paths)


def validate(app: Path, repo_root: Path | None = None) -> list[str]:
    problems: list[str] = []
    info_path = app / "Info.plist"
    if not info_path.exists():
        return [f"{app.name} has no Info.plist; is this an app bundle?"]
    info = plistlib.loads(info_path.read_bytes())
    platforms = info.get("CFBundleSupportedPlatforms", [])
    is_simulator = "iPhoneSimulator" in platforms
    is_device = "iPhoneOS" in platforms
    if is_simulator == is_device:
        problems.append(f"cannot tell the platform from CFBundleSupportedPlatforms {platforms}")
        return problems

    code = code_files(app)
    if not code:
        return problems + [f"no executable found in {app.name}"]
    binary = read_all(code)

    # Never ship the scratch-harness stub, anywhere.
    for phrase in STUB_PHRASES:
        if phrase in binary:
            problems.append(f"contains the scratch-harness stub engine ({phrase.decode()}); this build was not made from the real project")

    if is_device:
        if DEMO_MARKER in binary or DEMO_LABEL in binary:
            problems.append("a device build contains the simulator demonstration engine; it must be compiled out of device builds")
        for symbol in MLX_REQUIRED:
            if symbol not in binary:
                problems.append(f"a device build is missing {symbol.decode()}: the real inference engine is not linked")
        metallibs = list(app.rglob("default.metallib"))
        if not metallibs:
            problems.append("a device build has no default.metallib: the MLX shaders are not bundled, so inference cannot run")
        elif max(p.stat().st_size for p in metallibs) < MIN_METALLIB_BYTES:
            problems.append("default.metallib is suspiciously small; the MLX shaders were not compiled")
    else:
        if DEMO_MARKER not in binary:
            problems.append("a simulator build has no demonstration engine, so the simulator has no engine to answer with")

    # Version and build must agree everywhere.
    version, build = info.get("CFBundleShortVersionString"), info.get("CFBundleVersion")
    history_path = next(app.rglob("ReleaseHistory.json"), None)
    if history_path is None:
        problems.append("ReleaseHistory.json is not bundled")
    else:
        top = json.loads(history_path.read_text(encoding="utf-8"))["releases"][0]
        if (top["version"], str(top["build"])) != (version, build):
            problems.append(f"Info.plist says {version} ({build}) but the bundled release history says {top['version']} ({top['build']})")
    if repo_root is not None:
        source = repo_root / "release" / "releases.json"
        if source.exists():
            top = json.loads(source.read_text(encoding="utf-8"))["releases"][0]
            if (top["version"], str(top["build"])) != (version, build):
                problems.append(f"Info.plist says {version} ({build}) but release/releases.json says {top['version']} ({top['build']}); rebuild after `release.py sync`")

    for key in REQUIRED_USAGE_KEYS:
        if not str(info.get(key, "")).strip():
            problems.append(f"Info.plist is missing {key}")
    return problems


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(__doc__)
        return 2
    app = Path(argv[1])
    root = Path(__file__).resolve().parent.parent
    problems = validate(app, root)
    if problems:
        print(f"Build validation failed for {app}:")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    info = plistlib.loads((app / "Info.plist").read_bytes())
    kind = "simulator" if "iPhoneSimulator" in info.get("CFBundleSupportedPlatforms", []) else "device"
    print(f"Build validation passed: {kind} build, {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}).")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
