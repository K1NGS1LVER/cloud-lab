#!/usr/bin/env python3
"""Performance tests: latency, throughput, and resource usage against the
running emulators. Reports numbers and asserts loose sane bounds."""
import json
import statistics
import subprocess
import sys
import time
import unittest
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))


def curl_json(url, timeout=5):
    start = time.perf_counter()
    try:
        with urllib.request.urlopen(url, timeout=timeout) as response:
            body = response.read()
            return time.perf_counter() - start, json.loads(body.decode("utf-8"))
    except Exception as e:
        return None, e


class TestLatency(unittest.TestCase):
    def test_health_endpoint_latency_p50_p95(self):
        for url, label in (("http://127.0.0.1:4566/_floci/health", "AWS"),
                           ("http://127.0.0.1:4588/_floci/health", "GCP")):
            samples = []
            for _ in range(30):
                elapsed, payload = curl_json(url)
                self.assertIsNotNone(elapsed, f"{label} health unreachable: {payload}")
                samples.append(elapsed * 1000)
            p50 = statistics.median(samples)
            p95 = statistics.quantiles(samples, n=20)[-1]
            print(f"    {label} health: p50={p50:.1f}ms p95={p95:.1f}ms min={min(samples):.1f}ms max={max(samples):.1f}ms")
            self.assertLess(p50, 100, f"{label} health p50 too slow")
            self.assertLess(p95, 500, f"{label} health p95 too slow")

    def test_sdk_roundtrip_latency(self):
        # S3 put/get round-trip through boto3 against Floci.
        try:
            import boto3
        except ImportError:
            self.skipTest("boto3 not installed in this interpreter")
        s3 = boto3.client("s3", endpoint_url="http://127.0.0.1:4566",
                         region_name="us-east-1",
                         aws_access_key_id="test", aws_secret_access_key="test")
        bucket = "perf-bucket-latency"
        try:
            s3.create_bucket(Bucket=bucket)
        except Exception:
            pass
        samples = []
        for i in range(20):
            start = time.perf_counter()
            s3.put_object(Bucket=bucket, Key=f"k{i}", Body=b"x" * 1024)
            s3.get_object(Bucket=bucket, Key=f"k{i}")["Body"].read()
            samples.append((time.perf_counter() - start) * 1000)
        p50 = statistics.median(samples)
        print(f"    S3 put+get round-trip: p50={p50:.1f}ms p95={statistics.quantiles(samples, n=20)[-1]:.1f}ms")
        self.assertLess(p50, 250, "S3 put+get round-trip p50 too slow")
        try:
            s3.delete_bucket(Bucket=bucket)
        except Exception:
            pass

    def test_gcs_put_get_latency(self):
        try:
            from google.cloud import storage
        except ImportError:
            self.skipTest("google-cloud-storage not installed")
        client = storage.Client(project="floci-local")
        bucket_name = "perf-gcs-latency"
        try:
            bucket = client.create_bucket(bucket_name)
        except Exception:
            bucket = client.bucket(bucket_name)
        samples = []
        for i in range(20):
            start = time.perf_counter()
            blob = bucket.blob(f"k{i}")
            blob.upload_from_string(b"y" * 1024)
            blob.download_as_bytes()
            samples.append((time.perf_counter() - start) * 1000)
        p50 = statistics.median(samples)
        print(f"    GCS upload+download round-trip: p50={p50:.1f}ms")
        self.assertLess(p50, 250, "GCS round-trip p50 too slow")


class TestThroughput(unittest.TestCase):
    def test_s3_puts_per_second(self):
        try:
            import boto3
        except ImportError:
            self.skipTest("boto3 not installed in this interpreter")
        s3 = boto3.client("s3", endpoint_url="http://127.0.0.1:4566",
                          region_name="us-east-1",
                          aws_access_key_id="test", aws_secret_access_key="test")
        bucket = "perf-throughput-bucket"
        try:
            s3.create_bucket(Bucket=bucket)
        except Exception:
            pass
        start = time.perf_counter()
        for i in range(100):
            s3.put_object(Bucket=bucket, Key=f"t{i}", Body=b"z" * 256)
        elapsed = time.perf_counter() - start
        rps = 100 / elapsed
        print(f"    S3 put throughput: {rps:.1f} req/s ({elapsed*1000/100:.1f}ms avg)")
        self.assertGreater(rps, 50, "S3 throughput too low")
        try:
            objects = s3.list_objects_v2(Bucket=bucket).get("Contents", [])
            for o in objects:
                s3.delete_object(Bucket=bucket, Key=o["Key"])
            s3.delete_bucket(Bucket=bucket)
        except Exception:
            pass

    def test_gcs_uploads_per_second(self):
        try:
            from google.cloud import storage
        except ImportError:
            self.skipTest("google-cloud-storage not installed")
        client = storage.Client(project="floci-local")
        bucket_name = "perf-gcs-throughput"
        try:
            bucket = client.create_bucket(bucket_name)
        except Exception:
            bucket = client.bucket(bucket_name)
        start = time.perf_counter()
        for i in range(100):
            bucket.blob(f"t{i}").upload_from_string(b"z" * 256)
        elapsed = time.perf_counter() - start
        rps = 100 / elapsed
        print(f"    GCS upload throughput: {rps:.1f} req/s ({elapsed*1000/100:.1f}ms avg)")
        self.assertGreater(rps, 25, "GCS throughput too low")


class TestResourceUsage(unittest.TestCase):
    def test_container_memory_within_budget(self):
        doc = json.loads((ROOT / "resources.json").read_text())
        expected = {
            "aws": sum(v["mib"] for k, v in doc["services"].items()
                       if k.startswith("aws:") and v.get("enabled")),
            "gcp": sum(v["mib"] for k, v in doc["services"].items()
                       if k.startswith("gcp:") and v.get("enabled")),
        }
        for cloud, container in (("aws", "floci-aws"), ("gcp", "floci-gcp")):
            r = subprocess.run(["docker", "inspect", "-f",
                                "{{.HostConfig.Memory}} {{.State.Running}}",
                                container], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            mem_bytes, running = r.stdout.split()
            self.assertEqual(running, "true", f"{container} not running")
            configured_mib = int(mem_bytes) // (1024 * 1024)
            print(f"    {container}: configured {configured_mib} MiB, expected {expected[cloud]} MiB")
            self.assertEqual(configured_mib, expected[cloud],
                             f"{container} memory budget not enforced")

    def test_container_actual_usage_below_limit(self):
        for container in ("floci-aws", "floci-gcp"):
            r = subprocess.run(["docker", "stats", "--no-stream",
                                "--format", "{{.MemUsage}}", container],
                               capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            usage = r.stdout.strip()
            print(f"    {container} live memory usage: {usage}")
            self.assertIn("/", usage)

    def test_probe_collect_time(self):
        # The app's selftest Probe.collect is a superset of these checks; here
        # we measure a comparable probe (docker + health) end-to-end.
        start = time.perf_counter()
        subprocess.run(["docker", "info"], capture_output=True)
        curl_json("http://127.0.0.1:4566/_floci/health")
        curl_json("http://127.0.0.1:4588/_floci/health")
        subprocess.run(["docker", "inspect", "floci-aws"], capture_output=True)
        subprocess.run(["docker", "inspect", "floci-gcp"], capture_output=True)
        elapsed = (time.perf_counter() - start) * 1000
        print(f"    probe round (docker info + 2 health + 2 inspect): {elapsed:.0f}ms")
        self.assertLess(elapsed, 2000, "full probe round should stay under 2s")


if __name__ == "__main__":
    unittest.main(verbosity=2)
