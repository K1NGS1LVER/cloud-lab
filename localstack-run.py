#!/usr/bin/env python3
"""Ensure the LocalStack container matches ~/cloud-emulators/resources.json.

Usage: localstack-run.py ensure|restart
  ensure  - create/recreate/start LocalStack as needed, wait until the API is healthy
  restart - same, but also restart if the container is already running and current

LocalStack data lives in the localstack_data Docker volume, so recreating the
container preserves buckets, tables, queues and functions. The container image
and ports match ~/cloud-emulators/emu.
"""
import json
import os
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
RESOURCES = os.path.join(HOME, "cloud-emulators", "resources.json")
NAME = "localstack"
IMAGE = "localstack/localstack:4.14.0"
DEFAULT_MEM_MIB = 2048

ENV = os.environ.copy()
ENV["PATH"] = (
    os.path.join(HOME, ".local", "bin")
    + ":/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:"
    + ENV.get("PATH", "")
)


def docker(*args, capture=True):
    return subprocess.run(
        ["docker", *args],
        env=ENV,
        text=True,
        capture_output=capture,
    )


def desired():
    """Return (memory_mib, services_csv_or_None, reason)."""
    try:
        with open(RESOURCES, encoding="utf-8") as f:
            doc = json.load(f)
    except FileNotFoundError:
        return DEFAULT_MEM_MIB, None, "defaults (no resources.json)"
    except Exception as exc:
        return DEFAULT_MEM_MIB, None, f"defaults (could not read resources.json: {exc})"

    services = doc.get("services") or {}
    enabled = []
    for key, value in services.items():
        if not isinstance(value, dict) or not key.startswith("aws:"):
            continue
        if value.get("enabled"):
            mib = int(value.get("mib") or 0)
            if mib > 0:
                enabled.append((key.split(":", 1)[1], mib))
    if not enabled:
        return DEFAULT_MEM_MIB, None, "defaults (no AWS services enabled in resources.json)"
    enabled.sort(key=lambda item: item[0])
    memory_mib = max(64, sum(mib for _, mib in enabled))
    return memory_mib, ",".join(name for name, _ in enabled), "resources.json"


def inspect_container():
    r = docker("inspect", NAME)
    if r.returncode != 0:
        return None
    try:
        arr = json.loads(r.stdout)
    except Exception:
        return None
    return arr[0] if arr else None


def container_facts(container):
    host = container.get("HostConfig") or {}
    cfg = container.get("Config") or {}
    state = container.get("State") or {}
    env = {}
    for item in cfg.get("Env") or []:
        if "=" in item:
            k, v = item.split("=", 1)
            env[k] = v
    has_volume = any(
        mount.get("Name") == "localstack_data"
        or mount.get("Destination") == "/var/lib/localstack"
        for mount in (container.get("Mounts") or [])
    )
    return {
        "running": bool(state.get("Running")),
        "memory": int(host.get("Memory") or 0),
        "services": env.get("SERVICES", ""),
        "image": cfg.get("Image") or "",
        "has_volume": has_volume,
    }


def run_container(memory_mib, services):
    args = [
        "run", "-d", "--name", NAME, "--restart", "unless-stopped",
        "--memory", f"{memory_mib}m",
        "-p", "127.0.0.1:4566:4566",
        "-p", "127.0.0.1:4510-4559:4510-4559",
        "-e", "PERSISTENCE=1", "-e", "DEBUG=0",
    ]
    if services:
        args += ["-e", f"SERVICES={services}"]
    args += [
        "-v", "localstack_data:/var/lib/localstack",
        "-v", "/var/run/docker.sock:/var/run/docker.sock",
        IMAGE,
    ]
    r = docker(*args)
    if r.returncode != 0:
        print((r.stderr or r.stdout).strip() or "docker run failed", file=sys.stderr)
        return False
    return True


def health_ok(timeout=60):
    deadline = time.time() + timeout
    while time.time() < deadline:
        r = subprocess.run(
            ["/usr/bin/curl", "-fsS", "--max-time", "1", "http://127.0.0.1:4566/_localstack/health"],
            env=ENV,
            text=True,
            capture_output=True,
        )
        if r.returncode == 0:
            return True
        time.sleep(0.5)
    return False


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "ensure"
    if mode not in ("ensure", "restart"):
        print("Usage: localstack-run.py ensure|restart", file=sys.stderr)
        return 2

    memory_mib, services, source = desired()
    desired_bytes = memory_mib * 1024 * 1024
    container = inspect_container()

    if container is not None:
        facts = container_facts(container)
        matches = (
            facts["memory"] == desired_bytes
            and facts["services"] == (services or "")
            and facts["image"] == IMAGE
            and facts["has_volume"]
        )
        if not matches:
            old_mem = facts["memory"] // (1024 * 1024) if facts["memory"] else 0
            print(
                f"Recreating LocalStack: memory {old_mem or 'unlimited'} -> {memory_mib} MiB, "
                f"SERVICES {'set' if services else 'unset'} ({source})"
            )
            r = docker("rm", "-f", NAME)
            if r.returncode != 0 and "No such container" not in (r.stderr or ""):
                print((r.stderr or r.stdout).strip(), file=sys.stderr)
                return 1
            container = None
        elif facts["running"] and mode == "restart":
            print("Restarting LocalStack")
            r = docker("restart", NAME)
            if r.returncode != 0:
                print((r.stderr or r.stdout).strip(), file=sys.stderr)
                return 1
            if not health_ok():
                print("LocalStack did not become ready; see: docker logs localstack", file=sys.stderr)
                return 1
            return 0
        elif not facts["running"]:
            r = docker("start", NAME)
            if r.returncode != 0:
                print((r.stderr or r.stdout).strip(), file=sys.stderr)
                return 1

    if container is None:
        print(f"Creating LocalStack: memory {memory_mib} MiB ({source})")
        if not run_container(memory_mib, services):
            return 1

    if not health_ok():
        print("LocalStack did not become ready; see: docker logs localstack", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
