#!/usr/bin/env python3
"""Manage Floci emulator containers for Cloud Lab.

Usage: floci-run.py <aws|gcp> <command> [args]
  ensure         create/recreate/start Floci to match resources.json, wait until healthy
  restart        same as ensure, but restart a running container too
  stop           stop the container (data volume is kept)
  reset          remove the container and its data volume
  upgrade        move to the newest stable tag on Docker Hub (rolls back on failure)
  reinstall      pull the current image again and recreate the container (rolls back on failure)
  set-version    pull a specific tag or image and recreate the container (rolls back on failure)
  latest         print the newest stable tag found on Docker Hub

Floci AWS (floci/floci) and Floci GCP (floci/floci-gcp) each run as one container:
  AWS -> floci-aws on 127.0.0.1:4566, volume floci_aws_data
  GCP -> floci-gcp on 127.0.0.1:4588, volume floci_gcp_data
Selected images and the active provider per cloud live in providers.json.
Memory and per-service enabled switches come from resources.json.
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
PROVIDERS = os.path.join(ROOT, "providers.json")

HOME = os.path.expanduser("~")
ENV = os.environ.copy()
ENV["PATH"] = (
    os.path.join(HOME, ".local", "bin")
    + ":/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:"
    + ENV.get("PATH", "")
)

CLOUDS = {
    "aws": {
        "label": "Floci",
        "container": "floci-aws",
        "repo": "floci/floci",
        "default_image": "floci/floci:2.7.0",
        "image_key": "flociAwsImage",
        "port": 4566,
        "volume": "floci_aws_data",
        "default_mem": 2048,
        "env_prefix": "FLOCI",
    },
    "gcp": {
        "label": "Floci GCP",
        "container": "floci-gcp",
        "repo": "floci/floci-gcp",
        "default_image": "floci/floci-gcp:0.16.0",
        "image_key": "flociGcpImage",
        "port": 4588,
        "volume": "floci_gcp_data",
        "default_mem": 4096,
        "env_prefix": "FLOCI_GCP",
    },
}

AWS_ENV_MAP = {
    "s3": "S3", "dynamodb": "DYNAMODB", "sqs": "SQS", "sns": "SNS", "lambda": "LAMBDA",
    "iam": "IAM", "ec2": "EC2", "cloudformation": "CLOUDFORMATION", "kms": "KMS",
    "secretsmanager": "SECRETSMANAGER", "logs": "CLOUDWATCHLOGS", "events": "EVENTBRIDGE",
    "scheduler": "SCHEDULER", "kinesis": "KINESIS", "firehose": "FIREHOSE",
    "opensearch": "OPENSEARCH", "redshift": "REDSHIFT", "stepfunctions": "STEPFUNCTIONS",
    "ssm": "SSM", "ses": "SES", "acm": "ACM", "apigateway": "APIGATEWAY",
    "route53": "ROUTE53", "swf": "SWF", "transcribe": "TRANSCRIBE",
    "cloudwatch": "CLOUDWATCHMETRICS", "sts": "STS",
}

GCP_ENV_MAP = {
    "gcs": "GCS", "pubsub": "PUBSUB", "firestore": "FIRESTORE", "bigtable": "BIGTABLE",
    "bigquery": "BIGQUERY", "cloudsql": "CLOUDSQL", "cloudfunctions": "CLOUDFUNCTIONS",
    "logging": "LOGGING", "monitoring": "MONITORING", "cloudtasks": "CLOUDTASKS",
    "cloudscheduler": "SCHEDULER", "kms": "KMS", "secretmanager": "SECRETMANAGER",
    "cloudiam": "IAM", "cloudresourcemanager": "RESOURCEMANAGER",
    "serviceusage": "SERVICEUSAGE", "cloudbilling": "CLOUDBILLING",
}


def cloud_cfg(cloud):
    if cloud not in CLOUDS:
        print("Unknown cloud; expected aws or gcp.", file=sys.stderr)
        sys.exit(2)
    return CLOUDS[cloud]


def docker(*args, capture=True):
    return subprocess.run(["docker", *args], env=ENV, text=True, capture_output=capture)


def load_providers():
    try:
        with open(PROVIDERS, encoding="utf-8") as f:
            doc = json.load(f)
        return doc if isinstance(doc, dict) else {}
    except Exception:
        return {}


def save_providers(doc):
    tmp = PROVIDERS + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(doc, f, indent=2, sort_keys=True)
        f.write("\n")
    os.replace(tmp, PROVIDERS)


def load_image(cloud):
    cfg = cloud_cfg(cloud)
    doc = load_providers()
    image = (doc.get(cfg["image_key"]) or "").strip()
    return image or cfg["default_image"]


def save_image(cloud, image):
    cfg = cloud_cfg(cloud)
    doc = load_providers()
    doc.setdefault("gcp", "floci-gcp")
    doc.setdefault("aws", "floci")
    doc[cfg["image_key"]] = image
    save_providers(doc)


def desired(cloud):
    cfg = cloud_cfg(cloud)
    env_map = AWS_ENV_MAP if cloud == "aws" else GCP_ENV_MAP
    env = {
        f"{cfg['env_prefix']}_STORAGE_MODE": "hybrid",
        f"{cfg['env_prefix']}_STORAGE_PERSISTENT_PATH": "/app/data",
        f"{cfg['env_prefix']}_BASE_URL": f"http://localhost:{cfg['port']}",
    }
    if cloud == "aws":
        env["FLOCI_REQUEST_LOG_ENABLED"] = "true"
        env["FLOCI_REQUEST_LOG_FILE"] = "/app/data/floci-requests.jsonl"
        env["FLOCI_SERVICES_UI_ENABLED"] = "false"
    try:
        with open(RESOURCES, encoding="utf-8") as f:
            doc = json.load(f)
    except FileNotFoundError:
        return cfg["default_mem"], env, "defaults (no resources.json)"
    except Exception as exc:
        return cfg["default_mem"], env, f"defaults (could not read resources.json: {exc})"

    services = doc.get("services") or {}
    enabled = []
    disabled = []
    for key, value in services.items():
        if not isinstance(value, dict) or not key.startswith(cloud + ":"):
            continue
        sid = key.split(":", 1)[1]
        if not value.get("enabled"):
            disabled.append(sid)
            continue
        mib = int(value.get("mib") or 0)
        if mib > 0:
            enabled.append((sid, mib))
    if not enabled:
        return cfg["default_mem"], env, f"defaults (no {cloud.upper()} services enabled in resources.json)"
    enabled.sort(key=lambda item: item[0])
    memory_mib = max(64, sum(mib for _, mib in enabled))
    for sid in disabled:
        env_name = env_map.get(sid)
        if env_name:
            env[f"{cfg['env_prefix']}_SERVICES_{env_name}_ENABLED"] = "false"
    return memory_mib, env, "resources.json"


def inspect_container(cloud):
    name = cloud_cfg(cloud)["container"]
    r = docker("inspect", name)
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
    managed_env = {
        k: v for k, v in env.items()
        if k.startswith("FLOCI_") and k not in ("FLOCI_VERSION", "FLOCI_GCP_VERSION")
    }
    return {
        "id": container.get("Id") or "",
        "image_id": container.get("Image") or "",
        "running": bool(state.get("Running")),
        "memory": int(host.get("Memory") or 0),
        "image": cfg.get("Image") or "",
        "managed_env": managed_env,
        "mounts": [m.get("Name") or m.get("Source") or "" for m in (container.get("Mounts") or [])],
    }


def run_container(cloud, memory_mib, env, image):
    cfg = cloud_cfg(cloud)
    args = [
        "run", "-d", "--name", cfg["container"], "--restart", "unless-stopped",
        "--memory", f"{memory_mib}m",
        "-p", f"127.0.0.1:{cfg['port']}:{cfg['port']}",
        "-v", "/var/run/docker.sock:/var/run/docker.sock",
        "-v", f"{cfg['volume']}:/app/data",
    ]
    for key, value in sorted(env.items()):
        args += ["-e", f"{key}={value}"]
    args.append(image)
    r = docker(*args)
    if r.returncode != 0:
        print((r.stderr or r.stdout).strip() or "docker run failed", file=sys.stderr)
        return False
    return True


def remove_container(cloud):
    name = cloud_cfg(cloud)["container"]
    r = docker("rm", "-f", name)
    if r.returncode != 0 and "No such container" not in (r.stderr or ""):
        print((r.stderr or r.stdout).strip(), file=sys.stderr)
        return False
    return True


def tail_logs(cloud, lines=40):
    name = cloud_cfg(cloud)["container"]
    r = docker("logs", "--tail", str(lines), name)
    text = ((r.stdout or "") + (r.stderr or "")).strip()
    return text[-4000:]


def health_ok(cloud, timeout=45):
    cfg = cloud_cfg(cloud)
    url = f"http://127.0.0.1:{cfg['port']}/_floci/health"
    name = cfg["container"]
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(url, timeout=1.5) as response:
                payload = json.loads(response.read().decode("utf-8"))
                if payload.get("status") == "UP":
                    return True
        except Exception:
            pass
        ins = docker("inspect", "-f", "{{.State.Status}}", name)
        if ins.returncode == 0 and ins.stdout.strip() in ("exited", "dead", "restarting"):
            return False
        time.sleep(0.25)
    return False


def pull_image(image):
    print(f"Pulling {image}...", flush=True)
    r = subprocess.run(["docker", "pull", image], env=ENV, text=True, capture_output=True)
    if r.returncode != 0:
        print((r.stderr or r.stdout).strip() or f"Could not pull {image}", file=sys.stderr)
        return False
    return True


def normalize_image(cloud, value):
    cfg = cloud_cfg(cloud)
    v = (value or "").strip()
    if not v or any(ch.isspace() for ch in v):
        return None
    if "/" in v:
        if ":" not in v.rsplit("/", 1)[-1]:
            v += ":latest"
        return v
    if ":" in v:
        return v
    return f"{cfg['repo']}:{v}"


def rollback(cloud, old_facts):
    if not old_facts:
        return False
    refs = []
    for ref in (old_facts.get("image"), old_facts.get("image_id")):
        if ref and ref not in refs:
            refs.append(ref)
    if not refs:
        return False
    label = cloud_cfg(cloud)["label"]
    print(f"Rolling back {label} to previous image {old_facts.get('image') or refs[0]}...", flush=True)
    for ref in refs:
        remove_container(cloud)
        if not run_container(cloud, old_facts["memory_mib"], old_facts["managed_env"], ref):
            continue
        if health_ok(cloud):
            return ref
        logs = tail_logs(cloud, 40)
        if logs:
            print("--- rollback logs ---\n" + logs, file=sys.stderr)
    return None


def change_version(cloud, raw, reinstall=False):
    cfg = cloud_cfg(cloud)
    label = cfg["label"]
    memory_mib, env, _source = desired(cloud)
    container = inspect_container(cloud)
    old_facts = None
    if container is not None:
        facts = container_facts(container)
        old_facts = {
            "image": facts["image"],
            "image_id": facts["image_id"],
            "memory_mib": max(64, facts["memory"] // (1024 * 1024)) if facts["memory"] else memory_mib,
            "managed_env": facts["managed_env"] or env,
        }
        if reinstall and not (raw or "").strip():
            raw = facts["image"] or load_image(cloud)
    if reinstall and not (raw or "").strip():
        raw = load_image(cloud)

    target = normalize_image(cloud, raw)
    if not target:
        print("A version tag or image reference is required.", file=sys.stderr)
        return 2

    if not pull_image(target):
        return 1
    if not remove_container(cloud):
        return 1

    print(f"Starting {label} with {target} ({memory_mib} MiB)...", flush=True)
    if run_container(cloud, memory_mib, env, target) and health_ok(cloud):
        save_image(cloud, target)
        print(f"{label} is running {target}.")
        return 0

    logs = tail_logs(cloud, 40)
    print(f"{label} did not become healthy with {target}.", file=sys.stderr)
    if logs:
        print(f"--- {label} logs ---\n" + logs, file=sys.stderr)
    restored = rollback(cloud, old_facts)
    if restored:
        if old_facts and restored != old_facts.get("image"):
            save_image(cloud, old_facts.get("image") or restored)
        print(f"Rolled back {label} to the previous image.", file=sys.stderr)
    elif old_facts is not None:
        print(f"Rollback failed; {label} is not running.", file=sys.stderr)
    return 1


def fetch_latest_tag(cloud, timeout=15):
    cfg = cloud_cfg(cloud)
    url = (
        f"https://hub.docker.com/v2/repositories/{cfg['repo']}/tags"
        "?page_size=100&ordering=last_updated"
    )
    request = urllib.request.Request(url, headers={"User-Agent": "cloud-lab/1.0", "Accept": "application/json"})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        data = json.load(response)
    tags = [t.get("name", "") for t in data.get("results", []) if isinstance(t, dict)]
    for name in tags:
        if re.match(r"^v?\d+\.\d+\.\d+$", name):
            return name
    for name in tags:
        if re.match(r"^v?\d+\.\d+", name) and not any(s in name for s in ("nightly", "compat", "baseline")):
            return name
    raise RuntimeError(f"No stable tag found for {cfg['repo']}")


def upgrade(cloud):
    cfg = cloud_cfg(cloud)
    label = cfg["label"]
    container = inspect_container(cloud)
    current_image = container_facts(container)["image"] if container is not None else load_image(cloud)
    current_tag = current_image.rsplit(":", 1)[-1] if ":" in current_image else current_image
    try:
        latest = fetch_latest_tag(cloud)
    except Exception as exc:
        print(f"Could not check Docker Hub for the latest {label} tag: {exc}", file=sys.stderr)
        return 1
    print(f"Latest {label} tag: {latest} (current: {current_tag})", flush=True)
    if latest == current_tag:
        print(f"{label} is already on the latest tag.")
        return 0
    return change_version(cloud, latest)


def ensure(cloud, restart=False):
    cfg = cloud_cfg(cloud)
    label = cfg["label"]
    image = load_image(cloud)
    memory_mib, env, source = desired(cloud)
    desired_bytes = memory_mib * 1024 * 1024
    container = inspect_container(cloud)

    if container is not None:
        facts = container_facts(container)
        matches = (
            facts["memory"] == desired_bytes
            and facts["image"] == image
            and facts["managed_env"] == env
            and cfg["volume"] in facts["mounts"]
        )
        if not matches:
            old_mem = facts["memory"] // (1024 * 1024) if facts["memory"] else 0
            print(
                f"Recreating {label}: memory {old_mem or 'unlimited'} -> {memory_mib} MiB, "
                f"image {facts['image']} -> {image} ({source})"
            )
            if not remove_container(cloud):
                return 1
            container = None
        elif facts["running"] and restart:
            print(f"Restarting {label}")
            r = docker("restart", cfg["container"])
            if r.returncode != 0:
                print((r.stderr or r.stdout).strip(), file=sys.stderr)
                return 1
            if not health_ok(cloud):
                print(f"{label} did not become ready; see: docker logs {cfg['container']}", file=sys.stderr)
                return 1
            return 0
        elif not facts["running"]:
            r = docker("start", cfg["container"])
            if r.returncode != 0:
                print((r.stderr or r.stdout).strip(), file=sys.stderr)
                return 1

    if container is None:
        print(f"Creating {label}: memory {memory_mib} MiB, image {image} ({source})")
        if not run_container(cloud, memory_mib, env, image):
            return 1

    if not health_ok(cloud):
        print(f"{label} did not become ready; see: docker logs {cfg['container']}", file=sys.stderr)
        return 1
    return 0


def stop(cloud):
    cfg = cloud_cfg(cloud)
    r = docker("stop", cfg["container"])
    if r.returncode != 0 and "No such container" not in (r.stderr or ""):
        print((r.stderr or r.stdout).strip(), file=sys.stderr)
        return 1
    if r.returncode == 0:
        print(f"{cfg['label']} stopped.")
    return 0


def reset(cloud):
    cfg = cloud_cfg(cloud)
    remove_container(cloud)
    listed = docker("ps", "-a", "--format", "{{.ID}} {{.Names}}")
    if listed.returncode == 0:
        prefix = cfg["container"] + "-"
        for line in listed.stdout.splitlines():
            parts = line.strip().split(None, 1)
            if len(parts) == 2 and parts[1].startswith(prefix):
                docker("rm", "-f", parts[0])
    r = docker("volume", "rm", cfg["volume"])
    if r.returncode != 0 and "no such volume" not in (r.stderr or "").lower():
        print((r.stderr or r.stdout).strip(), file=sys.stderr)
        return 1
    print(f"{cfg['label']} container, sidecars, and data volume removed.")
    return 0


def main():
    if len(sys.argv) < 3:
        print("Usage: floci-run.py <aws|gcp> ensure|restart|stop|reset|upgrade|reinstall|set-version TAG|latest", file=sys.stderr)
        return 2
    cloud = sys.argv[1]
    mode = sys.argv[2]
    cloud_cfg(cloud)
    if mode == "latest":
        try:
            print(fetch_latest_tag(cloud))
            return 0
        except Exception as exc:
            print(f"Could not check Docker Hub: {exc}", file=sys.stderr)
            return 1
    if mode == "set-version":
        if len(sys.argv) < 4:
            print("Usage: floci-run.py <aws|gcp> set-version TAG", file=sys.stderr)
            return 2
        return change_version(cloud, sys.argv[3])
    if mode == "reinstall":
        return change_version(cloud, "", reinstall=True)
    if mode == "upgrade":
        return upgrade(cloud)
    if mode == "ensure":
        return ensure(cloud, restart=False)
    if mode == "restart":
        return ensure(cloud, restart=True)
    if mode == "stop":
        return stop(cloud)
    if mode == "reset":
        return reset(cloud)
    print("Unknown command.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
