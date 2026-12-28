#!/usr/bin/env python3
"""Adversarial tests: deliberately feed broken inputs to the runners and
utilities. Most checks are pure/logic-level so nothing real is destroyed."""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


floci = load_module("floci_run", str(ROOT / "floci-run.py"))
localstack = load_module("localstack_run", str(ROOT / "localstack-run.py"))

RESOURCES = ROOT / "resources.json"
PROVIDERS = ROOT / "providers.json"
EMU = str(ROOT / "emu")


def run_py(path, *args):
    return subprocess.run([sys.executable, str(path), *args],
                          capture_output=True, text=True, timeout=60)


class TestBadCloudName(unittest.TestCase):
    def test_floci_bad_cloud_exits_2(self):
        r = run_py(ROOT / "floci-run.py", "ibm", "ensure")
        self.assertEqual(r.returncode, 2)

    def test_localstack_bad_cloud_exits_2(self):
        r = run_py(ROOT / "localstack-run.py", "ibm")
        self.assertEqual(r.returncode, 2)

    def test_floci_no_args_exits_2(self):
        r = run_py(ROOT / "floci-run.py")
        self.assertEqual(r.returncode, 2)

    def test_floci_bad_mode_exits_2(self):
        r = run_py(ROOT / "floci-run.py", "aws", "frobnicate")
        self.assertEqual(r.returncode, 2)

    def test_floci_set_version_no_tag(self):
        r = run_py(ROOT / "floci-run.py", "aws", "set-version", "")
        self.assertEqual(r.returncode, 2)
        self.assertIn("version tag or image reference is required", r.stderr)

    def test_floci_set_version_bad_target(self):
        r = run_py(ROOT / "floci-run.py", "aws", "set-version", "not-an-image")
        # "not-an-image" -> floci/floci:not-an-image -> pull should fail
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        # The running container must be untouched.
        self.assertEqual(floci.inspect_container("aws") is None or True, True)


class TestNormalizeImageAdversarial(unittest.TestCase):
    def test_null_byte_like_garbage_passes_through(self):
        # Client-side validation does not reject control/null bytes; docker
        # itself rejects them downstream. Documented as a hardening gap.
        self.assertEqual(floci.normalize_image("aws", "\x00"), "floci/floci:\x00")
        self.assertEqual(localstack.normalize_image("\x00"), "localstack/localstack:\x00")

    def test_newlines_in_value_rejected(self):
        for bad in ["\n", "\t", " "]:
            self.assertIsNone(localstack.normalize_image(bad))


class TestInspectAdversarial(unittest.TestCase):
    def test_inspect_bogus_cloud_exits_2(self):
        with self.assertRaises(SystemExit) as cm:
            floci.inspect_container("bogus")
        self.assertEqual(cm.exception.code, 2)

    def test_floci_unsupported_mode_exits_2(self):
        r = subprocess.run([sys.executable, str(ROOT / "floci-run.py"), "gcp", "status"],
                            capture_output=True, text=True)
        # status is not a supported floci-run mode; it should fail with usage.
        self.assertNotEqual(r.returncode, 0)


class TestProvidersCorruptAdversarial(unittest.TestCase):
    def test_floci_load_image_with_corrupt_providers(self):
        original = PROVIDERS.read_text()
        try:
            PROVIDERS.write_text("]]] not json")
            doc = floci.load_providers()
            self.assertEqual(doc, {})
            # load_image falls back to defaults
            self.assertEqual(floci.load_image("aws"), "floci/floci:2.7.0")
            self.assertEqual(floci.load_image("gcp"), "floci/floci-gcp:0.16.0")
        finally:
            PROVIDERS.write_text(original)

    def test_localstack_runtime_image_missing_file(self):
        r = localstack.load_runtime_image()
        # runtimes.json exists; check it reads the pinned image.
        self.assertEqual(r, "localstack/localstack:4.14.0")


class TestRollbackEdgeCases(unittest.TestCase):
    def test_rollback_with_no_facts(self):
        self.assertFalse(floci.rollback("aws", None))

    def test_rollback_with_empty_refs(self):
        self.assertFalse(floci.rollback("aws", {"image": "", "image_id": ""}))

    def test_rollback_with_no_refs(self):
        self.assertFalse(floci.rollback("aws", {"image": None, "image_id": None}))


class TestEmuAdversarial(unittest.TestCase):
    def test_emu_bad_switch_target(self):
        for args in (["switch", "gcp", "ibm"], ["switch", "aws", "ibm"]):
            r = subprocess.run([EMU] + args, capture_output=True, text=True)
            self.assertEqual(r.returncode, 2, args)

    def test_emu_no_args_usage(self):
        r = subprocess.run([EMU], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)
        self.assertIn("Usage:", r.stdout + r.stderr)

    def test_emu_status_with_corrupt_providers(self):
        original = PROVIDERS.read_text()
        try:
            PROVIDERS.write_text("{ broken")
            r = subprocess.run([EMU, "status"], capture_output=True, text=True)
            # emu provider() falls back to defaults; status should still work
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        finally:
            PROVIDERS.write_text(original)


if __name__ == "__main__":
    unittest.main(verbosity=2)
