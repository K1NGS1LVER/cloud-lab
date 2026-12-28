#!/usr/bin/env python3
"""Unit tests for pure logic in floci-run.py, localstack-run.py and env.sh.

These run without Docker. They import the project modules directly so each
pure function gets deterministic coverage regardless of the emulator state.
"""
import importlib.util
import json
import os
import subprocess
import sys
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


class TestNormalizeImage(unittest.TestCase):
    """floci-run.normalize_image / localstack-run.normalize_image."""

    def test_floci_repo_full_tag(self):
        self.assertEqual(floci.normalize_image("aws", "floci/floci:2.7.0"), "floci/floci:2.7.0")
        self.assertEqual(floci.normalize_image("gcp", "floci/floci-gcp:0.16.0"), "floci/floci-gcp:0.16.0")

    def test_floci_repo_no_tag_adds_latest(self):
        self.assertEqual(floci.normalize_image("aws", "floci/floci"), "floci/floci:latest")
        self.assertEqual(floci.normalize_image("gcp", "floci/floci-gcp"), "floci/floci-gcp:latest")

    def test_floci_bare_tag_prefixes_repo(self):
        self.assertEqual(floci.normalize_image("aws", "2.7.0"), "floci/floci:2.7.0")
        self.assertEqual(floci.normalize_image("gcp", "v0.16.0"), "floci/floci-gcp:v0.16.0")

    def test_floci_unknown_repo_passthrough_plus_latest(self):
        self.assertEqual(floci.normalize_image("aws", "myrepo/myimage"), "myrepo/myimage:latest")
        self.assertEqual(floci.normalize_image("aws", "myrepo/myimage:tag"), "myrepo/myimage:tag")

    def test_floci_whitespace_and_empty_rejected(self):
        for bad in ["", None, "   ", "\t", "\n", "floci/floci : 2.7.0"]:
            self.assertIsNone(floci.normalize_image("aws", bad))
        self.assertIsNone(floci.normalize_image("gcp", ""))

    def test_localstack_repo_full_tag(self):
        self.assertEqual(localstack.normalize_image("localstack/localstack:4.14.0"), "localstack/localstack:4.14.0")

    def test_localstack_repo_no_tag_adds_latest(self):
        self.assertEqual(localstack.normalize_image("localstack/localstack"), "localstack/localstack:latest")

    def test_localstack_bare_tag_prefixes_repo(self):
        self.assertEqual(localstack.normalize_image("4.14.0"), "localstack/localstack:4.14.0")
        self.assertEqual(localstack.normalize_image("latest"), "localstack/localstack:latest")

    def test_localstack_unknown_repo_passthrough_plus_latest(self):
        self.assertEqual(localstack.normalize_image("other/thing"), "other/thing:latest")
        self.assertEqual(localstack.normalize_image("other/thing:tag"), "other/thing:tag")

    def test_localstack_whitespace_and_empty_rejected(self):
        for bad in ["", None, "   ", "\t", "\n"]:
            self.assertIsNone(localstack.normalize_image(bad))


class TestCloudCfg(unittest.TestCase):
    """floci-run.cloud_cfg validates cloud names."""

    def test_aws_and_gcp(self):
        for cloud in ("aws", "gcp"):
            cfg = floci.cloud_cfg(cloud)
            self.assertIsInstance(cfg, dict)
            self.assertEqual(cfg["container"], ("floci-aws" if cloud == "aws" else "floci-gcp"))

    def test_bad_cloud_exits_2(self):
        with self.assertRaises(SystemExit) as cm:
            floci.cloud_cfg("s3")
        self.assertEqual(cm.exception.code, 2)


