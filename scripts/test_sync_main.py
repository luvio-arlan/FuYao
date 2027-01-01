"""Exercise the Mac checkout helper against an isolated, file-only Git remote."""
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SYNC = Path(__file__).with_name("sync_main.command").resolve()
GITHUB = "https://github.com/luvio-arlan/FuYao.git"


class SyncMainTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.script = self.home / SYNC.name
        shutil.copyfile(SYNC, self.script)
        self.origin = self.home / "source"
        self.local = self.home / "FuYao-main"
        self.clean = self.home / "FuYao-main-clean"
        self.env = {"HOME": str(self.home), "PATH": os.environ["PATH"],
                    "GIT_CONFIG_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": "file"}
        self.git(self.home, "config", "--global", f"url.{self.origin.as_uri()}.insteadOf", GITHUB)
        self.git(self.home, "config", "--global", "user.email", "fixture@example.invalid")
        self.git(self.home, "config", "--global", "user.name", "Fixture")
        self.git(self.home, "init", "--initial-branch=main", str(self.origin))
        (self.origin / ".gitignore").write_text("build/\n")
        self.commit(self.origin, "first")

    def git(self, root, *args):
        return subprocess.run(["git", *args], cwd=root, env=self.env, text=True,
                              capture_output=True, check=True).stdout.strip()

    def commit(self, root, value):
        (root / "file").write_text(value)
        self.git(root, "add", "-A")
        self.git(root, "commit", "-m", value)
        return self.git(root, "rev-parse", "HEAD")

    def sync(self, *args, success=True):
        result = subprocess.run(["/bin/bash", self.script, *args], cwd=self.home, env=self.env,
                                text=True, capture_output=True, timeout=25, check=False)
        msg = result.stdout + result.stderr
        self.assertEqual(result.returncode == 0, success, msg)
        if success:
            self.assertIn(self.git(self.origin, "rev-parse", "HEAD"), result.stdout)
        return msg

    def test_first_clone_repeat_update_and_read_only_check(self):
        self.sync()
        self.sync()
        new = self.commit(self.origin, "remote")
        self.sync("--check", success=False)
        self.assertEqual((self.local / "file").read_text(), "first")
        self.sync()
        self.assertEqual(self.git(self.local, "rev-parse", "HEAD"), new)
        self.assertEqual(self.git(self.local, "status", "--porcelain"), "")
        self.sync("--check")

    def test_staged_untracked_and_ignored_files_survive_beside_reusable_copy(self):
        self.sync()
        (self.local / "file").write_text("local")
        self.git(self.local, "add", "file")
        (self.local / "notes").write_text("notes")
        (self.local / "build").mkdir()
        (self.local / "build/keep").write_text("cache")
        before = self.git(self.local, "status", "--porcelain")
        self.commit(self.origin, "remote")
        self.sync()
        self.assertEqual((self.clean / "file").read_text(), "remote")
        self.commit(self.origin, "next")
        self.sync()
        self.assertEqual((self.clean / "file").read_text(), "next")
        self.assertEqual(self.git(self.local, "status", "--porcelain"), before)
        for key, value in [("file", "local"), ("notes", "notes"), ("build/keep", "cache")]:
            self.assertEqual((self.local / key).read_text(), value)

    def test_divergence_never_rewrites_either_side_or_overwrites_second_copy(self):
        self.sync()
        local = self.commit(self.local, "local")
        remote = self.commit(self.origin, "remote")
        self.sync()
        self.assertEqual(self.git(self.local, "rev-parse", "HEAD"), local)
        self.assertEqual(self.git(self.clean, "rev-parse", "HEAD"), remote)
        (self.clean / "file").write_text("uncommitted")
        self.sync(success=False)
        self.assertEqual((self.clean / "file").read_text(), "uncommitted")
        self.assertEqual(self.git(self.origin, "rev-parse", "HEAD"), remote)

    def test_wrong_branch_path_with_spaces_and_foreign_remote(self):
        other = self.home / "扶摇 本地"
        self.sync(other)
        self.git(other, "switch", "-c", "experiment")
        self.sync(other)
        self.assertEqual(self.git(other, "branch", "--show-current"), "experiment")
        fallback = self.home / "扶摇 本地-clean"
        self.git(fallback, "remote", "set-url", "origin", self.origin.as_uri())
        self.sync(other, success=False)
        self.assertEqual(self.git(fallback, "remote", "get-url", "origin"), self.origin.as_uri())

    def test_repo_copy_resolves_its_own_root_and_can_update_itself(self):
        helper = self.origin / "scripts" / SYNC.name
        helper.parent.mkdir()
        shutil.copyfile(SYNC, helper)
        self.commit(self.origin, "has helper")
        other = self.home / "Mac"
        self.sync(other)
        self.script = other / "scripts" / SYNC.name
        helper.write_text(helper.read_text() + "\n# next version\n")
        self.commit(self.origin, "updated")
        self.sync()
        self.assertEqual(self.script.read_bytes(), helper.read_bytes())
        self.assertFalse(self.local.exists())

    def test_ignored_path_never_overwritten_by_new_tracked_file(self):
        self.sync()
        for path in [self.origin, self.local]:
            (path / "build").mkdir()
            (path / "build/artifact").write_text(path.name)
        self.git(self.origin, "add", "-f", "build/artifact")
        self.commit(self.origin, "added tracked path")
        self.sync(success=False)
        self.assertEqual((self.local / "build/artifact").read_text(), self.local.name)
        self.assertEqual((self.local / "file").read_text(), "first")

    def test_hidden_index_change_and_offline_origin_never_report_a_match(self):
        self.sync()
        self.git(self.local, "update-index", "--assume-unchanged", "file")
        (self.local / "file").write_text("local")
        self.sync("--check", success=False)
        self.sync()
        self.assertEqual((self.local / "file").read_text(), "local")
        self.origin.rename(self.home / "offline")
        message = self.sync(self.clean, success=False)
        self.assertNotIn("已核对", message)
