#!/usr/bin/env python3
"""Verify Cloud Lab's Floci runtime features beyond SDK calls.

Run with Floci active as primary for both clouds:
    ./emu switch gcp floci-gcp
    ./emu switch aws floci
    python3 floci-feature-test.py
    python3 floci-feature-test.py --include-reset   # destructive: wipes Floci volumes

Covers health/version info, logs, Floci GCP/AWS request logs, resource-allocation
memory and disabled-service enforcement, data-preserving reinstall, bad-version
rejection, and optional reset/recreate.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.abspath(__file__))
RESOURCES = os.path.join(ROOT, "resources.json")
PROVIDERS = os.path.join(ROOT, "providers.json")
FLOCI = os.path.join(ROOT, "floci-run.py")
GCP_HEALTH = "http://127.0.0.1:4588/_floci/health"
AWS_HEALTH = "http://127.0.0.1:4566/_floci/health"
AWS_ENV = {
    **os.environ,
    "AWS_ENDPOINT_URL": "http://127.0.0.1:4566",
    "AWS_ACCESS_KEY_ID": "test",
    "AWS_SECRET_ACCESS_KEY": "test",
    "AWS_DEFAULT_REGION": "us-east-1",
    "AWS_REGION": "us-east-1",
}


def run(args, timeout=180, env=None):
    return subprocess.run(args, cwd=ROOT, env=env, text=True, capture_output=True, timeout=timeout)


def check(name, fn):
    started = time.monotonic()
    try:
        detail = fn()
        print(f"PASS  {name} ({time.monotonic() - started:.1f}s): {detail}", flush=True)
        return True
    except Exception as exc:
        message = str(exc).strip().replace("\n", " ")[:260]
        print(f"FAIL  {name} ({time.monotonic() - started:.1f}s): {type(exc).__name__}: {message}", flush=True)
        return False


def http_json(url, data=None, headers=None, timeout=8):
    request = urllib.request.Request(url, data=data, headers=headers or {})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return response.status, json.loads(response.read().decode("utf-8"))


def health(url):
    status, payload = http_json(url)
    assert status == 200 and payload.get("status") == "UP", payload
    return payload


def docker_inspect(container, template):
    result = run(["docker", "inspect", container, "--format", template], timeout=15)
    assert result.returncode == 0, (result.stderr or result.stdout).strip()
    return result.stdout.strip()


def docker_memory_mib(container):
    raw = docker_inspect(container, "{{.HostConfig.Memory}}")
    return max(1, int(raw) // (1024 * 1024))


def docker_env(container):
    raw = docker_inspect(container, "{{range .Config.Env}}{{println .}}{{end}}")
    env = {}
    for line in raw.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            env[k] = v
    return env


def desired_total(cloud):
    with open(RESOURCES, encoding="utf-8") as handle:
        doc = json.load(handle)
    total = 0
    for key, value in (doc.get("services") or {}).items():
        if key.startswith(cloud + ":") and isinstance(value, dict) and value.get("enabled"):
            total += int(value.get("mib") or 0)
    return max(64, total)


def ensure(cloud):
    result = run([sys.executable, FLOCI, cloud, "ensure"], timeout=180)
    assert result.returncode == 0, (result.stderr or result.stdout).strip()[-300:]


def test_health():
    g = health(GCP_HEALTH)
    a = health(AWS_HEALTH)
    gs = g.get("services") or {}
    as_ = a.get("services") or {}
    assert len(gs) >= 25 and g.get("version") == "0.16.0", (len(gs), g.get("version"))
    assert len(as_) >= 130 and a.get("version") == "2.7.0", (len(as_), a.get("version"))
    return f"Floci GCP {g['version']} ({len(gs)} services), Floci {a['version']} ({len(as_)} services), both UP"


def test_logs():
    g = run(["docker", "logs", "--tail", "200", "floci-gcp"], timeout=15)
    a = run(["docker", "logs", "--tail", "200", "floci-aws"], timeout=15)
    gtext = (g.stdout + g.stderr).strip()
    atext = (a.stdout + a.stderr).strip()
    assert gtext and ("io.flo.gcp" in gtext or "floci-gcp" in gtext.lower() or "Listening" in gtext), gtext[-200:]
    assert atext and ("io.flo.aws" in atext or "floci" in atext.lower() or "Ready" in atext), atext[-200:]
    return "docker logs readable for floci-gcp and floci-aws"


def test_request_logs():
    status, _ = http_json("http://127.0.0.1:4588/v1/projects/floci-local/secrets")
    assert status == 200
    time.sleep(0.4)
    g = run(["docker", "logs", "--tail", "60", "floci-gcp"], timeout=15)
    gtext = g.stdout + g.stderr
    assert "Incoming request: GET /v1/projects/floci-local/secrets" in gtext, gtext[-300:]

    body = json.dumps({"MaxResults": 1}).encode()
    status, _ = http_json(
        "http://127.0.0.1:4566/",
        data=body,
        headers={
            "X-Amz-Target": "com.amazonaws.cloudtrail.v20131101.CloudTrail_20131101.LookupEvents",
            "Content-Type": "application/x-amz-json-1.1",
        },
    )
    assert status == 200
    time.sleep(0.4)
    r = run(["docker", "exec", "floci-aws", "sh", "-c", "tail -n 30 /app/data/floci-requests.jsonl"], timeout=15)
    assert r.returncode == 0 and r.stdout.strip(), (r.stderr or r.stdout).strip()
    found = False
    for line in r.stdout.splitlines():
        line = line.strip()
        if not line:
            continue
        entry = json.loads(line)
        target = ""
        for header in (entry.get("request") or {}).get("headers") or []:
            if header.get("name", "").lower() == "x-amz-target":
                target = header.get("value", "")
        if "LookupEvents" in target:
            found = True
            break
    assert found, "LookupEvents request not found in floci-requests.jsonl"
    return "Floci GCP request log and Floci AWS JSONL request log both record new requests"


def test_resource_allocation():
    with open(RESOURCES, encoding="utf-8") as handle:
        original_text = handle.read()
    doc = json.loads(original_text)
    services = doc.get("services") or {}
    gcs = services.get("gcp:gcs")
    s3 = services.get("aws:s3")
    assert isinstance(gcs, dict) and isinstance(s3, dict), "resources.json missing gcp:gcs or aws:s3"
    original_gcs = int(gcs.get("mib") or 0)
    original_s3_enabled = bool(s3.get("enabled"))
    original_gcp_mem = desired_total("gcp")
    original_aws_mem = desired_total("aws")
    try:
        gcs["mib"] = max(16, original_gcs - 128)
        s3["enabled"] = False
        with open(RESOURCES, "w", encoding="utf-8") as handle:
            json.dump(doc, handle, indent=2, sort_keys=True)
            handle.write("\n")
        expected_gcp = desired_total("gcp")
        expected_aws = desired_total("aws")
        assert expected_gcp != original_gcp_mem and expected_gcp < original_gcp_mem
        ensure("gcp")
        ensure("aws")
        actual_gcp = docker_memory_mib("floci-gcp")
        actual_aws = docker_memory_mib("floci-aws")
        assert actual_gcp == expected_gcp, f"floci-gcp memory {actual_gcp} MiB != {expected_gcp} MiB"
        assert actual_aws == expected_aws, f"floci-aws memory {actual_aws} MiB != {expected_aws} MiB"
        env = docker_env("floci-aws")
        assert env.get("FLOCI_SERVICES_S3_ENABLED") == "false", env.get("FLOCI_SERVICES_S3_ENABLED")
        health(GCP_HEALTH)
        health(AWS_HEALTH)
        s3_disabled_note = "env flag set"
        if shutil.which("aws"):
            probe = run(
                ["aws", "--endpoint-url", "http://127.0.0.1:4566", "s3api", "list-buckets"],
                timeout=20,
                env=AWS_ENV,
            )
            assert probe.returncode != 0, "S3 still answered while disabled"
            s3_disabled_note = "S3 request rejected"
        disabled_ok = True
    finally:
        with open(RESOURCES, "w", encoding="utf-8") as handle:
            handle.write(original_text)
        ensure("gcp")
        ensure("aws")
    assert docker_memory_mib("floci-gcp") == original_gcp_mem, "GCP memory did not restore"
    assert docker_memory_mib("floci-aws") == original_aws_mem, "AWS memory did not restore"
    env = docker_env("floci-aws")
    assert "FLOCI_SERVICES_S3_ENABLED" not in env, "S3 disabled flag was not removed"
    health(GCP_HEALTH)
    health(AWS_HEALTH)
    if not disabled_ok:
        raise RuntimeError("unreachable")
    return (
        f"memory enforced ({expected_gcp} MiB GCP / {expected_aws} MiB AWS) and restored "
        f"({original_gcp_mem} / {original_aws_mem}); disabled S3 enforced ({s3_disabled_note}) and restored"
    )


def test_reinstall_preserves_data():
    details = []
    for cloud, container in (("gcp", "floci-gcp"), ("aws", "floci-aws")):
        marker = f"/app/data/.cloudlab-{cloud}-marker"
        write = run(["docker", "exec", container, "sh", "-c", f"echo keep > {marker}"], timeout=15)
        if write.returncode != 0:
            write = run(["docker", "exec", "-u", "0", container, "sh", "-c", f"echo keep > {marker}"], timeout=15)
        assert write.returncode == 0, (write.stderr or write.stdout).strip()
        image_before = docker_inspect(container, "{{.Config.Image}}")
        result = run([sys.executable, FLOCI, cloud, "reinstall"], timeout=180)
        assert result.returncode == 0, (result.stderr or result.stdout).strip()[-300:]
        read = run(["docker", "exec", container, "cat", marker], timeout=15)
        assert read.returncode == 0 and read.stdout.strip() == "keep", (read.stderr or read.stdout).strip()
        assert docker_inspect(container, "{{.Config.Image}}") == image_before
        run(["docker", "exec", container, "rm", "-f", marker], timeout=15)
        health(GCP_HEALTH if cloud == "gcp" else AWS_HEALTH)
        details.append(f"{container} {image_before} kept marker")
    return "; ".join(details)


def test_idempotent_ensure():
    before = {
        "floci-gcp": docker_inspect("floci-gcp", "{{.Id}}"),
        "floci-aws": docker_inspect("floci-aws", "{{.Id}}"),
    }
    g = run([sys.executable, FLOCI, "gcp", "ensure"], timeout=60)
    a = run([sys.executable, FLOCI, "aws", "ensure"], timeout=60)
    assert g.returncode == 0 and a.returncode == 0
    after = {
        "floci-gcp": docker_inspect("floci-gcp", "{{.Id}}"),
        "floci-aws": docker_inspect("floci-aws", "{{.Id}}"),
    }
    assert before == after, "ensure recreated a container unnecessarily"
    return "containers unchanged (no spurious recreate)"


def test_bad_version_rejected():
    with open(PROVIDERS, encoding="utf-8") as handle:
        providers_before = json.load(handle)
    image_before = docker_inspect("floci-aws", "{{.Config.Image}}")
    result = run([sys.executable, FLOCI, "aws", "set-version", "0.0.0-does-not-exist"], timeout=120)
    assert result.returncode != 0, "bad version unexpectedly succeeded"
    assert docker_inspect("floci-aws", "{{.Config.Image}}") == image_before
    with open(PROVIDERS, encoding="utf-8") as handle:
        providers_after = json.load(handle)
    assert providers_after.get("flociAwsImage") == providers_before.get("flociAwsImage")
    health(AWS_HEALTH)
    return "invalid tag rejected; running container and pinned image unchanged"


def test_reset():
    details = []
    for cloud, container, health_url, expects in (
        ("aws", "floci-aws", AWS_HEALTH, 130),
        ("gcp", "floci-gcp", GCP_HEALTH, 25),
    ):
        result = run([sys.executable, FLOCI, cloud, "reset"], timeout=60)
        assert result.returncode == 0, (result.stderr or result.stdout).strip()
        inspect = run(["docker", "inspect", container], timeout=10)
        assert inspect.returncode != 0, f"{container} still exists after reset"
        listed = run(["docker", "ps", "-a", "--format", "{{.Names}}"], timeout=10)
        leftovers = [n for n in listed.stdout.splitlines() if n.startswith(container + "-")]
        assert not leftovers, f"sidecars not removed: {leftovers}"
        ensure(cloud)
        payload = health(health_url)
        assert len(payload.get("services") or {}) >= expects
        details.append(f"{cloud}: reset removed container/sidecars/volume and recreated {len(payload.get('services') or {})} services")
    return "; ".join(details)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--include-reset", action="store_true", help="also test destructive Floci reset (wipes test data)")
    args = parser.parse_args()

    with open(PROVIDERS, encoding="utf-8") as handle:
        providers = json.load(handle)
    if providers.get("gcp") != "floci-gcp" or providers.get("aws") != "floci":
        print("Floci is not the active primary for both clouds. Run ./emu switch gcp floci-gcp && ./emu switch aws floci.", file=sys.stderr)
        return 2

    tests = [
        ("floci health and service counts", test_health),
        ("floci docker logs", test_logs),
        ("floci request logs (GCP log + AWS JSONL)", test_request_logs),
        ("resource allocation enforcement", test_resource_allocation),
        ("floci ensure idempotence", test_idempotent_ensure),
        ("floci reinstall preserves data", test_reinstall_preserves_data),
        ("floci invalid version rejected", test_bad_version_rejected),
    ]
    if args.include_reset:
        tests.append(("floci reset + recreate (destructive)", test_reset))

    print("Cloud Lab Floci feature test", flush=True)
    passed = failed = 0
    for name, fn in tests:
        if check(name, fn):
            passed += 1
        else:
            failed += 1
    print(f"\nSummary: {passed} passed, {failed} failed", flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