class TestDesiredResources(unittest.TestCase):
    """floci-run.desired / localstack-run.desired parse resources.json."""

    def test_floci_aws_memory_matches_resources(self):
        doc = json.loads(RESOURCES.read_text())
        services = doc["services"]
        expected = sum(v["mib"] for k, v in services.items() if k.startswith("aws:") and v.get("enabled"))
        mem, env, source = floci.desired("aws")
        self.assertEqual(mem, expected)
        self.assertGreaterEqual(mem, 2048)
        self.assertEqual(env["FLOCI_STORAGE_MODE"], "hybrid")
        self.assertEqual(env["FLOCI_BASE_URL"], "http://localhost:4566")
        self.assertEqual(env["FLOCI_REQUEST_LOG_ENABLED"], "true")
        self.assertEqual(env["FLOCI_SERVICES_UI_ENABLED"], "false")
        self.assertIn("FLOCI_REQUEST_LOG_FILE", env)

    def test_floci_gcp_memory_matches_resources(self):
        doc = json.loads(RESOURCES.read_text())
        expected = sum(v["mib"] for k, v in doc["services"].items() if k.startswith("gcp:") and v.get("enabled"))
        mem, env, source = floci.desired("gcp")
        self.assertEqual(mem, expected)
        self.assertEqual(mem, 4096)
        self.assertEqual(env["FLOCI_GCP_STORAGE_MODE"], "hybrid")
        self.assertEqual(env["FLOCI_GCP_BASE_URL"], "http://localhost:4588")

    def test_disabled_service_emits_env_var(self):
        # Build a temp resources file with one disabled service.
        doc = json.loads(RESOURCES.read_text())
        full_sum = sum(v["mib"] for k, v in doc["services"].items()
                       if k.startswith("aws:") and v.get("enabled"))
        doc["services"]["aws:s3"] = {"enabled": False, "mib": 224}
        tmp = ROOT / "resources.tmp.json"
        RESOURCES.rename(tmp)
        try:
            RESOURCES.write_text(json.dumps(doc))
            mem, env, source = floci.desired("aws")
            self.assertEqual(env.get("FLOCI_SERVICES_S3_ENABLED"), "false")
            self.assertEqual(mem, full_sum - 224)
        finally:
            RESOURCES.unlink()
            tmp.rename(RESOURCES)

    def test_no_resources_uses_default_memory(self):
        RESOURCES.rename(ROOT / "resources.bak.json")
        try:
            mem, env, source = floci.desired("aws")
            self.assertEqual(mem, floci.CLOUDS["aws"]["default_mem"])
            self.assertTrue(source.startswith("defaults"))
        finally:
            (ROOT / "resources.bak.json").rename(RESOURCES)

    def test_bad_resources_uses_defaults_with_message(self):
        RESOURCES.rename(ROOT / "resources.bak.json")
        try:
            ROOT.joinpath("resources.json").write_text("{ not valid json")
            mem, env, source = floci.desired("aws")
            self.assertEqual(mem, floci.CLOUDS["aws"]["default_mem"])
            self.assertTrue(source.startswith("defaults"))
        finally:
            (ROOT / "resources.bak.json").rename(RESOURCES)


class TestLocalStackDesired(unittest.TestCase):
    """localstack-run.desired parses resources.json for AWS."""

    def test_memory_and_services_match(self):
        doc = json.loads(RESOURCES.read_text())
        enabled = [k.split(":", 1)[1] for k, v in doc["services"].items()
                   if k.startswith("aws:") and v.get("enabled") and v.get("mib", 0) > 0]
        mem, services_csv, source = localstack.desired()
        self.assertEqual(mem, sum(doc["services"]["aws:" + name]["mib"] for name in enabled))
        self.assertIsNotNone(services_csv)
        self.assertEqual(set(services_csv.split(",")), set(enabled))
        self.assertEqual(source, "resources.json")

    def test_no_aws_services_falls_back_to_default(self):
        doc = json.loads(RESOURCES.read_text())
        original = dict(doc["services"])
        doc["services"] = {k: v for k, v in original.items() if not k.startswith("aws:")}
        tmp = ROOT / "resources.tmp.json"
        RESOURCES.rename(tmp)
        try:
            RESOURCES.write_text(json.dumps(doc))
            mem, services_csv, source = localstack.desired()
            self.assertEqual(mem, localstack.DEFAULT_MEM_MIB)
            self.assertIsNone(services_csv)
        finally:
            RESOURCES.unlink()
            tmp.rename(RESOURCES)


