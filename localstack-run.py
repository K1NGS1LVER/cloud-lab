#!/usr/bin/env python3
"""Manage the LocalStack container for Cloud Lab.

Usage: localstack-run.py ensure|restart|upgrade|reinstall|set-version TAG|latest
  ensure         create/recreate/start LocalStack to match resources.json, wait until healthy
  restart        same as ensure, but restart a running container too
  upgrade        move to the newest LocalStack tag on Docker Hub (rolls back on failure)
  reinstall      pull the current image again and recreate the container (rolls back on failure)
  set-version    pull a specific tag or image and recreate the container (rolls back on failure)
  latest         print the newest LocalStack tag found on Docker Hub

LocalStack data lives in the localstack_data Docker volume, so recreating the
container preserves buckets, tables, queues and functions. The selected image
is stored in runtimes.json next to this script; memory and SERVICES come from
resources.json.
"""
import json
import os
import re
import subprocess
import sys
import time
import urllib.request

ROOT = os.path.dirname(os.path.abspath(__file__))
RESOURCES = os.path.join(ROOT, "resources.json")
RUNTIMES = os.path.join(ROOT, "runtimes.json")
NAME = "localstack"
REPO = "localstack/localstack"
DEFAULT_IMAGE = f"{REPO}:4.14.0"
DEFAULT_MEM_MIB = 2048
TAGS_URL = "https://hub.docker.com/v2/repositories/localstack/localstack/tags?page_size=100&ordering=last_updated"

HOME = os.path.expanduser("~")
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


def load_runtime_image():
    try:
        with open(RUNTIMES, encoding="utf-8") as f:
            doc = json.load(f)
        image = ((doc.get("localstack") or {}).get("image") or "").strip()
        if image:
            return image
    except Exception:
        pass
    return DEFAULT_IMAGE


def save_runtime_image(image):
    doc = {}
    try:
        with open(RUNTIMES, encoding="utf-8") as f:
            loaded = json.load(f)
        if isinstance(loaded, dict):
            doc = loaded
    except Exception:
        doc = {}
    doc.setdefault("version", 1)
    section = doc.get("localstack")
    if not isinstance(section, dict):
        section = {}
    section["image"] = image
    doc["localstack"] = section
    tmp = RUNTIMES + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(doc, f, indent=2, sort_keys=True)
        f.write("\n")
    os.replace(tmp, RUNTIMES)


def normalize_image(value):
    v = (value or "").strip()
    if not v:
        return None
    if "/" in v:
        if ":" not in v.rsplit("/", 1)[-1]:
            v += ":latest"
        return v
    if ":" in v:
        return v
    return f"{REPO}:{v}"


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
        "id": container.get("Id") or "",
        "image_id": container.get("Image") or "",
        "running": bool(state.get("Running")),
        "memory": int(host.get("Memory") or 0),
        "services": env.get("SERVICES", ""),
        "image": cfg.get("Image") or "",
        "has_volume": has_volume,
    }


def run_container(memory_mib, services, image):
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
        image,
    ]
    r = docker(*args)
    if r.returncode != 0:
        print((r.stderr or r.stdout).strip() or "docker run failed", file=sys.stderr)
        return False
    return True


def remove_container():
    r = docker("rm", "-f", NAME)
    if r.returncode != 0 and "No such container" not in (r.stderr or ""):
        print((r.stderr or r.stdout).strip(), file=sys.stderr)
        return False
    return True


def tail_logs(lines=40):
    r = docker("logs", "--tail", str(lines), NAME)
    text = ((r.stdout or "") + (r.stderr or "")).strip()
    return text[-4000:]


def health_ok(timeout=45):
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
        ins = docker("inspect", "-f", "{{.State.Status}}", NAME)
        if ins.returncode == 0 and ins.stdout.strip() in ("exited", "dead", "restarting"):
            return False
        time.sleep(0.5)
    return False


def pull_image(image):
    print(f"Pulling {image}...", flush=True)
    r = subprocess.run(["docker", "pull", image], env=ENV, text=True, capture_output=True)
    if r.returncode != 0:
        print((r.stderr or r.stdout).strip() or f"Could not pull {image}", file=sys.stderr)
        return False
    return True


def rollback(old_facts, memory_mib):
    if not old_facts:
        return False
    old_mem = old_facts.get("memory_mib") or memory_mib
    old_services = old_facts.get("services") or None
    refs = []
    for ref in (old_facts.get("image"), old_facts.get("image_id")):
        if ref and ref not in refs:
            refs.append(ref)
    if not refs:
        return False
    print(f"Rolling back LocalStack to previous image {old_facts.get('image') or refs[0]}...", flush=True)
    for ref in refs:
        remove_container()
        if not run_container(old_mem, old_services, ref):
            continue
        if health_ok():
            return ref
        logs = tail_logs(40)
        if logs:
            print("--- rollback logs ---\n" + logs, file=sys.stderr)
    return None


