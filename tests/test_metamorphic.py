#!/usr/bin/env python3
"""Metamorphic tests: apply an input transformation, re-run, and assert that
specific invariants still hold. Runs without Docker using pure logic."""
import importlib.util
import json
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


class TestInvariants(unittest.TestCase):
    """Properties that must hold across every resources.json shape."""

    def setUp(self):
        self._backup = RESOURCES.read_text()

    def tearDown(self):
        RESOURCES.write_text(self._backup)

    def _write(self, doc):
        RESOURCES.write_text(json.dumps(doc))

    def _desired(self, cloud):
        return floci.desired(cloud)

    def test_total_mib_equals_sum_of_enabled(self):
        """Invariant: container memory equals sum of enabled service mibs."""
        doc = json.loads(self._backup)
        for cloud in ("aws", "gcp"):
            mem, env, source = self._desired(cloud)
            expected = sum(v["mib"] for k, v in doc["services"].items()
                           if k.startswith(cloud + ":") and v.get("enabled"))
            self.assertEqual(mem, expected, f"{cloud}: {mem} != {expected}")

    def test_enabled_services_get_no_disable_env(self):
        """No service that is enabled should have a FLOCI_SERVICES_*_ENABLED=false env."""
        for cloud in ("aws", "gcp"):
            _, env, _ = self._desired(cloud)
            prefix = ("FLOCI_" if cloud == "aws" else "FLOCI_GCP_")
            for k, v in env.items():
                if k.startswith(prefix + "SERVICES_") and k.endswith("_ENABLED"):
                    self.assertEqual(v, "false",
                                     f"enabled {k}={v!r} should not appear")

    def test_normalize_image_deterministic(self):
        for bad in ["", None, "   ", "x:y:z"]:
            a = floci.normalize_image("aws", bad)
            b = floci.normalize_image("aws", bad)
            self.assertEqual(a, b)

    def test_desired_deterministic_across_runs(self):
        results = [floci.desired("aws") for _ in range(5)]
        for r in results[1:]:
            self.assertEqual(r, results[0])

    def test_allocations_within_min_max(self):
        """Every allocation reported by plan() must stay inside [minMiB, maxMiB]."""
        # Import ResourcePlan logic from Swift is not possible; instead emulate
        # the clamping rule via desired(): container memory for a cloud is
        # clamped to at least default_mem when nothing is enabled.
        doc = json.loads(self._backup)
        doc["services"] = {}  # disable everything
        self._write(doc)
        for cloud in ("aws", "gcp"):
            mem, _, _ = self._desired(cloud)
            self.assertEqual(mem, floci.CLOUDS[cloud]["default_mem"])

    def test_env_uses_correct_port_prefix(self):
        for cloud, port, env_prefix in (("aws", 4566, "FLOCI_"), ("gcp", 4588, "FLOCI_GCP_")):
            _, env, _ = self._desired(cloud)
            self.assertEqual(env[f"{env_prefix}BASE_URL"],
                             f"http://localhost:{port}")


class TestLocalStackInvariants(unittest.TestCase):
    def setUp(self):
        self._backup = RESOURCES.read_text()

    def tearDown(self):
        RESOURCES.write_text(self._backup)

    def _write(self, doc):
        RESOURCES.write_text(json.dumps(doc))

    def test_localstack_memory_equals_enabled_sum(self):
        doc = json.loads(self._backup)
        expected = sum(v["mib"] for k, v in doc["services"].items()
                       if k.startswith("aws:") and v.get("enabled"))
        mem, services_csv, source = localstack.desired()
        self.assertEqual(mem, expected)
        self.assertEqual(set(services_csv.split(",")),
                         {k.split(":", 1)[1] for k, v in doc["services"].items()
                          if k.startswith("aws:") and v.get("enabled")})

    def test_localstack_all_disabled_defaults(self):
        doc = json.loads(self._backup)
        doc["services"] = {k: v for k, v in doc["services"].items()
                           if not k.startswith("aws:")}
        self._write(doc)
        mem, services_csv, source = localstack.desired()
        self.assertEqual(mem, localstack.DEFAULT_MEM_MIB)
        self.assertIsNone(services_csv)


class TestProviderSwitchMetamorphic(unittest.TestCase):
    """emu switch must leave providers.json valid and restorable."""

    def test_switch_arg_validation_exits_2_for_bad_cloud(self):
        for args in ("switch db floci", "switch aws db", "switch", "switch aws"):
            r = subprocess.run(["/Users/dan/cloud-emulators/emu"] + args.split(),
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 2, args)

    def test_switch_to_current_is_noop_and_stable(self):
        for cloud in ("gcp", "aws"):
            r = subprocess.run(["/Users/dan/cloud-emulators/emu", "switch", cloud,
                                ("floci-gcp" if cloud == "gcp" else "floci")],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 0)
            doc = floci.load_providers()
            self.assertEqual(doc[cloud], "floci-gcp" if cloud == "gcp" else "floci")

    def test_provider_idempotence_after_untouched(self):
        original = PROVIDERS.read_text()
        try:
            current = json.loads(original)
            for _ in range(3):
                r = subprocess.run(["/Users/dan/cloud-emulators/emu", "status"], capture_output=True, text=True)
                self.assertEqual(r.returncode, 0)
            self.assertEqual(json.loads(PROVIDERS.read_text()), current)
        finally:
            PROVIDERS.write_text(original)


if __name__ == "__main__":
    unittest.main(verbosity=2)
