"""Use an isolated home; never bootstrap a real user service."""
import os
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'onboarding'))
from setup_engine import SetupEngine, SetupError


class LoginStartTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name).resolve()
        self.engine = SetupEngine(ROOT, home)
        self.engine.write_state(dict(version=1, localServicesInstalled=True))
        self.folder = home / 'Library/LaunchAgents'
        self.folder.mkdir(parents=True)
        for f in (ROOT / 'launchagents').glob('*.plist'):
            data = plistlib.loads(f.read_bytes())
            data.setdefault('EnvironmentVariables', {})['MCPGO_INSTALL_ROOT'] = str(ROOT)
            (self.folder / f.name).write_bytes(plistlib.dumps(data))
        self.initial = self.snapshot()

    def snapshot(self):
        return {p: p.read_bytes() for p in self.folder.iterdir()}

    def change(self, value):
        return self.engine.login_start(dict(confirmed=True, enabled=value))

    def test_roundtrip(self):
        for value in (True, True, False, False):
            self.assertEqual(self.change(value)['loginStart'], 'on' if value else 'off')
            changed = 0
            for path, raw in self.initial.items():
                target = plistlib.loads(raw)
                if path in self.engine._login_files():
                    changed += 1
                    target.update(RunAtLoad=value, KeepAlive={'SuccessfulExit': False} if value else False)
                    self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                self.assertEqual(plistlib.loads(path.read_bytes()), target)
            self.assertEqual(changed, 4)

    def test_no_consent(self):
        for payload in ({}, {'enabled': True}, {'confirmed': True, 'enabled': 'no'}):
            with self.assertRaises(SetupError):
                self.engine.login_start(payload)
        self.assertEqual(self.initial, self.snapshot())

    def test_foreign_or_missing(self):
        path = self.folder / 'com.mcphub.playwright.tunnel.plist'
        path.write_bytes(plistlib.dumps({'Label': path.stem}))
        before = self.snapshot()
        with self.assertRaises(SetupError):
            self.change(True)
        self.assertEqual(before, self.snapshot())
        path.unlink()
        with self.assertRaises(SetupError):
            self.change(True)
        path.symlink_to(self.folder / 'com.mcphub.playwright.proxy.plist')
        with self.assertRaises(SetupError):
            self.change(True)

    def test_rollback(self):
        original = os.replace
        def fail(src, dest):
            if Path(dest).name == 'com.mcphub.playwright.proxy.plist':
                raise OSError('simulated partial write')
            return original(src, dest)
        with patch.object(os, 'replace', fail), self.assertRaises(OSError):
            self.change(True)
        self.assertEqual(self.initial, self.snapshot())
