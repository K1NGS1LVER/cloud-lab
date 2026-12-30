# Cloud Lab

[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B%20(arm64)-lightgrey)](#requirements-and-dependencies)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange?logo=swift&logoColor=white)](#requirements-and-dependencies)
[![UI](https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-blue)](#architecture)
[![Electron](https://img.shields.io/badge/Electron-none-success)](#architecture)
[![GCP](https://img.shields.io/badge/GCP-Floci%20GCP%20%2F%20LocalCloud-4285F4?logo=googlecloud&logoColor=white)](#what-it-runs)
[![AWS](https://img.shields.io/badge/AWS-Floci%20%2F%20LocalStack-FF9900?logo=amazonaws&logoColor=white)](#what-it-runs)
[![Floci](https://img.shields.io/badge/Floci-MIT%20%C2%B7%20no%20auth%20token-success)](https://github.com/floci-io/floci)
[![Docker](https://img.shields.io/badge/Docker-Colima-2496ED?logo=docker&logoColor=white)](#requirements-and-dependencies)

A native macOS control room for a local AWS + GCP lab - no cloud accounts, no auth tokens, no billing.
Cloud Lab makes **[Floci](https://github.com/floci-io/floci)** its primary runtime: `floci/floci` for AWS
(139 services on `:4566`) and `floci/floci-gcp` for GCP (28 services on `:4588`), both MIT-licensed with no
account or token required. Both run as Docker containers inside a Colima VM, and Cloud Lab supplies the unified
UI that the Floci emulators do not ship themselves.

The previous runtimes remain built in as selectable fallbacks: [LocalCloud](https://local.cloud/docs/)
(23 GCP services, including Spanner/Bigtable/Memorystore) and [LocalStack](https://docs.localstack.cloud/)
Community (35 AWS services). Switch providers per cloud from the runtime selector on each card (it shows the
current provider, e.g. **Floci GCP ▾**), the card's `⋯` menu, the Manage sheet, the menu bar, or with `./emu switch`.

It gives you live status, provider switching, start/stop/restart controls, health checks, logs, per-service
memory budgets, a recent-activity feed, project links, Vim-style keyboard navigation, and upgrade/reinstall/version
management for each runtime - all without Electron.

![Cloud Lab main window](docs/cloudlab-main.png)

## Table of contents

- [What it runs](#what-it-runs)
- [Features](#features)
- [Screenshots](#screenshots)
- [Requirements and dependencies](#requirements-and-dependencies)
- [Installation](#installation)
- [Quick start](#quick-start)
- [Python SDKs and drop-in compatibility](#python-sdks-and-drop-in-compatibility)
- [Using Cloud Lab](#using-cloud-lab)
  - [Main window](#main-window)
  - [Theme](#theme)
  - [Resource allocation (secondary)](#resource-allocation-secondary)
  - [Runtime management (tertiary)](#runtime-management-tertiary)
  - [Recent activity](#recent-activity)
  - [Project links](#project-links)
  - [Keyboard shortcuts](#keyboard-shortcuts)
- [CLI helpers](#cli-helpers)
- [Local endpoints and ports](#local-endpoints-and-ports)
- [Data, config, and generated files](#data-config-and-generated-files)
- [Upgrade safety and compatibility](#upgrade-safety-and-compatibility)
- [Troubleshooting](#troubleshooting)
- [Architecture](#architecture)
- [Project structure](#project-structure)
- [Limitations](#limitations)
- [Contributing](#contributing)
- [License](#license)

## What it runs

Cloud Lab has two runtimes per cloud: **Floci is primary** (MIT, no account or auth token) and LocalCloud/LocalStack are fallbacks.

| Role | Cloud / runtime | Image | Services | Local endpoint |
| --- | --- | --- | --- | --- |
| **Primary** | **GCP - Floci GCP** | `floci/floci-gcp:0.16.0` | 28 GCP services: Cloud Storage, Pub/Sub, Firestore, Datastore, BigQuery, Cloud SQL, Cloud Run, GKE, Cloud Functions, Cloud Tasks, Cloud Scheduler, Secret Manager, Cloud KMS, IAM, IAM Credentials, STS, Cloud Logging, Cloud Monitoring, Cloud DNS, Eventarc, Managed Kafka, Compute Engine control plane, Firebase Auth, Resource Manager, Service Usage, Cloud Billing, Billing Budgets, Cloud FTP, Bigtable (partial) | `http://127.0.0.1:4588` (single port for gRPC + REST) |
| **Primary** | **AWS - Floci** | `floci/floci:2.7.0` | 139 AWS services including S3, DynamoDB, SQS, SNS, Lambda, IAM, EC2, ECS, EKS, ECR, RDS, ElastiCache, API Gateway (REST + v2), Cognito, CloudFormation, EventBridge, KMS, Secrets Manager, SSM, CloudFront, Step Functions, Athena, Glue, Bedrock, OpenSearch, Redshift, MSK, and more | `http://127.0.0.1:4566` |
| **Fallback** | GCP - LocalCloud | `agentcloud/localcloud:lite` (CLI 0.1.16+) | 23 Google Cloud emulators, adding Spanner, Bigtable admin, Memorystore (Redis/Valkey), AlloyDB, Dataproc, Workflows, and Sheets alongside GCS/PubSub/Firestore/BigQuery/etc | `http://127.0.0.1:5380` (console + gateway) |
| **Fallback** | AWS - LocalStack | `localstack/localstack:4.14.0` | 35 AWS services: S3, DynamoDB, SQS, SNS, Lambda, IAM, EC2, CloudFormation, KMS, Secrets Manager, CloudWatch, Logs, EventBridge, Kinesis, OpenSearch, Redshift, Step Functions, and more | `http://127.0.0.1:4566` (not simultaneous with Floci) |

Floci is a **family** of per-cloud emulators rather than one all-in-one container: `floci/floci` (AWS, `:4566`),
`floci/floci-gcp` (GCP, `:4588`), plus separate Azure and OCI emulators outside this app. Cloud Lab presents them as
one AWS card and one GCP card. Both active runtimes are Docker containers inside a single Colima VM; only one AWS
runtime can use `:4566` at a time, so switching stops the previous AWS provider first. The GCP runtimes use different
ports, but Cloud Lab still switches between them to keep `env.sh` unambiguous and memory use predictable.

Cloud Lab drives the same containers and helpers you would use by hand (`colima`, `docker`, `floci-run.py`,
`localcloud`, `localstack-run.py`), and adds the integrated UI and request/activity view that Floci's raw containers
do not provide.

## Features

- **Live status** - Colima VM specs, Docker Engine reachability, and active-provider health: Floci GCP / LocalCloud for GCP and Floci / LocalStack for AWS, with the active provider's service count (28 / 139 on Floci, 23 / 35 on the fallbacks). Refreshes every 2.5 s silently in the background: routine checks never show spinners, disable controls, or flash the UI, and only real problems raise a banner.
- **Focused hierarchy** - one clear primary action (**Health check**), with **Stop Everything** demoted to a quiet secondary control. Card content descends in emphasis: cloud name (largest, cloud-colored) → service count/state → endpoint + budget → **Show services** disclosure (collapsed by default) → muted Stop/Restart/Logs/Reset actions. Each cloud's service chips open and close independently, keeping cards compact by default while letting you compare both service lists side by side.
- **Official Catppuccin Mocha theme + Neutral option** - default **Catppuccin Mocha** uses the official palette: deep dark surfaces (`#11111b` Crust window, `#1e1e2e` Base cards, `#313244` Surface0 borders), `#cdd6f4` Text, official **Blue `#89b4fa`** for GCP, **Peach `#fab387`** for AWS, and **Lavender `#b4befe`** for primary/focus; **Neutral · Black & White** is a fully monochrome alternative. Switch live from the header `⋯` → **Theme**, the app menu **Theme**, or the menu bar **Theme** submenu; the choice persists. No bright green status color, repeated success badges, or Recent activity gradient.
- **Floci primary, fallbacks selectable** - each cloud card's small runtime selector shows the active provider (e.g. `Floci GCP ▾` / `Floci ▾`): Floci GCP + Floci are primary, while LocalCloud + LocalStack are secondary fallbacks. Switch from the selector, the card's `⋯` menu (**Switch to LocalCloud (fallback)** / **Switch to LocalStack (fallback)**), the Manage sheet, the menu bar **GCP runtime / AWS runtime** submenus, or `./emu switch`. Switching stops the old runtime, starts the selected one, preserves its data volume, and updates `providers.json` so `env.sh` follows. The switch control stays deliberately low-emphasis and is not competing with the primary action.
- **One-click controls** - Start/Stop Everything, Colima start/stop, and per-cloud Start / Stop / Restart / Logs / Reset. LocalCloud's Console button appears only while LocalCloud is the active GCP runtime; Cloud Lab itself is the UI for both Floci emulators.
- **Health check** - provider-aware real end-to-end requests: on Floci GCP, Cloud Storage, Pub/Sub, Secret Manager, and BigQuery; on LocalCloud, Cloud Storage, Pub/Sub, Spanner, and BigQuery; on either AWS runtime, STS, S3, DynamoDB, and SQS. Produces a PASS/FAIL/SKIP report you can copy.
- **Diagnostics** - failed actions open a logs sheet with the exact command, exit code/timeout, and stdout/stderr; crashed or stuck containers, OOM kills and Docker outages raise a problem banner and auto-open the relevant logs.
- **Reset data** - per-cloud data reset with a Vim-navigable confirmation overlay (Floci: removes the container, any Floci-spawned sidecars, and the `floci_*_data` volume; LocalCloud: `localcloud reset --local-only`; LocalStack: removes container + `localstack_data` volume).
- **Resource allocation (secondary)** - a searchable sheet for 58 service budgets with enable switches, RAM sliders, Min / Default / Max values, a live budget bar capped at 60% of host RAM and Colima VM memory, and three presets: **Minimal**, **Standard**, **Maximize** (fills the cap without ever exceeding it or per-service maximums). On Floci, the enabled cloud sum becomes the container memory limit and disabled matching services are passed as `FLOCI_*_SERVICES_<NAME>_ENABLED=false`.
- **Runtime management (tertiary)** - a `⋯` menu on each cloud card for Check for updates, Upgrade to latest, Reinstall current image, Change version / pin a tag, and **Switch runtime** - with Docker Hub resolution, health verification, and automatic rollback on failure. Works for Floci images and the LocalCloud/LocalStack fallbacks.
- **Recent activity** - a flat card styled like every other card at the bottom of the main window shows the latest operations on each active runtime - for example `S3 · GetBucketWebsite 404`, `S3 · PutObject 200`, `GCS · UploadObject 200`, `Pub/Sub · Publish` - with status and relative time. It refreshes silently with the rest of the app.
- **Project links** - a **Projects** strip and a Vim-navigable manager sheet (`p` or `⇧⌘P`) for saving local app URLs such as `http://localhost:8501` and marking each as connected to GCP, AWS, or both. Saved links open straight from the main window.
- **Keyboard-first** - Vim motions (`j`/`k`/`h`/`l`, `gg`/`G`, `/` search, `?` help) and full keyboard operation of Resource allocation, runtime management, logs, reset confirmation, and Project links popups.
- **Findable launcher** - `./app/install-app.sh` builds and installs **Cloud Lab.app** into `/Applications` (or `~/Applications` when `/Applications` is not writable), registers it with LaunchServices and Spotlight (`lsregister` + `mdimport`), and installs a `cloudlab` command. Reopen from Spotlight/Launchpad/Finder as **Cloud Lab**, by running `cloudlab` in Terminal, or by clicking the menu bar cloud icon if the app is still running with its window closed. `./app/build-app.sh` alone only builds the repo copy `app/CloudLab.app`.
- **Menu bar extra** - cloud icon stays available when the main window is closed: status, versions, Open Cloud Lab, provider-aware Console/API info, Resource allocation, Project links, GCP/AWS runtime submenus for switching providers, the **Theme** submenu, Start/Stop Everything, Quit.
- **No Electron, no package managers** - one SwiftUI/AppKit binary compiled with `swiftc`; no Swift packages, Node, or third-party app frameworks.

## Screenshots

| Resource allocation (secondary) | Runtime management (tertiary) |
| --- | --- |
| ![Resource allocation](docs/resource-allocation.png) | ![Runtime management](docs/runtime-management.png) |

| Project links | Recent activity on Floci |
| --- | --- |
| ![Project links](docs/project-links.png) | ![Recent activity](docs/recent-activity.png) |

## Requirements and dependencies

### Runtime requirements

- **macOS 14 (Sonoma) or newer, Apple Silicon (arm64)** - the app is built for `arm64-apple-macos14.0`.
- **Xcode Command Line Tools** - provides `swiftc` to build the app.
- **[Colima](https://github.com/abhinav/colima)** and the **Docker CLI** - `brew install colima docker`.
- **Docker access to the Floci images** - `floci/floci:2.7.0` and `floci/floci-gcp:0.16.0`, pulled automatically on first start. No account, license key, or auth token is needed; Floci is MIT licensed and always free. Docker-backed Floci features (Lambda, RDS, ECS, EKS, Cloud Run, GKE, Cloud SQL, BigQuery's DuckDB sidecar) use the mounted Docker socket.
- **Optional fallback access**:
  - **[LocalCloud](https://local.cloud/docs/)** CLI 0.1.16+ at `~/.local/bin/localcloud` plus the `agentcloud/localcloud` image, if you want the LocalCloud fallback (Spanner/Bigtable/Memorystore etc).
  - Docker access to `localstack/localstack:4.14.0` if you want the LocalStack fallback.
- **macOS system runtimes** used by the helper scripts (standard library only):
  - `/usr/bin/python3` - `json`, `os`, `re`, `subprocess`, `sys`, `time`, `urllib.request`
  - `/usr/bin/ruby` - `yaml`, `open3`, `fileutils` (only needed for the LocalCloud fallback helper)

### Optional CLI tools (for using the emulators)

- **AWS CLI** (`brew install awscli`) - S3, DynamoDB, SQS, STS, etc. Works against both Floci and LocalStack on `:4566`.
- **Google Cloud SDK** (`brew install --cask google-cloud-sdk`) - `gcloud storage`, `gcloud pubsub`, `gcloud secrets` (Floci GCP and LocalCloud), plus `gcloud spanner` and `cbt` for Bigtable on the LocalCloud fallback.
- **Python SDKs** - `pip install -r requirements-sdk.txt` in a venv for the optional smoke test (see [Python SDKs and drop-in compatibility](#python-sdks-and-drop-in-compatibility)).
- `curl` - used for BigQuery REST queries and health probes.

### Build dependencies

- No Swift Package Manager dependencies, no CocoaPods, no npm.
- Frameworks linked: `SwiftUI`, `AppKit`, `Combine`.
- `app/build-app.sh` produces `app/CloudLab.app` with an ad-hoc signature.

## Installation

```bash
# 1. Clone into ~/projects/cloud_computing/cloud-lab (recommended; the app and scripts default to this location)
git clone https://github.com/K1NGS1LVER/cloud-lab.git ~/projects/cloud_computing/cloud-lab-app
cd ~/projects/cloud_computing/cloud-lab-app

# 2. Install prerequisites (if you don't have them)
brew install colima docker
brew install awscli
brew install --cask google-cloud-sdk

# Optional only if you want the LocalCloud fallback:
# install the LocalCloud CLI 0.1.16+ from https://local.cloud/docs/ (expected at ~/.local/bin/localcloud)
# mkdir -p ~/.local/share/localcloud
# cp config/localcloud.example.yaml ~/.local/share/localcloud/localcloud.yaml

# 3. Build, install to /Applications, and register with LaunchServices/Spotlight
./app/install-app.sh

# 4. Launch/reopen Cloud Lab
cloudlab                          # CLI launcher installed in ~/.local/bin and Homebrew's bin
# Or open "Cloud Lab" from Spotlight / Launchpad / Applications / Finder.
# The menu bar cloud icon reopens the main window while the app is still running.
```

> `./app/build-app.sh` alone builds only the repo copy `app/CloudLab.app`. `./app/install-app.sh` builds it,
> copies it to `/Applications/Cloud Lab.app` (or `~/Applications/Cloud Lab.app` if `/Applications` is not
> writable), registers it with LaunchServices and Spotlight, and installs the `cloudlab` launcher. Re-run
> `./app/install-app.sh` after rebuilding to refresh the installed copy. If Spotlight indexing is disabled on
> your Mac (`mdutil -s /` reports "Indexing disabled"), open Cloud Lab from Launchpad/Applications or run
> `cloudlab`; re-enable Spotlight indexing with `sudo mdutil -i on /` if you want it searchable there.

> Cloning somewhere other than `~/projects/cloud_computing/cloud-lab` is supported by the scripts (they resolve their own directory)
> and by the app when launched from the repo; you can also set `CLOUDLAB_HOME=/path/to/repo` for the app.

## Quick start

```bash
# Start Colima (if needed), Floci GCP, and Floci
~/projects/cloud_computing/cloud-lab-app/emu start

# Or use the app's "Start Everything" button / menu bar extra

# Wire your current terminal to the active providers
source ~/projects/cloud_computing/cloud-lab-app/env.sh

# Check status
~/projects/cloud_computing/cloud-lab-app/emu status

# Optional: switch a cloud to its fallback runtime (Floci remains the default)
~/projects/cloud_computing/cloud-lab-app/emu switch gcp localcloud
~/projects/cloud_computing/cloud-lab-app/emu switch aws localstack
source ~/projects/cloud_computing/cloud-lab-app/env.sh   # re-source after switching providers
```

With Floci primary, `env.sh` exports `GOOGLE_CLOUD_PROJECT=floci-local` plus the gRPC/REST
`*_EMULATOR_HOST` variables pointing at `http://127.0.0.1:4588` (and convenience aliases such as
`BIGQUERY_EMULATOR_HOST`), and points AWS at `http://127.0.0.1:4566` with dummy credentials. If you switch
GCP to the LocalCloud fallback, `env.sh` instead runs `eval "$(localcloud env)"` for `local-gcp-project`.
Open a new terminal (or re-source `env.sh`) after a provider switch, or `unset` the emulator variables to go back to normal.

## Python SDKs and drop-in compatibility

After `source ~/projects/cloud_computing/cloud-lab-app/env.sh`, most Python SDKs work unchanged against the local emulators.
A few LocalCloud services need one explicit client option because their libraries do not read a custom emulator variable.
Install the SDKs in a virtualenv and run the included smoke test:

```bash
source ~/projects/cloud_computing/cloud-lab-app/env.sh
python3 -m venv .venv-sdk && source .venv-sdk/bin/activate
pip install -r requirements-sdk.txt
python sdk-smoke-test.py          # or --gcp-only / --aws-only / --skip-lambda
```

The smoke test runs real client calls and cleans up everything it creates. It auto-detects the active providers
from `env.sh`: all **19 checks pass on Floci GCP 0.16.0 + Floci 2.7.0**, and all **22 pass when both fallbacks are
active** (LocalCloud 0.1.17 + LocalStack 4.14.0), tested with `boto3` 1.45.8 and current `google-cloud-*` releases.

| Service | Package | Setup after `source env.sh` |
| --- | --- | --- |
| GCP Cloud Storage | `google-cloud-storage` | None - `storage.Client(project=...)` uses `STORAGE_EMULATOR_HOST` (`http://127.0.0.1:4588` on Floci GCP, `:5382` on LocalCloud). |
| GCP Pub/Sub | `google-cloud-pubsub` | None - `PublisherClient()` / `SubscriberClient()` use `PUBSUB_EMULATOR_HOST`. |
| GCP Firestore | `google-cloud-firestore` | None - `firestore.Client(project=...)` uses `FIRESTORE_EMULATOR_HOST`. |
| GCP Datastore / Firebase Auth | `google-cloud-datastore` / `firebase-admin` | Floci GCP only; `DATASTORE_EMULATOR_HOST` and `FIREBASE_AUTH_EMULATOR_HOST` point at `:4588`. |
| GCP BigQuery | `google-cloud-bigquery` | Pass `AnonymousCredentials()` and `client_options={"api_endpoint": os.environ["BIGQUERY_EMULATOR_HOST"]}`. On Floci, GoogleSQL runs in a DuckDB sidecar container. |
| GCP Secret Manager, Cloud Tasks, Cloud Scheduler | corresponding `google-cloud-*` packages | Use `transport="rest"`, `credentials=AnonymousCredentials()`, and `client_options={"api_endpoint": endpoint}`, where endpoint is `http://127.0.0.1:4588` on Floci or `os.environ["LOCALCLOUD_GATEWAY"]` on LocalCloud. Default gRPC tries TLS against the plaintext endpoint and fails. |
| GCP Cloud KMS | `google-cloud-kms` | REST transport + `AnonymousCredentials` + the same endpoint works for key rings/keys/list. On Floci, crypto operations are documented with a plaintext gRPC channel (`KeyManagementServiceGrpcTransport(channel=grpc.insecure_channel("127.0.0.1:4588"))`); the smoke test lists key rings via REST. |
| GCP Spanner, Bigtable, Memorystore | `google-cloud-spanner`, `google-cloud-bigtable`, `redis` | LocalCloud fallback only. LocalCloud: plain clients (Spanner with `emulator-config`) and `redis` via `REDIS_HOST`. Floci GCP does not provide Spanner or Memorystore, and Bigtable admin `CreateInstance` returned `MethodNotImplemented` in testing. |
| AWS (Floci 139 services / LocalStack 35) | `boto3` | None - `boto3.client(...)` uses `AWS_ENDPOINT_URL=http://127.0.0.1:4566` and the dummy credentials from `env.sh`. Lambda works with the mounted Docker socket (first invoke may need warm-up). |

The non-drop-in GCP patterns look like this (set `endpoint` to `http://127.0.0.1:4588` for Floci or
`os.environ["LOCALCLOUD_GATEWAY"]` for LocalCloud):

```python
import os
from google.auth.credentials import AnonymousCredentials
from google.cloud import bigquery, secretmanager

bq = bigquery.Client(
    project=os.environ["GOOGLE_CLOUD_PROJECT"],
    credentials=AnonymousCredentials(),
    client_options={"api_endpoint": os.environ["BIGQUERY_EMULATOR_HOST"]},
)
print(list(bq.query("SELECT 1").result()))

endpoint = os.environ.get("LOCALCLOUD_GATEWAY") or os.environ["BIGQUERY_EMULATOR_HOST"]
sm = secretmanager.SecretManagerServiceClient(
    credentials=AnonymousCredentials(),
    transport="rest",
    client_options={"api_endpoint": endpoint},
)
parent = f"projects/{os.environ['GOOGLE_CLOUD_PROJECT']}"
print(list(sm.list_secrets(request={"parent": parent})))
```

For Floci KMS crypto calls (not needed for simple key-ring listing), use Floci's documented plaintext channel:

```python
import grpc
from google.cloud import kms
from google.cloud.kms_v1.services.key_management_service.transports.grpc import (
    KeyManagementServiceGrpcTransport,
)

kms_client = kms.KeyManagementServiceClient(
    transport=KeyManagementServiceGrpcTransport(channel=grpc.insecure_channel("127.0.0.1:4588"))
)
```

AWS needs no code changes beyond sourcing `env.sh` (on either Floci or LocalStack):

```python
import boto3

s3 = boto3.client("s3")  # uses AWS_ENDPOINT_URL=http://127.0.0.1:4566
print(s3.list_buckets()["Buckets"])
```

What `sdk-smoke-test.py` verifies:

- **GCP on Floci (19 checks total with AWS)** - Storage bucket/upload/download/list; BigQuery query; Pub/Sub topic + subscription, publish/pull/ack; Firestore set/get/query; Secret Manager create/version/access/delete; KMS list key rings; Cloud Tasks create/list/delete queue; Cloud Scheduler list jobs. Spanner/Bigtable/Memorystore are skipped with a clear message.
- **GCP on LocalCloud fallback (22 checks total)** - the same 8 Floci-compatible checks plus Spanner instance + database + DDL + insert + query, Bigtable instance/table/write/read, and Memorystore Redis ping/set/get.
- **AWS on either Floci or LocalStack** - STS, S3, DynamoDB, SQS, SNS, Secrets Manager, SSM Parameter Store, EC2 (`DescribeRegions`), EventBridge, CloudFormation, and Lambda (zip function create + warm-up + invoke).

### What is not a full drop-in replacement

- **Floci is two per-cloud emulators, not one all-clouds container** - Cloud Lab runs `floci/floci` (AWS) and `floci/floci-gcp` (GCP) as separate containers and gives them one UI. Floci also has separate Azure/OCI emulators that Cloud Lab does not manage.
- **Floci GCP gaps (0.16.0)** - Spanner, Memorystore (Redis/Valkey), AlloyDB, Dataproc, Workflows, and Sheets are not provided (use the LocalCloud fallback for those); Bigtable is partial (admin `CreateInstance` was not implemented); Cloud Functions and Cloud FTP are control-plane only; Compute Engine is a control plane without guest VMs; Cloud Tasks tracks tasks without dispatching them; Cloud Run, GKE, Cloud SQL, BigQuery, and Managed Kafka use Docker-backed sidecars. IAM accepts dummy/unspecified credentials by default and has opt-in but partial enforcement; there is no GCP web console and no production-grade IAM/networking/quotas/billing behavior.
- **Floci AWS gaps (2.7.0)** - 139 services are advertised, including RDS, ECS, EKS, EC2, Cognito, CloudFront, Athena, Glue, Bedrock, and SageMaker, but fidelity varies: some are metadata/control-plane emulations or stubs, Docker-backed services need Docker and may pull images, IAM enforcement is off by default, and there is no real AWS console. Cloud Lab is the UI; Floci's optional web-console sidecar is disabled in the Cloud Lab container config. Floci's request log (used for activity) stores full request/response bodies including secrets, so keep it local-only.
- **Fallback GCP gaps (LocalCloud)** - proprietary preview software; `lite` image excludes Compute Engine/Vertex AI real execution (stubs only), real GKE clusters, BigQuery ML, JavaScript UDFs, and Cloud SQL `EXTERNAL_QUERY`; IAM/networking/quotas/Console are not replicated.
- **Fallback AWS gaps (LocalStack Community 4.14.0)** - 35 services; newer LocalStack images may require an account/auth token; RDS, ECS/EKS, ECR, CloudFront, Cognito, Athena, Glue, Bedrock, and SageMaker are absent; S3 state did not survive container recreation in our testing.
- **Bottom line** - On Floci primary you can study and practice a broad set of AWS services plus 28 GCP services (including Cloud Run, GKE, Cloud SQL, BigQuery, Firestore, Pub/Sub, GCS, Secret Manager, KMS, IAM, Logging, Monitoring, Eventarc, Firebase Auth, and Datastore) without any account or auth token; switch to LocalCloud when you need Spanner, full Bigtable, or Memorystore, and to LocalStack if you specifically need its 35-service behavior. None of the emulators replaces real GCP/AWS for unsupported services, production IAM/networking, quotas, or true cloud infrastructure semantics.

## Using Cloud Lab

### Main window

- **Header** - app identity, manual refresh, and the `⋯` menu for Resource allocation, Project links, and **Theme**. There is no repeated overall-status pill or banner.
- **Primary action row** - **Health check** is the single prominent primary action. **Start Everything / Stop Everything** remains available as a muted secondary control on the right (state-aware: Start when stopped/partial, Stop when running; data is kept).
- **Cloud runtimes** - two compact, equal-header cards for GCP and AWS, each color-coded for its cloud (Catppuccin Mocha Blue for GCP, Peach for AWS). Information is deliberately incremental:
  1. **Cloud identity** at the top: cloud icon + `GCP` / `AWS` in the largest, cloud-colored card title, with provider + version underneath.
  2. **Service metric**: compact service count (`28 services ready` / `139 services available`) plus endpoint, "always free", and memory budget.
  3. **`Show services` disclosure**: collapsed by default; GCP and AWS toggle independently, so opening one never closes the other. Service chips use the cloud's color for available services.
  4. **Low-emphasis actions**: Stop, Restart, Logs, Reset, plus the tiny runtime selector pill (e.g. `Floci GCP ▾`) and `⋯` manage menu in the card header.
  - **Switching runtimes (secondary)** - click the runtime selector pill, use the card's `⋯` menu (**Switch to LocalCloud (fallback)** / **Switch to LocalStack (fallback)**), open the Manage sheet's header button, use the menu bar **GCP runtime / AWS runtime** submenus, or run `./emu switch`. Switching stops the old runtime, starts the selected one, preserves its data volume, updates `providers.json` so `env.sh` follows, and prints a banner reminding you to re-source `env.sh` in open terminals. LocalCloud adds its Console button only while it is the active GCP runtime. The switch affordance stays deliberately small and secondary.
- **Environment** - a single compact strip for Colima VM (specs, Start/Stop) and Docker Engine reachability, without duplicate status badges.
- **Projects** - saved app links as clickable pills (cloud badge colored for GCP / AWS / both, plus host URL); **Add link** / **Manage links** opens the Project links sheet.
- **Terminal** - `New terminal` opens Terminal with `env.sh` loaded; `Copy command` copies the setup line.
- **Recent activity** - the latest API requests observed on GCP and AWS, newest first, in the same flat card style as the rest of the window (no gradient); GCP uses the blue accent and AWS the peach accent.
- **Footer** - compact keyboard hint, refresh cadence, and "Local only · no billing".

### Theme

Cloud Lab ships two built-in themes in `app/Theme.swift`:

| Theme | Default | Character | GCP / AWS colors |
| --- | --- | --- | --- |
| **Catppuccin Mocha** | Yes | Official Catppuccin Mocha palette: Crust `#11111b` window, Base `#1e1e2e` cards, Surface0 `#313244` borders, Text `#cdd6f4`, Subtext0 `#a6adc8`, Overlay1 `#7f849c`, Lavender `#b4befe` primary/focus, Red `#f38ba8` alerts | Blue `#89b4fa` / Peach `#fab387` |
| **Neutral · Black & White** | No | Near-black monochrome surfaces with neutral grays and white primary actions; no hue except a desaturated alert | Light gray / mid gray |

- Switch live from the header `⋯` → **Theme**, the app menu **Theme**, or the menu bar **Theme** submenu. The choice takes effect immediately across the window and sheets and persists in `UserDefaults` under `cloudlab.theme`. A saved preference from the earlier custom muted palette (`mochaMuted`) migrates automatically to Catppuccin Mocha.
- Blue is reserved for GCP identity (icon, title, border tint, service dots, chips, resource rows) and peach for AWS; the general UI accent is Catppuccin Lavender `#b4befe` rather than bright blue, and secondary controls are neutral gray. There are no bright-green success treatments.
- The Neutral theme is fully monochrome so you can keep the same hierarchy without any color coding.

### Resource allocation (secondary)

Open it from the header `⋯` menu, the menu bar icon, or press `/` (search ready) / `⌘,`.

- **58 service budgets**: 23 GCP and 35 AWS (the common services across the runtimes; Floci additionally exposes services beyond these 58). Search by name, service ID, or cloud; filter with `All / GCP / AWS`.
- **Three presets** (click the buttons or press `m` to cycle; they preserve which services are enabled):
  - **Minimal** - sets every enabled service to its minimum (about 1.6 GB total with all 58 enabled).
  - **Standard** - sets every enabled service to the recommended default (6.0 GB total).
  - **Maximize** - starts from defaults and fills the remaining budget up to the hard cap, distributed proportionally to each service's remaining headroom and clamped to each service's maximum. It never exceeds the cap (7.5 GB here) and never exceeds a per-service maximum. If defaults would not fit a smaller cap, it starts from minimums and grows only to the cap.
  - Any manual slider change shows **Custom**; switching preset discards manual tweaks for that draft until you apply or cancel.
- **Per service**: enable switch, RAM slider, and **Min / Default (recommended) / Max** values. Each cloud section and its rows are color-coded (GCP Catppuccin Blue, AWS Peach); toggles and sliders inherit the row's cloud color, while selection, search focus, and the budget bar use Catppuccin Lavender. Tagged `native` services get real per-service caps:
  - **BigQuery** - `services.catalog.bigquery.config.memory_limit` (DuckDB query memory)
  - **Memorystore** - `services.catalog.memorystore.config.max_memory` (Valkey `maxmemory`)
  - **Cloud SQL** - `services.catalog.cloudsql.config.mysql_innodb_buffer_pool_size` (allocation ÷ 8, clamped 32-512 MB)
- **Budget**: total allocation must stay under the **hard cap** = min(60% of host RAM, Colima VM memory − reserve), where reserve = min(512 MB, Colima RAM ÷ 16). On a 16 GB Mac with an 8 GB Colima VM: hard cap 9.6 GB, soft target 50% = 8 GB, budget = 7.5 GB after the 512 MB reserve. Defaults total **6.0 GB (37.5% of host RAM)**: GCP 4.0 GB + AWS 2.0 GB.
- **Enforcement**:
  - **Floci GCP / Floci AWS**: the enabled cloud sum becomes the Floci container memory limit (`--memory`). Matching disabled services are passed as `FLOCI_GCP_SERVICES_<NAME>_ENABLED=false` / `FLOCI_SERVICES_<NAME>_ENABLED=false`; Floci services outside the 58-service catalog stay enabled. Native per-service caps below are not applied on Floci (BigQuery uses its DuckDB sidecar).
  - **LocalCloud (fallback)**: the enabled GCP sum becomes `host.memory`; the enabled list becomes `services.enabled`; native caps are written under `services.catalog`.
  - **LocalStack (fallback)**: the enabled AWS sum becomes the LocalStack container memory limit; enabled services are passed as `SERVICES`; disabled services are not loaded.
  - Other services share their cloud's container cap; per-service values are budget shares (each runtime runs its services in one container).
- **Apply & Restart** writes `resources.json`, rewrites LocalCloud's YAML only when LocalCloud is the active GCP provider, and recreates/restarts only the active clouds whose effective settings changed. Stopped clouds pick up the new settings on their next start; Floci containers read memory and disabled-service flags from `resources.json` via `floci-run.py`.

### Runtime management (tertiary)

Each cloud card has a **`⋯` manage menu** (tertiary actions, tucked away from the main status view):

- **Manage `<runtime>`…** / **Change version…** - opens the management sheet for the active provider, showing its runtime/version/image and notes (Floci GCP, Floci, LocalCloud, or LocalStack). The sheet header also has a quiet **Switch to LocalCloud (fallback)** / **Switch to LocalStack (fallback)** button.
- **Switch runtime** - the card `⋯` menu and the Manage sheet both expose a direct provider switch; the small runtime selector pill on the card header exposes both runtimes with the current one checked.
- **Check for updates** - queries Docker Hub for the latest tag and shows a banner (and updates the sheet if open).
- **Upgrade to latest** - Floci: resolves the newest stable semver tag for `floci/floci` or `floci/floci-gcp`; LocalCloud: `localcloud update` (CLI) + `localcloud start --pull`; LocalStack: resolves the newest Docker Hub tag. All pull first, recreate, verify health, and roll back to the previous image on failure.
- **Reinstall current image** - pulls the configured image again, recreates the container, verifies health, and rolls back on failure.
- **Pin a version** - enter a tag or image reference in the management sheet and press **Apply version** (`⌘↩`):
  - Floci GCP examples: `0.16.0`, `latest`, `0.14.0`, or a full image. Normalized to `floci/floci-gcp:<tag>`, saved in `providers.json`, pulled, applied, and rolled back on failure.
  - Floci AWS examples: `2.7.0`, `latest`, `2.6.0`, or a full image. Normalized to `floci/floci:<tag>`, saved in `providers.json`, pulled, applied, and rolled back on failure.
  - LocalCloud examples: `lite`, `0.1.20-lite`, `0.1.20`, `latest`, or a full image. Normalized to `agentcloud/localcloud:<tag>`, saved as `host.image`, pulled, applied, and rolled back on failure.
  - LocalStack examples: `4.14.0`, `latest`, `4.13.0`, or a full image. Normalized to `localstack/localstack:<tag>`, saved in `runtimes.json`, pulled, recreated, verified, and rolled back on failure.

Notes:
- Every runtime ships all of its services in **one image** - Per-service runtime upgrades are not possible; upgrading/reinstalling a runtime updates all of its services together. (Per-service **config** lives in Resource allocation.)
- Floci images are MIT, account-free, and token-free. Floci GCP is `floci/floci-gcp:0.16.0`; Floci AWS is `floci/floci:2.7.0`. Newer LocalStack images may require a LocalStack auth token; if any upgrade fails (pull error, container exits, or health timeout), Cloud Lab prints the container logs and recreates the previous image automatically.
- Data volumes are never removed by upgrade/reinstall/version actions (`floci_gcp_data`, `floci_aws_data`, `localcloud-data`, `localstack_data`).

### Recent activity

A **Recent activity** card below the main controls - flat and visually identical to the other cards, with no gradient - shows the latest API requests on each cloud, with the service badge, operation, status code, and relative time (for example `S3 · GetBucketWebsite 404 · just now`). GCP rows and badges use Catppuccin Blue `#89b4fa`, AWS rows and badges use Peach `#fab387`; failed statuses use Catppuccin Red `#f38ba8` and successful statuses stay neutral (no green).

- **AWS on Floci** - Floci's container writes every request/response as one HAR-shaped JSON line (`FLOCI_REQUEST_LOG_ENABLED=true`, `/app/data/floci-requests.jsonl`). Cloud Lab reads the newest lines and maps S3 REST paths/queries (CreateBucket, PutObject, GetObject, GetBucketWebsite, DeleteObject, ...), `X-Amz-Target` actions (DynamoDB, SQS, SSM, Secrets Manager, ...), Query-protocol actions (STS, SNS, EC2, IAM, CloudFormation, ...), and Lambda REST paths to provider/service/operation with the real HTTP status. **Security note:** Floci's request log contains request/response bodies including secrets; it lives only in the local Docker volume.
- **GCP on Floci GCP** - Floci logs every API request at INFO (`Incoming request: POST /google.pubsub.v1.Publisher/CreateTopic`, `/bigquery/v2/...`, `/v1/projects/.../secrets`, `/storage/v1/...`, etc.). Cloud Lab maps those paths to service badges and operation names (`CreateTopic`, `Publish`, `Query`, `CreateSecret`, `UploadObject`, `ListBuckets`, ...); status codes are not present in that log, so rows show operation + time only. The app's own `/_floci/health` polling is filtered out.
- **Fallbacks** - AWS on LocalStack comes from its request log lines (`AWS s3.PutObject => 200`); GCP on LocalCloud comes from its project request log (`/requests?project=<id>`) plus the GCS emulator log, with request-counter fallbacks for Firestore/Bigtable/Memorystore.
- The feed keeps up to 120 observed events in memory, shows the latest 4 per cloud, ignores the app's own status polling, and clears a cloud's events when its provider is switched or its data is reset. Hover a row for the raw method and path.
- It updates silently on the same 2.5 s cycle as status: no spinner, no flashing, and failures in activity collection are ignored rather than raising a problem. Activity is in-memory only, not a durable audit log.

### Project links

Keep local apps (for example a Streamlit app on `http://localhost:8501`) one click away from Cloud Lab.

- Open **Project links** with `p` on the main window, `⇧⌘P`, the header `⋯` menu, the menu bar icon, or the Projects strip's **Add link** / **Manage links** button.
- Each link has a **Name** (optional; defaults to the host), **URL**, and **Connected cloud** badge (`GCP` Catppuccin Blue, `AWS` Peach, `GCP + AWS` Lavender; grayscale in the Neutral theme). Bare local addresses such as `localhost:8501` are normalized to `http://`; other bare hosts get `https://`.
- Saved links appear as clickable pills in the **Projects** strip on the main window; clicking one opens it in your default browser with the cloud badge visible. The strip and sheet both support the full Vim key flow.
- Links are stored locally in `projects.json` (gitignored). The sheet supports adding, editing, changing the cloud badge, opening, and removing links.

### Keyboard shortcuts

Press **`?`** in the app for the full overlay.

**Main window**

| Keys | Action |
| --- | --- |
| `j` / `↓`, `k` / `↑` | Next / previous control |
| `h` / `←`, `l` / `→` | Move left / right within the current control row |
| `gg` / `G` | First / last control |
| `Tab` / `⇧Tab` | Cycle controls |
| `Enter` / `Space` | Activate selected control |
| `Esc` | Clear selection |
| `/` or `⌘F` | Open Resource allocation with search ready |
| `⌘,` | Open Resource allocation |
| `p` or `⇧⌘P` | Open Project links |
| `?` | Toggle shortcuts overlay |
| `⌘⇧H` | Run Health check |
| `⌘⇧/` | Toggle shortcuts overlay |

`j`/`k` follows the visual reading order: header refresh + menu, primary action row (Health check, then Stop Everything), each cloud card top to bottom (runtime selector pill, `⋯` manage menu, **Show services / Hide services**, Stop, Restart, Logs, Reset), Environment (Colima, Docker), Projects (link pills, then Manage links), Terminal (New terminal, Copy command), then the footer. `h`/`l` moves within the current control row. Pressing `Enter` on **Show services** toggles that cloud's chips; it starts collapsed on every launch and each cloud toggles independently without closing the other. Pressing `Enter` on a card's runtime selector switches that cloud to the other provider (with the same stop/start flow as the menu); clicking the selector shows both runtime choices with the current one checked, and the card `⋯` menu has an explicit **Switch to LocalCloud/LocalStack** item. Theme changes live under the header `⋯` menu or the app/menu-bar **Theme** menus.

**Resource allocation sheet**

| Keys | Action |
| --- | --- |
| `j` / `k`, `↓` / `↑` | Select next / previous service (auto-scrolls) |
| `h` / `l`, `←` / `→` | Decrease / increase by 8 MB |
| `H` / `L` | Decrease / increase by 64 MB |
| `Space` / `Enter` | Enable / disable selected service |
| `d` | Reset selected service to recommended default |
| `m` | Cycle presets: Minimal → Standard → Maximize |
| `R` | Reset all services to defaults (draft only) |
| `f` or `1` / `2` / `3` | Cycle or pick All / GCP / AWS filter |
| `/` | Start typing in search; `Esc` clears, exits search, then closes |
| `⌘↩` | Apply & Restart |
| `Esc` | Close search / search mode / close sheet |

**Runtime management sheet**

| Keys | Action |
| --- | --- |
| `j` / `k`, `↓` / `↑` | Next / previous control (Close, Check, Version, Apply, Upgrade, Reinstall) |
| `h` / `l`, `←` / `→` | Move within a row (version ↔ apply, upgrade ↔ reinstall) |
| `gg` / `G` | First / last control |
| `Enter` / `Space` | Activate selected control |
| `/` or `Enter` on the version field | Edit the version tag (`Backspace` edits, `Enter`/`Esc` leaves editing) |
| `⌘⇧U` | Check for updates |
| `⌘U` | Upgrade to latest |
| `⇧⌘R` | Reinstall current image |
| `⌘↩` | Apply typed version |
| `Esc` | Leave editing / close sheet |

**Logs sheet and reset confirmation**

- Logs sheet: `j` / `k` or `h` / `l` (or `Tab`) select Copy / Close, `Enter` / `Space` activates, `Esc` closes, `⇧⌘C` copies logs.
- Reset confirmation: `j` / `k` / `Tab` / `h` / `l` select Cancel / Reset data, `Enter` / `Space` activates, `Esc` cancels.

**Project links sheet**

| Keys | Action |
| --- | --- |
| `j` / `k`, `↓` / `↑`, `gg` / `G` | Select next / previous / first / last saved link in the list |
| `Enter` / `o` / `Space` | Open the selected link in the browser (list focus) |
| `e` | Edit the selected link (focus the editor) |
| `n` | Start a new link (focus Name) |
| `Tab` / `l` | Move from the saved list into the editor |
| Editor `j` / `k`, `Tab` / `⇧Tab`, arrows | Move between Name, URL, Connected cloud, Add/Save, and Remove link |
| `h` / `l` | Cycle cloud badge (GCP → AWS → GCP + AWS) or switch between Save and Remove |
| `Enter` / `Space` | Edit the focused Name/URL field, cycle the cloud, or activate the focused action |
| Typing / `Backspace` / `⌘V` | Edit the focused field (normal text entry, delete, paste) |
| `/` | Jump into the Name field for editing |
| `⌘↩` | Save the link |
| `Esc` | Leave a field, return from the editor to the saved list, then close the sheet |

**Popup keyboard behavior:** all sheets intercept keys locally before macOS handles them, so `j`/`k`/`h`/`l` and text entry work inside popups just like the main window; shortcuts with modifiers such as `⌘↩` and `⌘V` still pass through to the native controls.

## CLI helpers

```bash
# Build, install to /Applications, and reopen from anywhere
./app/install-app.sh
cloudlab

# Start/stop/status the active providers (Floci primary by default)
~/projects/cloud_computing/cloud-lab-app/emu start
~/projects/cloud_computing/cloud-lab-app/emu stop
~/projects/cloud_computing/cloud-lab-app/emu status

# Switch a cloud between primary Floci and its fallback runtime
~/projects/cloud_computing/cloud-lab-app/emu switch gcp localcloud   # or: emu switch gcp floci-gcp
~/projects/cloud_computing/cloud-lab-app/emu switch aws localstack   # or: emu switch aws floci
source ~/projects/cloud_computing/cloud-lab-app/env.sh                # re-source after switching

# Point the current shell at the active providers
source ~/projects/cloud_computing/cloud-lab-app/env.sh

# Floci runtime management (used by emu and Cloud Lab)
./floci-run.py aws ensure | restart | stop | reset | upgrade | reinstall | set-version <tag> | latest
./floci-run.py gcp ensure | restart | stop | reset | upgrade | reinstall | set-version <tag> | latest

# Fallback runtime management
./localstack-run.py ensure | restart | upgrade | reinstall | set-version <tag> | latest
./localcloud-manage.rb upgrade
./localcloud-manage.rb reinstall
./localcloud-manage.rb set-version <tag-or-image>

# App self-tests (probe, problem scan, resources, keyboard, runtime management)
./app/CloudLab.app/Contents/MacOS/CloudLab --selftest

# Floci feature regression tests (logs, request logs, resources, reinstall, reset, etc.)
python3 floci-feature-test.py
python3 floci-feature-test.py --include-reset   # destructive: wipes Floci volumes, then recreates

# Python SDK smoke test (see Python SDKs and drop-in compatibility)
python sdk-smoke-test.py
```

## Local endpoints and ports

| Primary service | Local endpoint |
| --- | --- |
| **Floci GCP (all emulated GCP APIs, gRPC + REST)** | `127.0.0.1:4588` (single port; Docker-backed Cloud Run/GKE/Cloud SQL expose generated sidecar endpoints) |
| **Floci (all emulated AWS services)** | `127.0.0.1:4566` (shared with LocalStack when that fallback is active) |
| Floci control plane (health, info, reset, init) | `http://127.0.0.1:4588/_floci/...` (GCP) or `http://127.0.0.1:4566/_floci/...` (AWS) |
| LocalStack fallback (AWS) | `127.0.0.1:4566` (plus `4510-4559`) |
| LocalCloud fallback console / gateway / most REST + gRPC APIs | `127.0.0.1:5380` |
| LocalCloud fallback Cloud Storage (GCS) | `127.0.0.1:5382` |
| LocalCloud fallback Pub/Sub | `127.0.0.1:5383` |
| LocalCloud fallback Firestore | `127.0.0.1:5384` |
| LocalCloud fallback Bigtable | `127.0.0.1:5385` |
| LocalCloud fallback Spanner gRPC / REST | `127.0.0.1:5386` / `5387` |
| LocalCloud fallback BigQuery REST / gRPC | `127.0.0.1:5388` / `5389` |
| LocalCloud fallback Memorystore (Redis/Valkey) | `127.0.0.1:5390` |
| LocalCloud fallback Cloud SQL PostgreSQL / MySQL | `127.0.0.1:5391` / `5406` |

## Data, config, and generated files

```
~/projects/cloud_computing/cloud-lab-app/
├── app/                         # SwiftUI app sources, build script, icon
│   ├── CloudLabApp.swift        # main app, cards, logs, menu bar, health checks
│   ├── ResourcePlan.swift       # 58-service catalog, budgets, config apply
│   ├── ResourceAllocationSheet.swift
│   ├── KeyboardSupport.swift    # Vim navigation + help overlay
│   ├── RuntimeUpgrade.swift     # registry lookup, management sheet, card menus
│   ├── RuntimeProviders.swift   # Floci/LocalCloud + Floci/LocalStack provider model
│   ├── ActivityFeed.swift       # Floci/LocalStack/LocalCloud request parsers, live card
│   ├── ProjectLinks.swift       # project link store, Projects strip, manager sheet
│   ├── Theme.swift              # official Catppuccin Mocha + Neutral palettes, cloud accents, persistence
│   ├── build-app.sh
│   ├── install-app.sh           # build + /Applications/Cloud Lab.app + cloudlab launcher
│   └── make-icon.swift
├── config/localcloud.example.yaml
├── docs/                        # README screenshots
├── emu                          # start/stop/status/switch wrapper
├── env.sh                       # shell environment for the active providers
├── floci-run.py                 # Floci AWS + Floci GCP container lifecycle
├── localstack-run.py            # LocalStack fallback container lifecycle
├── localcloud-manage.rb         # LocalCloud fallback upgrade / reinstall / pin
├── sdk-smoke-test.py            # real Python SDK checks for the active providers
├── floci-feature-test.py        # Floci logs/resources/reinstall/reset regression tests
├── requirements-sdk.txt         # optional Python SDK packages for the smoke test
└── (generated, gitignored) resources.json, runtimes.json, providers.json,
    localcloud-catalog.json, projects.json, terminal.command
```

| Path | Purpose |
| --- | --- |
| `~/.local/share/localcloud/localcloud.yaml` | LocalCloud fallback config (services, memory, native caps, pinned `host.image`). Backups: `.cloudlab.bak` (resource apply), `.upgrade.bak` (version change). |
| `~/projects/cloud_computing/cloud-lab-app/providers.json` | Active GCP/AWS provider selection (`floci-gcp` or `localcloud`, `floci` or `localstack`) and pinned Floci images (`flociGcpImage`, `flociAwsImage`). |
| `~/projects/cloud_computing/cloud-lab-app/resources.json` | Per-service allocation and enabled flags from Resource allocation; Floci memory and disabled-service flags derive from it. |
| `~/projects/cloud_computing/cloud-lab-app/runtimes.json` | LocalStack fallback image selection (`localstack.image`). |
| `~/projects/cloud_computing/cloud-lab-app/localcloud-catalog.json` | Cached list of LocalCloud fallback service IDs from `/services`. |
| `~/projects/cloud_computing/cloud-lab-app/projects.json` | Saved Project links (name, URL, connected cloud). |
| Docker volumes | `floci_gcp_data` (GCP Floci data + logs), `floci_aws_data` (AWS Floci data + `/app/data/floci-requests.jsonl`), `localcloud-data`, `localstack_data`. |

> Floci keeps its persisted state in `floci_gcp_data` / `floci_aws_data` (`FLOCI_GCP_STORAGE_MODE` / `FLOCI_STORAGE_MODE=hybrid`) and the Floci AWS request log lives at `/app/data/floci-requests.jsonl` inside its volume. LocalCloud keeps its data in `localcloud-data` across stop/restart/reinstall. LocalStack's `localstack_data` volume is preserved, but in **LocalStack Community 4.14.0** S3 state did not survive container restarts in our testing (DynamoDB snapshots did).

## Upgrade safety and compatibility

Floci and the fallback runtimes change over time; Cloud Lab is built to survive version bumps:

- **Floci runtime versioning**: `floci-run.py` pulls the target image first, recreates the container with the saved memory/enabled-service settings and data volume, verifies `/_floci/health` reports `status: UP`, and rolls back to the previous image on failure. `ensure` is idempotent and ignores Floci's injected `FLOCI_VERSION`/`FLOCI_GCP_VERSION` env keys when comparing config.
- **Floci stable-tag resolution**: Docker Hub tag lookup accepts only stable `x.y.z` tags (for `floci/floci` and `floci/floci-gcp`), skipping `nightly*`, `latest*`, `*-compat`, and `*-baseline` channels.
- **Provider config**: provider switches and pinned Floci images are saved atomically to `providers.json`; `env.sh`, `emu`, and `floci-run.py` read the same file.
- **Floci API compatibility**: status and service chips come from `/_floci/health` (the shared Floci control-plane contract across emulators); tolerant parsing accepts string or object service states and falls back to the image tag if version info is missing.
- **LocalCloud CLI upgrade** from 0.1.16 → 0.1.17 was tested against the same app, status parser and config; no app changes were needed.
- **LocalCloud config preflight**: when LocalCloud is active, resource allocation generates a candidate `localcloud.yaml` in a temp file and validates it with `localcloud start --dry-run --local-only --no-pull` before touching the real file.
- **LocalCloud catalog filtering**: enabled GCP IDs are filtered against the live `/services` catalog (cached to `localcloud-catalog.json` when stopped) so a removed service ID cannot break startup.
- **LocalCloud schema fallback**: if a future LocalCloud version rejects the native `services.catalog` overrides (BigQuery/Memorystore/Cloud SQL config keys), Cloud Lab retries without those overrides and still applies memory and enabled-service settings. If both attempts fail, the old config is left untouched and the error is reported.
- **Atomic config writes + backups**: `localcloud.yaml` is replaced atomically from the validated candidate; the previous file is kept as `.cloudlab.bak`.
- **Runtime rollback**: LocalStack and LocalCloud version changes also pull first, verify health, and restore the previous image/config on failure (tested with a deliberately broken image). Floci rollbacks are implemented in `floci-run.py`.
- **Tolerant probes**: health parsing accepts string or object per-service states for both Floci and LocalStack; missing fields fall back gracefully; LocalCloud status uses optional parsing.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| Can't find Cloud Lab after closing the window/app | If the app is still running, click the cloud icon in the menu bar and choose **Open Cloud Lab**. If you quit it, run `./app/install-app.sh` once, then reopen **Cloud Lab** from Launchpad/Applications/Finder or run `cloudlab` in Terminal. **Cloud Lab** is installed at `/Applications/Cloud Lab.app` (or `~/Applications/Cloud Lab.app`). |
| Spotlight search doesn't show Cloud Lab | Check `mdutil -s /`; if it says "Indexing disabled", Spotlight can't find any app. Re-enable with `sudo mdutil -i on /`, or use Launchpad/Applications/`cloudlab` instead. `./app/install-app.sh` runs `lsregister` and `mdimport` to register the installed app. |
| "Needs Docker" / Docker unreachable | Start Colima from the card or run `colima start --vz-rosetta --cpu 4 --memory 8 --disk 60`. |
| Port 4566 already in use when starting AWS | Only one AWS runtime can own `:4566`. Stop the other one (`./emu switch aws floci` or `./emu switch aws localstack`), then start again; `docker ps` shows whether `floci-aws` or `localstack` holds the port. |
| Port 4588 already in use | Stop the conflicting process or the other Floci instance; `floci-run.py gcp ensure` recreates only the Cloud Lab `floci-gcp` container. |
| Floci container shows stopped with an error | Open Logs or run `docker logs floci-gcp` / `docker logs floci-aws`; reinstall or pin the previous known-good tag from the `⋯` manage menu. |
| `env.sh` still points at the old GCP runtime after switching | Re-run `source ~/projects/cloud_computing/cloud-lab-app/env.sh` (or open a `New terminal`); the script reads `providers.json` each time it is sourced. |
| Provider switch fails partway | Check the banner/logs sheet. The selection was saved before the stop/start steps; run `./emu switch gcp floci-gcp` (or `localcloud`) to finish or reverse it. |
| Floci GCP service missing (Spanner, Memorystore, etc.) | Switch GCP to the LocalCloud fallback: click the `Floci GCP ▾` runtime selector, use the card `⋯` menu's **Switch to LocalCloud (fallback)**, use the Manage sheet header switch, or run `./emu switch gcp localcloud`. Spanner, Memorystore, and full Bigtable admin are LocalCloud-only. |
| Floci GCP BigQuery / Cloud Run / GKE / Cloud SQL fails to start | These use Docker-backed sidecars. Confirm the Docker socket is mounted and Docker is reachable; check `docker ps -a` for sidecar containers and Floci logs. |
| LocalCloud card shows not installed | Install LocalCloud CLI 0.1.16+ from <https://local.cloud/docs/> if you want the LocalCloud fallback, or keep using Floci GCP as primary (`./emu switch gcp floci-gcp`). |
| LocalCloud card shows stopped with an error | Open Logs; check `localcloud status`; restore the config from the `.cloudlab.bak` backup or run `localcloud doctor`. |
| LocalStack upgrade fails | Newer LocalStack images may require an auth token. Cloud Lab restores the previous image automatically; see the logs sheet for the container error. |
| Resource Allocation apply fails validation | The config was not changed; open the error banner/logs. Use "Reset to defaults" in the sheet to regenerate a clean config. |
| LocalStack container not created after reset | Press Start or run `./emu start`; `localstack-run.py ensure` recreates it from the saved settings. |
| LocalCloud console missing data | Open <http://127.0.0.1:5380> or run `localcloud reset` / reset from the app's data reset menu. |

## Architecture

Cloud Lab is a single SwiftUI + AppKit application (`app/CloudLabApp.swift` plus focused source files), compiled directly with `swiftc` into one binary and wrapped in `CloudLab.app`. It has no Swift Package Manager dependencies and no Electron/Node runtime.

- **Probing**: `Probe.collect()` combines `colima list --json`, `docker info`, and provider-specific probes: for Floci, Docker inspect + `/_floci/health` and `/_floci/info`; for LocalCloud, `localcloud status --verbose` + readiness/HTTP probes; for LocalStack, Docker inspect + `/_localstack/health`. Parsing is defensive so new fields or changed shapes don't crash the app.
- **Providers**: `RuntimeProviders.swift` defines `GCPRuntime` (Floci GCP / LocalCloud) and `AWSRuntime` (Floci / LocalStack) plus `ProviderStore` (`providers.json`). The active provider flows through probing, actions, logs, health checks, resource application, and activity collection.
- **Actions**: shell commands run off the main thread via `Process`, with timeouts, captured stdout/stderr, and error-log sheets on failure. Provider switches stop the current runtime, save the new selection, and start the replacement through the same helpers.
- **Menu bar**: a SwiftUI `MenuBarExtra` shares the same `AppModel` as the main window.
- **Resource sheet**: a draft `ResourcePlan` is edited locally, validated against a live budget, saved to `resources.json`, applied to Floci container memory/disabled service flags via `floci-run.py`, and applied to LocalCloud's YAML only when LocalCloud is the active GCP provider; only clouds whose effective config changed are restarted.
- **Floci request/activity parsing**: `FlociActivityParser` reads Floci GCP's `Incoming request: METHOD PATH` log lines and Floci AWS's HAR JSONL request log, mapping S3 REST/query subresources, AWS targets/Query actions, Lambda REST routes, and GCP REST/gRPC paths to service badges and operation names.
- **Fallback activity parsing**: LocalStack request lines (`AWS s3.PutObject => 200`) and LocalCloud's project-scoped `/requests` endpoint plus the in-container GCS log, with service-counter fallback for Firestore/Bigtable/Memorystore.
- **Project links**: `ProjectLinkStore` persists `projects.json` atomically; `ProjectLinksState` drives the Vim-navigable manager sheet and the Projects strip reads the same list.
- **Runtime helpers**: `floci-run.py` owns the Floci AWS/GCP container lifecycle (image, memory limit, disabled-service flags, health, data volumes, request log, rollback); `localstack-run.py` owns the LocalStack fallback; `localcloud-manage.rb` owns LocalCloud CLI/image updates with YAML backup and rollback.
- **Keyboard**: a local `NSEvent` monitor routes keys to the Resource allocation, Project links, runtime management, logs, and reset overlays when open or to the main-window spatial navigation; focus rings and frame collection are implemented with SwiftUI preferences; dialogs/sheets use native controls and shortcuts.

## Project structure

- **Language**: Swift (SwiftUI + AppKit), single module compiled with `swiftc`.
- **Helpers**: Python 3 (`floci-run.py`, `localstack-run.py`) and Ruby (LocalCloud fallback runtime lifecycle), system interpreters only.
- **No external dependencies**: no SwiftPM, no Electron, no Node, no third-party macOS frameworks. The emulator images are external Docker images (`floci/floci`, `floci/floci-gcp`, optional `agentcloud/localcloud`, `localstack/localstack`).
- **Build target**: `arm64-apple-macos14.0`; ad-hoc signed, not notarized.

## Limitations

- **Floci GCP is broader but not complete** - it provides 28 services across one port, including Cloud Run, GKE, Cloud SQL, Datastore, Firebase Auth, Eventarc, Cloud DNS, and BigQuery-on-DuckDB, but lacks Spanner, Memorystore, AlloyDB, Dataproc, Workflows, and Sheets; Bigtable is partial (admin instance creation returned `MethodNotImplemented` in testing). Cloud Functions/Cloud FTP/Compute Engine are control-plane only, Cloud Tasks tracks tasks without dispatch, Cloud Run/GKE/Cloud SQL/BigQuery use Docker sidecars, credentials are not cryptographically validated, IAM enforcement is opt-in and partial, and there is no real GCP console. Use the LocalCloud fallback for missing services.
- **Floci AWS is large but fidelity varies** - 139 services are advertised, but some are stubs/metadata or control-plane emulations and Docker-backed services (Lambda, RDS, ECS, EKS, EC2, OpenSearch, etc.) need Docker and may pull images. IAM enforcement is off by default, credentials are dummy, and there is no AWS console; Cloud Lab is the UI. Floci's optional web-console sidecar is disabled. Floci's request log stores request/response bodies including secrets in `floci_aws_data`, so keep the lab local-only.
- **Floci is per-cloud, not one container for everything** - Cloud Lab manages `floci/floci` (AWS) and `floci/floci-gcp` (GCP); Floci's Azure and OCI emulators are separate and not integrated here.
- **LocalCloud fallback** - proprietary preview software, free for individual developers and open-source projects (see <https://local.cloud/licensing/>). Compute Engine and Vertex AI are stubs; the `lite` image excludes real GKE clusters, BigQuery ML, JavaScript UDFs, and Cloud SQL `EXTERNAL_QUERY`; Cloud Run/GKE are opt-in and not in the default 23-service config; the `bq` CLI and `gcloud firestore` admin commands do not work. Real IAM/networking/quotas/Console are not replicated.
- **LocalStack fallback** - pinned to `4.14.0` because newer images may require a LocalStack account/auth token. Community 4.14.0 covers 35 services; RDS, ECS/EKS, ECR, CloudFront, Cognito, Athena, Glue, Bedrock, and SageMaker are absent, and S3 state did not persist across container recreation in our testing.
- **Python SDK coverage** - verified for core Floci/LocalCloud/LocalStack workflows by `sdk-smoke-test.py`; BigQuery and REST facades need explicit client options, Floci KMS crypto works via plaintext gRPC, and Spanner/Bigtable/Memorystore SDKs require the LocalCloud fallback.
- **Recent activity** - observational and in-memory; Floci GCP rows do not include status codes because its request log only records incoming method/path. The feed shows the latest 4 per cloud, keeps 120 events, clears a cloud's feed on provider switch/reset, and is not a durable audit log.
- **Project links** - store URLs locally and open them in the default browser; Cloud Lab does not start your app process or verify that the URL is listening.
- **Per-service RAM values are budgets** - Floci uses the cloud totals for container memory and maps disabled services to Floci's enabled flags; only LocalCloud applies native per-service caps (BigQuery, Memorystore, Cloud SQL). Other services share their cloud's container cap.
- **Shared ports** - Floci and LocalStack both use `:4566`, so only one AWS runtime can run at a time; switching stops the other one.
- **Emulators approximate real clouds** - IAM, networking, quotas, regions, and performance behavior differ; validate against real cloud before production.
- **macOS only, arm64 only** - no light-mode-specific visual QA was performed (the UI uses system colors and adapts, but screenshots here are dark mode).

## Contributing

1. Fork the repo and create a branch (`git checkout -b feature/my-change`).
2. Keep the app dependency-free; add a `--selftest` check for new logic.
3. Rebuild with `./app/build-app.sh` and run `./app/CloudLab.app/Contents/MacOS/CloudLab --selftest`.
4. Open a pull request describing the change and how you tested it.

## License

MIT - see [LICENSE](LICENSE).
