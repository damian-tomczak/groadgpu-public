#!/usr/bin/env python3
"""Exercise the remote deployment decision in an isolated /var/lib."""

import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from groadgpu_deploy import APPLY, remote_script


class RemoteCommandSizeTest(unittest.TestCase):
    def test_large_manifest_is_streamed_and_removed_after_failure(self):
        def remote(args, **kwargs):
            self.assertLess(sum(map(len, args)), 1024)
            return subprocess.run(args, **kwargs)

        # Larger than an SSH command accepted by Dropbear or a single Linux argv.
        body = "#" + "manifest " * 25000 + '\ntest "$1" = probe\n'
        with self.assertRaisesRegex(RuntimeError, "installer"):
            with remote_script(remote, body) as path:
                path = Path(path)
                self.assertEqual(path.read_text(), body)
                self.assertEqual(path.parent.stat().st_mode & 0o777, 0o700)
                remote(["sh", str(path), "probe"], check=True)
                raise RuntimeError("installer")
        self.assertFalse(path.parent.exists())


@unittest.skipUnless(shutil.which("bwrap"), "requires bubblewrap")
class ReleaseReceiptTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name)
        self.state = self.work / "state"
        self.state.mkdir()
        self.release = self.work / "release with spaces"
        self.release.mkdir()
        self.app = self.release / "app"
        self.app.write_bytes(b"app")
        self.app.chmod(0o755)
        self.installed = self.work / "system app"
        self.installed.write_bytes(b"app")
        self.digest = hashlib.sha256(b"app").hexdigest()
        self.config = self.work / "driver.conf"
        self.config.write_bytes(b"config")
        self.pci = self.work / "pci"
        self.card = self.pci / "0000:03:00.0"
        self.card.mkdir(parents=True)
        (self.card / "vendor").write_text("0x22c2\n")
        (self.card / "device").write_text("0x1100\n")
        self.receipt = self.state / "installed-release"
        self.calls = self.work / "calls"
        sudo = self.work / "sudo"
        sudo.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$CALLS"\nexit "${INSTALL_RC:-0}"\n')
        sudo.chmod(0o755)

    def apply(self, *, release_id="a" * 64, phase="probe", install_rc=0, force_reinstall=False):
        return subprocess.run([
            "bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--tmpfs", "/var/lib",
            "--bind", str(self.state), "/var/lib/groadgpu", "--bind", str(self.work), str(self.work),
            "--ro-bind", str(self.pci), "/sys/bus/pci/devices",
            "--setenv", "CALLS", str(self.calls), "--setenv", "INSTALL_RC", str(install_rc),
            "--setenv", "PATH", f"{self.work}:/usr/bin:/bin",
            "sh", "-c", APPLY, "deploy", str(self.release), phase, release_id,
            f"{self.digest}  app\n", "755 app", f"{self.digest}  {self.installed}\n", "no",
            "yes" if force_reinstall else "no", "app",
        ], capture_output=True).returncode

    def set_receipt(self, release_id):
        self.receipt.write_text(f"{release_id} {os.getuid()} {self.card.name}\n"
                                f"{hashlib.sha256(b'config').hexdigest()}  {self.config}\n")

    def test_skip_needs_matching_receipt_and_system_copy(self):
        # The release was copied but has never been installed.
        self.assertEqual(self.apply(), 0)
        self.assertIn("--release-id", self.calls.read_text())
        self.calls.unlink()
        self.set_receipt("a" * 64)
        self.assertEqual(self.apply(), 0)
        self.assertFalse(self.calls.exists())
        # An installation in a second release directory replaced the first.
        self.set_receipt("b" * 64)
        self.assertEqual(self.apply(), 0)
        self.assertTrue(self.calls.exists())
        self.calls.unlink()
        self.set_receipt("a" * 64)
        self.installed.unlink()
        self.assertEqual(self.apply(), 0)
        self.assertTrue(self.calls.exists())

    def test_stale_slot_and_changed_config_need_reinstallation(self):
        self.set_receipt("a" * 64)
        (self.card / "device").write_text("0x4321\n")
        self.assertEqual(self.apply(), 0)
        self.assertTrue(self.calls.exists())
        self.calls.unlink()
        (self.card / "device").write_text("0x1100\n")
        self.config.write_text("changed")
        self.assertEqual(self.apply(), 0)
        self.assertTrue(self.calls.exists())

    def test_force_reinstall_still_verifies_release(self):
        release_id = "a" * 64
        self.set_receipt(release_id)
        self.assertEqual(self.apply(force_reinstall=True), 0)
        self.assertEqual(self.calls.read_text().splitlines(), [f"-n ./install.sh --release-id {release_id}"])
        self.calls.unlink()
        self.app.write_bytes(b"changed")
        self.assertEqual(self.apply(force_reinstall=True), 42)
        self.assertNotEqual(self.apply(phase="verify", force_reinstall=True), 0)
        self.assertFalse(self.calls.exists())

    def test_modified_output_or_failed_install(self):
        self.app.chmod(0o644)
        self.assertEqual(self.apply(), 42)
        self.app.chmod(0o755)
        self.app.write_bytes(b"corrupt")
        self.assertEqual(self.apply(), 42)
        self.assertNotEqual(self.apply(phase="verify"), 0)
        self.assertFalse(self.calls.exists())
        self.app.write_bytes(b"app")
        # Even a sudo/installer exit equal to the rsync request must be a failure.
        self.assertEqual(self.apply(install_rc=42), 1)


if __name__ == "__main__":
    unittest.main()