def change_version(raw, reinstall=False):
    memory_mib, services, _source = desired()
    container = inspect_container()
    old_facts = None
    if container is not None:
        facts = container_facts(container)
        old_facts = {
            "image": facts["image"],
            "image_id": facts["image_id"],
            "services": facts["services"],
            "memory_mib": max(64, facts["memory"] // (1024 * 1024)) if facts["memory"] else memory_mib,
        }
        if reinstall and not (raw or "").strip():
            raw = facts["image"] or load_runtime_image()
    if reinstall and not (raw or "").strip():
        raw = load_runtime_image()

    target = normalize_image(raw)
    if not target:
        print("A version tag or image reference is required.", file=sys.stderr)
        return 2

    if not pull_image(target):
        return 1
    if not remove_container():
        return 1

    print(f"Starting LocalStack with {target} ({memory_mib} MiB)...", flush=True)
    if run_container(memory_mib, services, target) and health_ok():
        save_runtime_image(target)
        print(f"LocalStack is running {target}.")
        return 0

    logs = tail_logs(40)
    print(f"LocalStack did not become healthy with {target}.", file=sys.stderr)
    if logs:
        print("--- localstack logs ---\n" + logs, file=sys.stderr)
    rolled_back_to = rollback(old_facts, memory_mib)
    if rolled_back_to:
        if old_facts and rolled_back_to != old_facts.get("image"):
            save_runtime_image(rolled_back_to)
        print("Rolled back to the previous LocalStack image.", file=sys.stderr)
    elif old_facts is not None:
        print("Rollback failed; LocalStack is not running.", file=sys.stderr)
    return 1


def fetch_latest_tag(timeout=15):
    request = urllib.request.Request(TAGS_URL, headers={"User-Agent": "cloud-lab/1.0", "Accept": "application/json"})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        data = json.load(response)
    tags = [t.get("name", "") for t in data.get("results", []) if isinstance(t, dict)]
    skip = re.compile(r"-(arm64|amd64|arm|dev|ci)$|^(dev|ci|dev-arm64|dev-amd64|latest|stable)$")
    for name in tags:
        if skip.search(name):
            continue
        if re.match(r"^v?\d+\.\d+", name):
            return name
    for name in tags:
        if name and not skip.search(name):
            return name
    return "latest"


def upgrade():
    memory_mib, services, _source = desired()
    container = inspect_container()
    current_image = container_facts(container)["image"] if container is not None else load_runtime_image()
    current_tag = current_image.rsplit(":", 1)[-1] if ":" in current_image else current_image
    try:
        latest = fetch_latest_tag()
    except Exception as exc:
        print(f"Could not check Docker Hub for the latest LocalStack tag: {exc}", file=sys.stderr)
        return 1
    print(f"Latest LocalStack tag: {latest} (current: {current_tag})", flush=True)
    if latest == current_tag:
        print("LocalStack is already on the latest tag.")
        return 0
    return change_version(latest)


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "ensure"
    if mode == "latest":
        try:
            print(fetch_latest_tag())
            return 0
        except Exception as exc:
            print(f"Could not check Docker Hub: {exc}", file=sys.stderr)
            return 1
    if mode == "set-version":
        if len(sys.argv) < 3:
            print("Usage: localstack-run.py set-version TAG", file=sys.stderr)
            return 2
        return change_version(sys.argv[2])
    if mode == "reinstall":
        return change_version("", reinstall=True)
    if mode == "upgrade":
        return upgrade()
    if mode not in ("ensure", "restart"):
        print("Usage: localstack-run.py ensure|restart|upgrade|reinstall|set-version TAG|latest", file=sys.stderr)
        return 2

    image = load_runtime_image()
    memory_mib, services, source = desired()
    desired_bytes = memory_mib * 1024 * 1024
    container = inspect_container()

    if container is not None:
        facts = container_facts(container)
        matches = (
            facts["memory"] == desired_bytes
            and facts["services"] == (services or "")
            and facts["image"] == image
            and facts["has_volume"]
        )
        if not matches:
            old_mem = facts["memory"] // (1024 * 1024) if facts["memory"] else 0
            print(
                f"Recreating LocalStack: memory {old_mem or 'unlimited'} -> {memory_mib} MiB, "
                f"image {facts['image']} -> {image}, SERVICES {'set' if services else 'unset'} ({source})"
            )
            if not remove_container():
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
        print(f"Creating LocalStack: memory {memory_mib} MiB, image {image} ({source})")
        if not run_container(memory_mib, services, image):
            return 1

    if not health_ok():
        print("LocalStack did not become ready; see: docker logs localstack", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
