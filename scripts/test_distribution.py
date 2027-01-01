"""Portable contract tests for the Apple silicon release boundary."""
import hashlib
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import inspect_distribution as distribution

ROOT = Path(__file__).resolve().parents[1]


class DistributionTests(unittest.TestCase):
    def setUp(self):
        self.info = plistlib.loads((ROOT / "apps/macos/Info.plist").read_bytes())

    def test_production_version_and_identity(self):
        self.assertEqual(distribution.name(self.info), "FuYao-0.7.0-6-macOS-arm64.dmg")
        for key, value in [
            ("CFBundleIdentifier", "app.fuyao.mac.dev"), ("CFBundleExecutable", "FuYaoLocal"),
            ("CFBundleVersion", "v6"), ("CFBundleVersion", "0"), ("CFBundleVersion", 6),
            ("CFBundleShortVersionString", "0.7"), ("CFBundleShortVersionString", "0.7.0/../../foo"),
            ("LSMinimumSystemVersion", "12.0"), ("CFBundlePackageType", "XPC!"),
        ]:
            with self.subTest(field=key, value=value), self.assertRaises(ValueError):
                distribution.name({**self.info, key: value})

    def test_image_build_cannot_run_on_linux(self):
        script = ROOT / "scripts/build_distribution.sh"
        subprocess.run(["zsh", "-n", script], check=True)
        if sys.platform != "darwin":
            result = subprocess.run([script], text=True, capture_output=True, check=False)
            self.assertEqual(result.returncode, 2)
            self.assertIn("arm64", result.stderr)

    def test_running_bundle_reports_the_exact_build_without_a_local_runner(self):
        revision = "abcd" * 10
        installed = {**self.info, "FuYaoGitRevision": revision}
        report = {"bundle": self.info["CFBundleIdentifier"], "version": self.info["CFBundleShortVersionString"],
                  "build": self.info["CFBundleVersion"], "revision": revision, "localRunner": False,
                  "metalLibrary": False, "microphone": False}
        distribution.check_launch(installed, report, revision)
        for key, value in [("bundle", "app.fuyao.mac.dev"), ("build", "1"), ("version", ""),
                           ("revision", "f" * 40), ("localRunner", True), ("metalLibrary", 0)]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                distribution.check_launch(installed, {**report, key: value}, revision)
        for expected in [revision[:7], "x" * 40, "f" * 40]:
            with self.subTest(expected=expected), self.assertRaises(ValueError):
                distribution.check_launch(installed, report, expected)
        with self.assertRaises(ValueError):
            distribution.check_launch(self.info, report, revision)
        with self.assertRaises(ValueError):
            distribution.check_launch(installed, {}, revision)

    def test_asset_names_and_bytes_are_required(self):
        digest = "a" * 64
        expected = "FuYao-0.7.0-6-macOS-arm64.dmg"
        self.assertEqual(distribution.check_manifest(f"{digest}  {expected}\n", self.info), digest)
        for invalid in [f"{digest}  ../{expected}\n", f"{digest}  old.dmg\n",
                        f"{digest}  {expected}\n{digest}  {expected}\n", "", "x" * 64 + "  " + expected]:
            with self.assertRaises(ValueError):
                distribution.check_manifest(invalid, self.info)

    def test_changed_bytes_missing_trailer_and_symlinks_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            name = distribution.name(self.info)
            path = directory / name
            data = b"test_fixture" + b"koly" + bytes(508)
            digest = hashlib.sha256(data).hexdigest()
            path.write_bytes(data)
            (directory / "SHA256SUMS").write_text(f"{digest}  {name}\n")
            self.assertEqual(distribution.inspect(directory, self.info), digest)
            for invalid in [bytes(len(data)), b"A" + data[1:]]:
                path.write_bytes(invalid)
                with self.assertRaises(ValueError):
                    distribution.inspect(directory, self.info)
            external = path.rename(directory / "other")
            external.write_bytes(data)
            path.symlink_to(external)
            with self.assertRaises(ValueError):
                distribution.inspect(directory, self.info)


if __name__ == "__main__":
    unittest.main()
