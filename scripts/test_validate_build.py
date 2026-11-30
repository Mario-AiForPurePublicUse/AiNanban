"""Tests for scripts/validate_build.py, using small synthetic app bundles.

Run from the repository root:  python3 -m unittest discover -s scripts -v
"""

from __future__ import annotations

import json
import plistlib
import tempfile
import unittest
from pathlib import Path

import validate_build as vb


def make_app(root: Path, *, platform: str, code: bytes, version="9.9.9", build="9", history_version="9.9.9", history_build=9,
             metallib: int | None = 2_000_000, drop_keys: tuple[str, ...] = (), debug_dylib: bool = False) -> Path:
    app = root / "AiNanBan.app"
    app.mkdir()
    info = {"CFBundleSupportedPlatforms": [platform], "CFBundleShortVersionString": version, "CFBundleVersion": build}
    info.update({key: "text" for key in vb.REQUIRED_USAGE_KEYS if key not in drop_keys})
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    if debug_dylib:
        (app / "AiNanBan").write_bytes(b"launcher only")
        (app / "AiNanBan.debug.dylib").write_bytes(code)
    else:
        (app / "AiNanBan").write_bytes(code)
    (app / "ReleaseHistory.json").write_text(json.dumps({"schema": 1, "releases": [{"version": history_version, "build": history_build}]}))
    if metallib is not None:
        bundle = app / "mlx-swift_Cmlx.bundle"
        bundle.mkdir()
        (bundle / "default.metallib").write_bytes(b"\0" * metallib)
    return app


MLX = b" MLXInferenceEngine LLMModelFactory MLXLMCommon "
DEMO = b" " + vb.DEMO_MARKER + b" " + vb.DEMO_LABEL + b" "


class ValidateBuildTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def problems(self, **kwargs) -> list[str]:
        return vb.validate(make_app(Path(tempfile.mkdtemp(dir=self.root)), **kwargs))

    def assertProblem(self, found: list[str], fragment: str):
        self.assertTrue(any(fragment in p for p in found), f"expected a problem containing {fragment!r}, got {found}")

    # MARK: Valid builds

    def test_a_correct_device_build_passes(self):
        self.assertEqual(self.problems(platform="iPhoneOS", code=MLX), [])

    def test_a_correct_simulator_build_passes(self):
        self.assertEqual(self.problems(platform="iPhoneSimulator", code=MLX + DEMO, metallib=None), [])

    def test_code_in_a_debug_dylib_is_inspected(self):
        self.assertEqual(self.problems(platform="iPhoneOS", code=MLX, debug_dylib=True), [])
        self.assertProblem(self.problems(platform="iPhoneOS", code=b"nothing", debug_dylib=True), "not linked")

    # MARK: Device builds

    def test_a_device_build_must_not_contain_the_demonstration_engine(self):
        self.assertProblem(self.problems(platform="iPhoneOS", code=MLX + DEMO), "demonstration engine")
        self.assertProblem(self.problems(platform="iPhoneOS", code=MLX + vb.DEMO_LABEL), "demonstration engine")

    def test_a_device_build_must_link_the_real_engine(self):
        for missing in (b"MLXInferenceEngine", b"LLMModelFactory", b"MLXLMCommon"):
            with self.subTest(missing=missing):
                code = MLX.replace(missing, b"")
                self.assertProblem(self.problems(platform="iPhoneOS", code=code), missing.decode())

    def test_a_device_build_must_bundle_the_shaders(self):
        self.assertProblem(self.problems(platform="iPhoneOS", code=MLX, metallib=None), "default.metallib")

    def test_a_tiny_shader_library_is_not_accepted(self):
        self.assertProblem(self.problems(platform="iPhoneOS", code=MLX, metallib=100), "suspiciously small")

    # MARK: Simulator builds

    def test_a_simulator_build_needs_the_demonstration_engine(self):
        self.assertProblem(self.problems(platform="iPhoneSimulator", code=MLX, metallib=None), "no demonstration engine")

    # MARK: The scratch stub behind the reported error

    def test_the_scratch_stub_is_rejected_on_every_platform(self):
        stub = b"MLX is not linked in this scratch build"
        self.assertProblem(self.problems(platform="iPhoneSimulator", code=DEMO + stub, metallib=None), "scratch-harness stub")
        self.assertProblem(self.problems(platform="iPhoneOS", code=MLX + stub), "scratch-harness stub")

    # MARK: Versions and usage descriptions

    def test_the_plist_version_must_equal_the_bundled_history(self):
        self.assertProblem(self.problems(platform="iPhoneOS", code=MLX, history_version="9.9.8"), "bundled release history")
        self.assertProblem(self.problems(platform="iPhoneOS", code=MLX, history_build=8), "bundled release history")

    def test_the_plist_version_must_equal_the_release_source(self):
        app = make_app(Path(tempfile.mkdtemp(dir=self.root)), platform="iPhoneOS", code=MLX)
        repo = self.root / "repo"
        (repo / "release").mkdir(parents=True)
        (repo / "release" / "releases.json").write_text(json.dumps({"releases": [{"version": "1.0.0", "build": 1}]}))
        self.assertProblem(vb.validate(app, repo), "release/releases.json")

    def test_every_required_usage_description_must_be_present(self):
        for key in vb.REQUIRED_USAGE_KEYS:
            with self.subTest(key=key):
                self.assertProblem(self.problems(platform="iPhoneOS", code=MLX, drop_keys=(key,)), key)

    def test_an_ambiguous_platform_is_refused(self):
        app = make_app(Path(tempfile.mkdtemp(dir=self.root)), platform="iPhoneOS", code=MLX)
        info = plistlib.loads((app / "Info.plist").read_bytes())
        info["CFBundleSupportedPlatforms"] = ["iPhoneOS", "iPhoneSimulator"]
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        self.assertProblem(vb.validate(app), "cannot tell the platform")


if __name__ == "__main__":
    unittest.main()