class TestProvidersRoundTrip(unittest.TestCase):
    """load_providers / save_providers preserve shape and defaults."""

    def test_save_and_load_round_trip(self):
        original = json.loads(PROVIDERS.read_text())
        try:
            floci.save_providers({"gcp": "localcloud", "aws": "localstack", "custom": "x"})
            doc = floci.load_providers()
            self.assertEqual(doc["gcp"], "localcloud")
            self.assertEqual(doc["aws"], "localstack")
            self.assertEqual(doc["custom"], "x")
        finally:
            PROVIDERS.write_text(json.dumps(original, indent=2) + "\n")

    def test_load_providers_missing_keys_still_falls_back_via_emulation(self):
        original = PROVIDERS.read_text()
        try:
            PROVIDERS.write_text("{}\n")
            doc = floci.load_providers()
            self.assertEqual(doc, {})
            # load_image falls back to the default image when no key is present.
            aws_img = floci.load_image("aws")
            self.assertEqual(aws_img, floci.CLOUDS["aws"]["default_image"])
            gcp_img = floci.load_image("gcp")
            self.assertEqual(gcp_img, floci.CLOUDS["gcp"]["default_image"])
        finally:
            PROVIDERS.write_text(original)

    def test_save_image_enforces_provider_defaults(self):
        original = PROVIDERS.read_text()
        try:
            floci.save_image("aws", "custom:1")
            floci.save_image("gcp", "custom-gcp:1")
            doc = floci.load_providers()
            self.assertEqual(doc["flociAwsImage"], "custom:1")
            self.assertEqual(doc["flociGcpImage"], "custom-gcp:1")
            self.assertEqual(floci.load_image("aws"), "custom:1")
            self.assertEqual(floci.load_image("gcp"), "custom-gcp:1")
            # Provider defaults are added when missing, without clobbering existing values.
            self.assertEqual(doc.get("gcp"), "floci-gcp")
            self.assertEqual(doc.get("aws"), "floci")
        finally:
            PROVIDERS.write_text(original)

    def test_load_providers_on_corrupt_json_returns_empty(self):
        original = PROVIDERS.read_text()
        try:
            PROVIDERS.write_text("{ this is not json")
            doc = floci.load_providers()
            self.assertEqual(doc, {})
        finally:
            PROVIDERS.write_text(original)


class TestEnvSh(unittest.TestCase):
    """env.sh must set the expected exported variables for both providers."""

    def test_env_sh_variables(self):
        script = (
            "set -euo pipefail; source \"$ROOT/env.sh\"; "
            "echo \"GCP_PROVIDER=$CLOUDLAB_GCP_PROVIDER\"; "
            "echo \"AWS_PROVIDER=$CLOUDLAB_AWS_PROVIDER\"; "
            "echo \"AWS_ENDPOINT_URL=$AWS_ENDPOINT_URL\"; "
            "echo \"GOOGLE_CLOUD_PROJECT=$GOOGLE_CLOUD_PROJECT\"; "
            "echo \"GCLOUD_PROJECT=$GCLOUD_PROJECT\"; "
            "echo \"STORAGE_EMULATOR_HOST=$STORAGE_EMULATOR_HOST\"; "
            "echo \"PUBSUB_EMULATOR_HOST=$PUBSUB_EMULATOR_HOST\"; "
            "echo \"FIRESTORE_EMULATOR_HOST=$FIRESTORE_EMULATOR_HOST\"; "
            "echo \"SECRET_MANAGER_EMULATOR_HOST=$SECRET_MANAGER_EMULATOR_HOST\"; "
        )
        env = os.environ.copy()
        env["ROOT"] = str(ROOT)
        r = subprocess.run(["bash", "-c", script], env=env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        out = r.stdout
        for expected in [
            "GCP_PROVIDER=floci-gcp",
            "AWS_PROVIDER=floci",
            "AWS_ENDPOINT_URL=http://127.0.0.1:4566",
            "GOOGLE_CLOUD_PROJECT=floci-local",
            "GCLOUD_PROJECT=floci-local",
            "STORAGE_EMULATOR_HOST=http://127.0.0.1:4588",
            "PUBSUB_EMULATOR_HOST=127.0.0.1:4588",
            "FIRESTORE_EMULATOR_HOST=127.0.0.1:4588",
            "SECRET_MANAGER_EMULATOR_HOST=127.0.0.1:4588",
        ]:
            self.assertIn(expected, out, f"missing {expected!r} in:\n{out}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
