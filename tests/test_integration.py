#!/usr/bin/env python3
"""Integration + end-to-end tests for Cloud Lab.

Covers emu status/switch, env.sh <-> SDK handoff, and the fallback runtimes
(LocalStack for AWS, LocalCloud for GCP). Switches are always restored back to
the Floci primary runtime when the test ends.

Run with the SDK venv:  .venv-sdk/bin/python tests/test_integration.py
"""
import json
import os
import subprocess
import sys
import time
import unittest
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
EMU = str(ROOT / "emu")
ENV_SH = str(ROOT / "env.sh")
VENV_PY = str(ROOT / ".venv-sdk" / "bin" / "python")


def emu(*args, timeout=300):
    return subprocess.run([EMU, *args], capture_output=True, text=True, timeout=timeout)


def curl(url, timeout=3):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except Exception as e:
        return None, str(e)


class TestEmuStatus(unittest.TestCase):
    def test_status_reports_both_clouds(self):
        r = emu("status")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("AWS", r.stdout)
        self.assertIn("GCP", r.stdout)

    def test_status_when_running_shows_ports(self):
        r = emu("status")
        self.assertIn("4566", r.stdout)
        self.assertIn("4588", r.stdout)


class TestEnvAndSDK(unittest.TestCase):
    """env.sh must hand a working environment to the Python SDKs."""

    def test_env_gives_working_boto3_s3(self):
        try:
            import boto3
        except ImportError:
            self.skipTest("boto3 not installed")
        script = (
            "source %s; " + VENV_PY + " - <<'PY'\n"
            "import os, boto3\n"
            "s3 = boto3.client('s3')\n"
            "s3.create_bucket(Bucket='envtest-bucket') if not any(b['Name']=='envtest-bucket' for b in s3.list_buckets().get('Buckets', [])) else None\n"
            "s3.put_object(Bucket='envtest-bucket', Key='x', Body=b'1')\n"
            "print('OK')\n"
            "PY"
        ) % ENV_SH
        r = subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("OK", r.stdout)

    def test_env_gives_working_gcs(self):
        try:
            from google.cloud import storage  # noqa: F401
        except ImportError:
            self.skipTest("google-cloud-storage not installed")
        script = (
            "source %s; " + VENV_PY + " - <<'PY'\n"
            "from google.cloud import storage\n"
            "c = storage.Client(project='floci-local')\n"
            "b = c.bucket('envtest-gcs')\n"
            "if not b.exists():\n"
            "    c.create_bucket('envtest-gcs')\n"
            "b.blob('x').upload_from_string(b'1')\n"
            "print('OK')\n"
            "PY"
        ) % ENV_SH
        r = subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("OK", r.stdout)


class TestProviderSwitch(unittest.TestCase):
    """End-to-end provider switching for both clouds.

    Always restores the Floci primary provider in a finally block.
    """

    def _switch(self, cloud, target):
        r = emu("switch", cloud, target, timeout=600)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        doc = json.loads((ROOT / "providers.json").read_text())
        self.assertEqual(doc[cloud], target)
        return r

    @staticmethod
    def _env_output():
        script = "source %s; echo \"$CLOUDLAB_GCP_PROVIDER\"; echo \"$CLOUDLAB_AWS_PROVIDER\"" % ENV_SH
        return subprocess.run(["bash", "-c", script], capture_output=True, text=True).stdout.split()

    def test_aws_switch_localstack_and_back(self):
        try:
            self._switch("aws", "localstack")
            status, body = curl("http://127.0.0.1:4566/_localstack/health", timeout=10)
            self.assertEqual(status, 200, body)
            gcp, aws = self._env_output()
            self.assertEqual(aws, "localstack")
            # boto3 works against LocalStack
            script = (
                "source %s; " + VENV_PY + " - <<'PY'\n" +
                "import boto3\n"
                "s3 = boto3.client('s3')\n"
                "s3.list_buckets()\n"
                "print('OK')\n"
                "PY"
            ) % ENV_SH
            r = subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn("OK", r.stdout)
        finally:
            try:
                self._switch("aws", "floci")
                st, body = curl("http://127.0.0.1:4566/_floci/health")
                self.assertEqual(st, 200)
            except Exception:
                pass

    def test_gcp_switch_localcloud_and_back(self):
        try:
            self._switch("gcp", "localcloud")
            gcp, aws = self._env_output()
            self.assertEqual(gcp, "localcloud")
            # LocalCloud serves a console/gateway on 5380.
            st, body = curl("http://127.0.0.1:5380/", timeout=10)
            self.assertIsNotNone(st, body)
        finally:
            try:
                self._switch("gcp", "floci-gcp")
                st, body = curl("http://127.0.0.1:4588/_floci/health")
                self.assertEqual(st, 200)
            except Exception:
                pass

    def test_switching_is_idempotent(self):
        a = emu("switch", "aws", "floci", timeout=300)
        b = emu("switch", "aws", "floci", timeout=300)
        for r in (a, b):
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("already set", b.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
