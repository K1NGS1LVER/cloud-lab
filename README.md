# Cloud Lab

[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B%20(arm64)-lightgrey)](#requirements-and-dependencies)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange?logo=swift&logoColor=white)](#requirements-and-dependencies)
[![UI](https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-blue)](#architecture)
[![Electron](https://img.shields.io/badge/Electron-none-success)](#architecture)
[![GCP](https://img.shields.io/badge/GCP-LocalCloud-4285F4?logo=googlecloud&logoColor=white)](#what-it-runs)
[![AWS](https://img.shields.io/badge/AWS-LocalStack-FF9900?logo=amazonaws&logoColor=white)](#what-it-runs)
[![Docker](https://img.shields.io/badge/Docker-Colima-2496ED?logo=docker&logoColor=white)](#requirements-and-dependencies)

A native macOS control room for a local AWS + GCP lab - no cloud accounts, no billing.
Cloud Lab sits on top of [LocalCloud](https://local.cloud/docs/) (23 GCP services in one container)
and [LocalStack](https://docs.localstack.cloud/) Community (35 AWS services in one container) running inside a Colima Docker VM.

It gives you live status, start/stop/restart controls, health checks, logs, per-service memory budgets,
Vim-style keyboard navigation, and upgrade/reinstall/version management for each runtime - all without Electron.

![Cloud Lab main window](docs/cloudlab-main.png)

## Table of contents

- [What it runs](#what-it-runs)
- [Features](#features)
- [Screenshots](#screenshots)
- [Requirements and dependencies](#requirements-and-dependencies)
- [Installation](#installation)
- [Quick start](#quick-start)
- [Using Cloud Lab](#using-cloud-lab)
  - [Main window](#main-window)
  - [Resource allocation (secondary)](#resource-allocation-secondary)
  - [Runtime management (tertiary)](#runtime-management-tertiary)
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

| Runtime | Image | Services | Local endpoint |
| --- | --- | --- | --- |
| **GCP - LocalCloud** | `agentcloud/localcloud:lite` (CLI 0.1.16+) | 23 Google Cloud emulators: Cloud Storage, Pub/Sub, Firestore, Bigtable, Spanner, BigQuery, Cloud SQL, Memorystore (Redis/Valkey), Cloud Functions, Dataproc, AlloyDB, Cloud Tasks, Cloud Scheduler, Workflows, KMS, Secret Manager, Cloud IAM, Cloud Resource Manager, Service Usage, Cloud Billing, Logging, Monitoring, Sheets | `http://127.0.0.1:5380` (console + gateway) |
| **AWS - LocalStack** | `localstack/localstack:4.14.0` | 35 AWS services: S3, DynamoDB, SQS, SNS, Lambda, IAM, EC2, CloudFormation, KMS, Secrets Manager, CloudWatch, Logs, EventBridge, Kinesis, OpenSearch, Redshift, Step Functions, and more | `http://127.0.0.1:4566` |

Both runtimes are Docker containers inside a single Colima VM. Cloud Lab drives the same CLIs you would use
by hand (`colima`, `docker`, `localcloud`), so anything it does can be reproduced from a terminal.

## Features

- **Live status** - Colima VM specs, Docker Engine reachability, LocalCloud readiness and 23-service count, LocalStack health and available services. Refreshes every 2.5 s silently in the background: routine checks never show spinners, disable controls, or flash the UI, and only real problems raise a banner.
- **Focused hierarchy** - one state-aware primary action row (Start Everything or Stop Everything, plus Health check), two cloud runtime cards with services collapsed behind **Show services**, a compact Environment strip (Colima + Docker), and a Terminal strip. Cloud cards scale with the window height and lead with large service-count metrics (23 services ready / 35 services available), keeping the whole window full without crowding it.
- **One-click controls** - Start/Stop Everything, Colima start/stop, and per-cloud Start / Stop / Restart / Console / Logs.
- **Health check** - real end-to-end requests against GCP (GCS, Pub/Sub, Spanner, BigQuery) and AWS (STS, S3, DynamoDB, SQS), with a PASS/FAIL/SKIP report you can copy.
- **Diagnostics** - failed actions open a logs sheet with the exact command, exit code/timeout, and stdout/stderr; crashed or stuck containers, OOM kills and Docker outages raise a problem banner and auto-open the relevant logs.
- **Reset data** - per-cloud data reset with a Vim-navigable confirmation overlay (LocalCloud: `localcloud reset --local-only`; LocalStack: removes container + volume).
- **Resource allocation (secondary)** - a searchable sheet for all 58 services with enable switches, RAM sliders, Min / Default / Max values, a live budget bar capped at 60% of host RAM and Colima VM memory, and three presets: **Minimal**, **Standard**, **Maximize** (fills the cap without ever exceeding it or per-service maximums).
- **Runtime management (tertiary)** - a `⋯` menu on each cloud card for Check for updates, Upgrade to latest, Reinstall current image, and Change version / pin a tag - with preflight validation and automatic rollback on failure.
- **Keyboard-first** - Vim motions (`j`/`k`/`h`/`l`, `gg`/`G`, `/` search, `?` help) and full keyboard operation of Resource allocation, runtime management, logs, and reset confirmation popups.
- **Menu bar extra** - cloud icon stays available when the main window is closed: status, versions, Open Cloud Lab, Open Console, Resource allocation, Start/Stop Everything, Quit.
- **No Electron, no package managers** - one SwiftUI/AppKit binary compiled with `swiftc`; no Swift packages, Node, or third-party app frameworks.

## Screenshots

| Resource allocation (secondary) | Runtime management (tertiary) |
| --- | --- |
| ![Resource allocation](docs/resource-allocation.png) | ![Runtime management](docs/runtime-management.png) |

## Requirements and dependencies

### Runtime requirements

- **macOS 14 (Sonoma) or newer, Apple Silicon (arm64)** - the app is built for `arm64-apple-macos14.0`.
- **Xcode Command Line Tools** - provides `swiftc` to build the app.
- **[Colima](https://github.com/abhinav/colima)** and the **Docker CLI** - `brew install colima docker`.
- **[LocalCloud](https://local.cloud/docs/)** CLI 0.1.16+ at `~/.local/bin/localcloud` (alias `lc`), plus access to the `agentcloud/localcloud` Docker image.
- **Docker access to `localstack/localstack:4.14.0`** - pulled automatically on first start.
- **macOS system runtimes** used by the helper scripts (standard library only):
  - `/usr/bin/python3` - `json`, `os`, `re`, `subprocess`, `sys`, `time`, `urllib.request`
  - `/usr/bin/ruby` - `yaml`, `open3`, `fileutils`

### Optional CLI tools (for using the emulators)

- **AWS CLI** (`brew install awscli`) - S3, DynamoDB, SQS, STS, etc.
- **Google Cloud SDK** (`brew install --cask google-cloud-sdk`) - `gcloud storage`, `gcloud pubsub`, `gcloud spanner`, and `cbt` for Bigtable.
- `curl` - used for BigQuery REST queries and health probes.

### Build dependencies

- No Swift Package Manager dependencies, no CocoaPods, no npm.
- Frameworks linked: `SwiftUI`, `AppKit`, `Combine`.
- `app/build-app.sh` produces `app/CloudLab.app` with an ad-hoc signature.

## Installation

```bash
# 1. Clone into ~/cloud-emulators (recommended; the app and scripts default to this location)
git clone https://github.com/K1NGS1LVER/cloud-lab.git ~/cloud-emulators
cd ~/cloud-emulators

# 2. Install prerequisites (if you don't have them)
brew install colima docker
brew install awscli
brew install --cask google-cloud-sdk
# Install LocalCloud CLI 0.1.16+ from https://local.cloud/docs/ (expected at ~/.local/bin/localcloud)

# 3. Optional: start from the reference LocalCloud config
mkdir -p ~/.local/share/localcloud
cp config/localcloud.example.yaml ~/.local/share/localcloud/localcloud.yaml

# 4. Build the app
./app/build-app.sh

# 5. Launch
open app/CloudLab.app
# Optional: drag app/CloudLab.app into /Applications
```

> Cloning somewhere other than `~/cloud-emulators` is supported by the scripts (they resolve their own directory)
> and by the app when launched from the repo; you can also set `CLOUDLAB_HOME=/path/to/repo` for the app.

## Quick start

```bash
# Start Colima (if needed), LocalStack, and LocalCloud
~/cloud-emulators/emu start

# Or use the app's "Start Everything" button / menu bar extra

# Wire your current terminal to the emulators
source ~/cloud-emulators/env.sh

# Check status
~/cloud-emulators/emu status
```

`env.sh` points AWS at LocalStack with dummy credentials (`AWS_PROFILE=localstack`) and runs `eval "$(localcloud env)"`
so Google SDKs/CLIs target LocalCloud. Open a new terminal (or `unset` the variables) to go back to normal.

## Using Cloud Lab

### Main window

- **Header** - app identity, overall status pill, manual refresh, and the `⋯` menu for Resource allocation.
- **Primary action row** - one state-aware main action (`Start Everything` when stopped/partial, `Stop Everything` when everything runs) plus `Health check`.
- **Cloud runtimes** - GCP LocalCloud and AWS LocalStack cards: status, version, a large service-count metric, Start/Stop/Restart, Console, Logs, Reset data, and the `⋯` manage menu. Cards flex to fill the window height, and **Show services** expands the key service chips one card at a time.
- **Environment** - a single compact strip for Colima VM (specs, Start/Stop) and Docker Engine reachability.
- **Terminal** - `New terminal` opens Terminal with `env.sh` loaded; `Copy command` copies the setup line.
- **Footer** - compact keyboard hint, `Selected: <control>` readout, refresh cadence, and "Local only · no billing".
- **`?`** - opens the keyboard shortcuts overlay.

### Resource allocation (secondary)

Open it from the header `⋯` menu, the menu bar icon, or press `/` (search ready) / `⌘,`.

- **58 services**: 23 GCP and 35 AWS. Search by name, service ID, or cloud; filter with `All / GCP / AWS`.
- **Three presets** (click the buttons or press `m` to cycle; they preserve which services are enabled):
  - **Minimal** - sets every enabled service to its minimum (about 1.6 GB total with all 58 enabled).
  - **Standard** - sets every enabled service to the recommended default (6.0 GB total).
  - **Maximize** - starts from defaults and fills the remaining budget up to the hard cap, distributed proportionally to each service's remaining headroom and clamped to each service's maximum. It never exceeds the cap (7.5 GB here) and never exceeds a per-service maximum. If defaults would not fit a smaller cap, it starts from minimums and grows only to the cap.
  - Any manual slider change shows **Custom**; switching preset discards manual tweaks for that draft until you apply or cancel.
- **Per service**: enable switch, RAM slider, and **Min / Default (recommended) / Max** values. Tagged `native` services get real per-service caps:
  - **BigQuery** - `services.catalog.bigquery.config.memory_limit` (DuckDB query memory)
  - **Memorystore** - `services.catalog.memorystore.config.max_memory` (Valkey `maxmemory`)
  - **Cloud SQL** - `services.catalog.cloudsql.config.mysql_innodb_buffer_pool_size` (allocation ÷ 8, clamped 32-512 MB)
- **Budget**: total allocation must stay under the **hard cap** = min(60% of host RAM, Colima VM memory − reserve), where reserve = min(512 MB, Colima RAM ÷ 16). On a 16 GB Mac with an 8 GB Colima VM: hard cap 9.6 GB, soft target 50% = 8 GB, budget = 7.5 GB after the 512 MB reserve. Defaults total **6.0 GB (37.5% of host RAM)**: GCP 4.0 GB + AWS 2.0 GB.
- **Enforcement**:
  - **GCP**: the enabled GCP sum becomes `host.memory` for the LocalCloud container; the enabled list becomes `services.enabled`; native caps are written under `services.catalog`.
  - **AWS**: the enabled AWS sum becomes the LocalStack container memory limit; enabled services are passed as `SERVICES`; disabled services are not loaded.
  - Other services share their cloud's container cap; per-service values are budget shares (LocalCloud/LocalStack each run all their services in one container).
- **Apply & Restart** writes `resources.json`, rewrites `~/.local/share/localcloud/localcloud.yaml`, and restarts only the clouds whose effective settings changed. Stopped clouds pick up the new settings on their next start.

### Runtime management (tertiary)

Each cloud card has a **`⋯` manage menu** (tertiary actions, tucked away from the main status view):

- **Manage `<runtime>`…** / **Change version…** - opens the management sheet.
- **Check for updates** - queries Docker Hub for the latest tag and shows a banner (and updates the sheet if open).
- **Upgrade to latest** - LocalCloud: `localcloud update` (CLI) + `localcloud start --pull` (newest image on channel); LocalStack: resolves the newest Docker Hub tag, pulls it, recreates, verifies health, and rolls back to the previous image on failure.
- **Reinstall current image** - pulls the configured image again, recreates the container, verifies health, and rolls back on failure.
- **Pin a version** - enter a tag or image reference in the management sheet and press **Apply version** (`⌘↩`):
  - LocalCloud examples: `lite`, `0.1.20-lite`, `0.1.20`, `latest`, or a full image. Normalized to `agentcloud/localcloud:<tag>`, saved as `host.image`, pulled, applied, and rolled back on failure.
  - LocalStack examples: `4.14.0`, `latest`, `4.13.0`, or a full image. Normalized to `localstack/localstack:<tag>`, saved in `runtimes.json`, pulled, recreated, verified, and rolled back on failure.

Notes:
- LocalCloud's 23 GCP services and LocalStack's 35 AWS services each ship as **one image**. Per-service runtime upgrades are not possible; upgrading/reinstalling a runtime updates all of its services together. (Per-service **config** lives in Resource allocation.)
- Newer LocalStack images may require a LocalStack auth token. If an upgrade fails (pull error, container exits, or health timeout), Cloud Lab prints the container logs and recreates the previous image automatically; the failure is reported in the logs sheet.
- Data volumes are never removed by upgrade/reinstall/version actions.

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
| `?` | Toggle shortcuts overlay |
| `⌘⇧H` | Run Health check |
| `⌘⇧/` | Toggle shortcuts overlay |

`j`/`k` follows the visual reading order: header, primary actions, each cloud card top to bottom (manage menu, Show services, action row, Logs, Reset), Environment, then Terminal. `h`/`l` moves within the current control row.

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

## CLI helpers

```bash
# Start/stop/status everything
~/cloud-emulators/emu start
~/cloud-emulators/emu stop
~/cloud-emulators/emu status

# Point the current shell at the emulators
source ~/cloud-emulators/env.sh

# LocalStack container management (used by emu and Cloud Lab)
./localstack-run.py ensure | restart | upgrade | reinstall | set-version <tag> | latest

# LocalCloud runtime management (used by Cloud Lab)
./localcloud-manage.rb upgrade
./localcloud-manage.rb reinstall
./localcloud-manage.rb set-version <tag-or-image>

# App self-tests (probe, problem scan, resources, keyboard, runtime management)
./app/CloudLab.app/Contents/MacOS/CloudLab --selftest
```

## Local endpoints and ports

| Service | Local endpoint |
| --- | --- |
| LocalCloud console / gateway / most REST + gRPC APIs | `127.0.0.1:5380` |
| Cloud Storage (GCS) | `127.0.0.1:5382` |
| Pub/Sub | `127.0.0.1:5383` |
| Firestore | `127.0.0.1:5384` |
| Bigtable | `127.0.0.1:5385` |
| Spanner gRPC / REST | `127.0.0.1:5386` / `5387` |
| BigQuery REST / gRPC | `127.0.0.1:5388` / `5389` |
| Memorystore (Redis/Valkey) | `127.0.0.1:5390` |
| Cloud SQL PostgreSQL / MySQL | `127.0.0.1:5391` / `5406` |
| LocalStack (all AWS services) | `127.0.0.1:4566` (plus `4510-4559`) |

## Data, config, and generated files

```
~/cloud-emulators/
├── app/                         # SwiftUI app sources, build script, icon
│   ├── CloudLabApp.swift        # main app, cards, logs, menu bar, health checks
│   ├── ResourcePlan.swift       # 58-service catalog, budgets, config apply
│   ├── ResourceAllocationSheet.swift
│   ├── KeyboardSupport.swift    # Vim navigation + help overlay
│   ├── RuntimeUpgrade.swift     # registry lookup, management sheet, card menus
│   ├── build-app.sh
│   └── make-icon.swift
├── config/localcloud.example.yaml
├── docs/                        # README screenshots
├── emu                          # start/stop/status wrapper
├── env.sh                       # shell environment for AWS + GCP CLIs
├── localstack-run.py            # LocalStack container lifecycle
├── localcloud-manage.rb         # LocalCloud upgrade / reinstall / pin
└── (generated, gitignored) resources.json, runtimes.json,
    localcloud-catalog.json, terminal.command
```

| Path | Purpose |
| --- | --- |
| `~/.local/share/localcloud/localcloud.yaml` | LocalCloud config (services, memory, native caps, pinned `host.image`). Backups: `.cloudlab.bak` (resource apply), `.upgrade.bak` (version change). |
| `~/cloud-emulators/resources.json` | Per-service allocation and enabled flags from Resource allocation. |
| `~/cloud-emulators/runtimes.json` | LocalStack image selection (`localstack.image`). |
| `~/cloud-emulators/localcloud-catalog.json` | Cached list of LocalCloud service IDs from `/services` (used to filter config after upgrades). |
| Docker volumes | `localcloud-data` and `localstack_data`. |

> LocalCloud keeps its data in `localcloud-data` across stop/restart/reinstall. LocalStack's `localstack_data` volume is preserved, but in **LocalStack Community 4.14.0** S3 state did not survive container restarts in our testing (DynamoDB snapshots did) - treat S3 as ephemeral before upgrading or reinstalling LocalStack.

## Upgrade safety and compatibility

LocalCloud and LocalStack change over time; Cloud Lab is built to survive version bumps:

- **LocalCloud CLI upgrade** from 0.1.16 → 0.1.17 was tested against the same app, status parser and config; no app changes were needed.
- **Config preflight**: resource allocation generates a candidate `localcloud.yaml` in a temp file and validates it with `localcloud start --dry-run --local-only --no-pull` before touching the real file.
- **Catalog filtering**: enabled GCP IDs are filtered against the live `/services` catalog (cached to `localcloud-catalog.json` when stopped) so a removed service ID cannot break startup.
- **Schema fallback**: if a future LocalCloud version rejects the native `services.catalog` overrides (BigQuery/Memorystore/Cloud SQL config keys), Cloud Lab retries without those overrides and still applies memory and enabled-service settings. If both attempts fail, the old config is left untouched and the error is reported.
- **Atomic config writes + backups**: `localcloud.yaml` is replaced atomically from the validated candidate; the previous file is kept as `.cloudlab.bak`.
- **Runtime rollback**: both LocalStack and LocalCloud version changes pull first, verify health, and restore the previous image/config on failure (tested with a deliberately broken image).
- **Tolerant probes**: LocalStack health parsing accepts string or object per-service states; missing fields fall back gracefully; LocalCloud status uses optional parsing.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| "Needs Docker" / Docker unreachable | Start Colima from the card or run `colima start --vz-rosetta --cpu 4 --memory 8 --disk 60`. |
| LocalCloud card shows stopped with an error | Open Logs; check `localcloud status`; you can restore the config from the `.cloudlab.bak` backup or run `localcloud doctor`. |
| Port 5380 or 4566 already in use | Stop the conflicting process or reset the cloud container; `localcloud start` also accepts `--port-range`. |
| LocalStack upgrade fails | Newer LocalStack images may require an auth token. Cloud Lab restores the previous image automatically; see the logs sheet for the container error. |
| Resource Allocation apply fails validation | The config was not changed; open the error banner/logs. Use "Reset to defaults" in the sheet to regenerate a clean config. |
| LocalStack container not created after reset | Press Start or run `./emu start`; `localstack-run.py ensure` recreates it from the saved settings. |
| LocalCloud console missing data | Open <http://127.0.0.1:5380> or run `localcloud reset` / reset from the app's data reset menu. |

## Architecture

Cloud Lab is a single SwiftUI + AppKit application (`app/CloudLabApp.swift` plus focused source files), compiled directly with `swiftc` into one binary and wrapped in `CloudLab.app`. It has no Swift Package Manager dependencies and no Electron/Node runtime.

- **Probing**: `Probe.collect()` combines `colima list --json`, `docker info`, `localcloud status --verbose`, container inspection and health HTTP probes. Parsing is defensive so new fields or changed shapes don't crash the app.
- **Actions**: shell commands run off the main thread via `Process`, with timeouts, captured stdout/stderr, and error-log sheets on failure.
- **Menu bar**: a SwiftUI `MenuBarExtra` shares the same `AppModel` as the main window.
- **Resource sheet**: a draft `ResourcePlan` is edited locally, validated against a live budget, then applied atomically; only clouds whose effective config changed are restarted.
- **Runtime helpers**: `localstack-run.py` owns the LocalStack container lifecycle (image, memory limit, `SERVICES`, health, rollback); `localcloud-manage.rb` owns LocalCloud CLI/image updates and reinstall with YAML backup and rollback.
- **Keyboard**: a local `NSEvent` monitor routes keys to the resource sheet when it is open or to the main-window spatial navigation; focus rings and frame collection are implemented with SwiftUI preferences; dialogs/sheets use native controls and shortcuts.

## Project structure

- **Language**: Swift (SwiftUI + AppKit), single module compiled with `swiftc`.
- **Helpers**: Python 3 (LocalStack lifecycle) and Ruby (LocalCloud runtime lifecycle), system interpreters only.
- **No external dependencies**: no SwiftPM, no Electron, no Node, no third-party macOS frameworks.
- **Build target**: `arm64-apple-macos14.0`; ad-hoc signed, not notarized.

## Limitations

- LocalCloud is proprietary preview software, free for individual developers and open-source projects (see <https://local.cloud/licensing/>); it is for development/testing, not production.
- Compute Engine and Vertex AI are not emulated by LocalCloud. GKE/Cloud Run/Compute Engine are disabled in the example config.
- LocalCloud's `lite` image excludes BigQuery ML, JavaScript UDFs, Cloud SQL `EXTERNAL_QUERY`, and real GKE clusters; use `localcloud start --full` (or pin a full-version tag in Cloud Lab) if you need those.
- The `bq` CLI and `gcloud firestore` admin commands do not work against LocalCloud; use REST/SDKs/curl. BigQuery clients need the emulator endpoint plus anonymous credentials (see <https://local.cloud/docs/sdk-examples/>).
- LocalStack is pinned to `4.14.0` because newer images may require a LocalStack account/auth token. Community 4.14.0 works without any account; some Pro services are unavailable.
- LocalStack S3 state did not persist across container recreation in LocalStack Community 4.14.0 in local testing.
- Per-service RAM values are budgets. Only BigQuery, Memorystore and Cloud SQL expose native per-service caps; other services share their cloud's container memory cap.
- Emulators approximate real clouds. IAM, networking, quotas, and performance behavior differ; validate against real cloud before production.
- macOS only, arm64 only; no light-mode-specific visual QA was performed (the UI uses system colors and adapts, but screenshots here are dark mode).

## Contributing

1. Fork the repo and create a branch (`git checkout -b feature/my-change`).
2. Keep the app dependency-free; add a `--selftest` check for new logic.
3. Rebuild with `./app/build-app.sh` and run `./app/CloudLab.app/Contents/MacOS/CloudLab --selftest`.
4. Open a pull request describing the change and how you tested it.

## License

MIT - see [LICENSE](LICENSE).
