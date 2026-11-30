"""Tests for scripts/check_repo.py: the documentation link check and the secret scan.

Secret-looking values are assembled from pieces so that this file does not itself look like a leak.
"""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

import check_repo


def tree(files: dict[str, str]) -> tempfile.TemporaryDirectory:
    directory = tempfile.TemporaryDirectory()
    for name, content in files.items():
        path = Path(directory.name) / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
    return directory


class LinkCheckTests(unittest.TestCase):
    def check(self, files: dict[str, str]) -> list[str]:
        with tree({"README.md": "# Project\n", **files}) as directory:
            return check_repo.check_links(Path(directory))

    def test_working_links_and_anchors_pass(self):
        self.assertEqual(self.check({"docs/a.md": "# Title\n## A Second Heading\n", "README.md": "[a](docs/a.md) [b](docs/a.md#a-second-heading) [c](#project)\n# Project\n"}), [])

    def test_a_missing_file_is_reported(self):
        problems = self.check({"README.md": "# P\n[gone](docs/missing.md)\n"})
        self.assertEqual(len(problems), 1)
        self.assertIn("docs/missing.md", problems[0])

    def test_a_missing_heading_is_reported(self):
        problems = self.check({"docs/a.md": "# Title\n", "README.md": "# P\n[x](docs/a.md#nope)\n"})
        self.assertEqual(len(problems), 1)
        self.assertIn("#nope", problems[0])

    def test_anchors_follow_the_usual_rules_for_punctuation_backticks_and_repeats(self):
        doc = "# What's `new`?\n## Same\n## Same\n"
        self.assertEqual(self.check({"docs/a.md": doc, "README.md": "# P\n[a](docs/a.md#whats-new) [b](docs/a.md#same) [c](docs/a.md#same-1)\n"}), [])

    def test_links_inside_code_fences_and_external_links_are_not_checked(self):
        readme = "# P\n```\n[x](nowhere.md)\n```\n[web](https://example.com/x) [mail](mailto:a@b.c)\n"
        self.assertEqual(self.check({"README.md": readme}), [])

    def test_headings_inside_code_fences_are_not_anchors(self):
        problems = self.check({"docs/a.md": "```\n# not a heading\n```\n", "README.md": "# P\n[x](docs/a.md#not-a-heading)\n"})
        self.assertEqual(len(problems), 1)

    def test_the_repository_itself_has_no_broken_links(self):
        self.assertEqual(check_repo.check_links(), [])


class SecretScanTests(unittest.TestCase):
    def scan(self, files: dict[str, str]) -> list[str]:
        with tree(files) as directory:
            return check_repo.scan_secrets(Path(directory))

    def test_ordinary_text_and_code_are_clean(self):
        self.assertEqual(self.scan({"a.py": "token = compute(url)\npassword = ask_the_user()\n", "b.md": "Set the token in the secret manager.\n"}), [])

    def test_each_kind_of_credential_is_found(self):
        samples = {
            "a private key": "-----BEGIN " + "RSA PRIVATE KEY-----",
            "an AWS access key": "AK" + "IA" + "ABCDEFGHIJKLMNOP",
            "a Twilio account or API key identifier": "A" + "C" + "0123456789abcdef0123456789abcdef",
            "a GitHub token": "gh" + "p_" + "a" * 36,
            "a Hugging Face token": "hf" + "_" + "b" * 34,
            "an API key (sk-…)": "sk" + "-" + "c" * 30,
            "a signed token (JWT)": "ey" + "J" + "a" * 12 + ".ey" + "J" + "b" * 12 + "." + "c" * 12,
            "a bearer credential": "Authorization: Bearer " + "d" * 40,
            "a credential assigned to a name": 'api_key = "' + "e" * 24 + '"',
        }
        for kind, sample in samples.items():
            with self.subTest(kind):
                problems = self.scan({"leak.txt": f"line one\n{sample}\n"})
                self.assertEqual(len(problems), 1, problems)
                self.assertIn(kind, problems[0])
                self.assertIn("leak.txt:2", problems[0])

    def test_placeholders_and_made_up_test_values_are_not_leaks(self):
        text = 'auth_token = "REPLACE_ME_REPLACE_ME_REPLACE"\nsecret = "test-provider-auth-token-value"\napi_key = "example-api-key-for-the-docs"\n'
        self.assertEqual(self.scan({"config.txt": text}), [])

    def test_an_environment_file_is_never_acceptable_but_its_template_is(self):
        problems = self.scan({".env": "A=1\n", "telephony/.env.production": "B=2\n", "telephony/.env.example": "A=REPLACE_ME\n"})
        self.assertEqual(sorted(p.split(":")[0] for p in problems), [".env", "telephony/.env.production"])

    def test_the_allowance_file_silences_a_known_fixture_and_nothing_else(self):
        leak = "ey" + "J" + "a" * 12 + ".ey" + "J" + "b" * 12 + "." + "c" * 12
        problems = self.scan({"fixtures/token.txt": leak + "\n", "other.txt": leak + "\n", check_repo.ALLOW_FILE: "fixtures/token.txt  # a recorded example, not a credential\n"})
        self.assertEqual([p.split(":")[0] for p in problems], ["other.txt"])

    def test_binary_files_and_large_files_are_skipped(self):
        with tree({"image.png": "AK" + "IA" + "ABCDEFGHIJKLMNOP"}) as directory:
            self.assertEqual(check_repo.scan_secrets(Path(directory)), [])

    def test_the_repository_itself_has_no_exposed_secrets(self):
        self.assertEqual(check_repo.scan_secrets(), [])


if __name__ == "__main__":
    unittest.main()
