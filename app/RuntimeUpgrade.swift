import SwiftUI
import AppKit
import Combine

enum RuntimeLookupResult {
    case success(String)
    case failure(String)
}

struct RuntimeInspection {
    var image: String
    var containerVersion: String
    var cliVersion: String
}

enum RuntimeRegistry {
    static let localStackRepo = "localstack/localstack"
    static let localCloudRepo = "agentcloud/localcloud"
    static let defaultLocalStackImage = "localstack/localstack:4.14.0"
    static let defaultLocalCloudImage = "agentcloud/localcloud:lite"

    static func tagSuffix(_ image: String) -> String {
        if let idx = image.lastIndex(of: ":") {
            return String(image[image.index(after: idx)...])
        }
        return image
    }

    static func normalize(_ raw: String, repo: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: { $0.isWhitespace }) else { return nil }
        if value.contains("/") {
            let last = value.split(separator: "/").last.map(String.init) ?? ""
            return last.contains(":") ? value : value + ":latest"
        }
        if value.contains(":") { return value }
        return "\(repo):\(value)"
    }

    static func normalizeLocalStackImage(_ raw: String) -> String? {
        normalize(raw, repo: localStackRepo)
    }

    static func normalizeLocalCloudImage(_ raw: String) -> String? {
        normalize(raw, repo: localCloudRepo)
    }

    static func baseVersion(_ value: String) -> String? {
        guard let range = value.range(of: #"^v?\d+\.\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
        return String(value[range]).replacingOccurrences(of: "^v", with: "", options: .regularExpression)
    }

    static func sameVersion(current: String, latest: String) -> Bool {
        guard let a = baseVersion(current), let b = baseVersion(latest) else { return false }
        return a == b
    }

    private static func fetchTags(repo: String, env: [String: String]) -> Data? {
        let url = "https://hub.docker.com/v2/repositories/\(repo)/tags?page_size=100&ordering=last_updated"
        let r = Shell.run("/usr/bin/curl", ["-fsS", "--max-time", "12", url], timeout: 16, env: env)
        guard r.ok, let data = r.out.data(using: .utf8) else { return nil }
        return data
    }

    static func latestLocalStackTag(env: [String: String]) -> RuntimeLookupResult {
        guard let data = fetchTags(repo: localStackRepo, env: env) else {
            return .failure("Could not reach Docker Hub")
        }
        return parseLocalStackLatest(data)
    }

    static func latestLocalCloudTag(env: [String: String], lite: Bool) -> RuntimeLookupResult {
        guard let data = fetchTags(repo: localCloudRepo, env: env) else {
            return .failure("Could not reach Docker Hub")
        }
        return parseLocalCloudLatest(data, lite: lite)
    }

    static func parseLocalStackLatest(_ data: Data) -> RuntimeLookupResult {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else {
            return .failure("Unexpected Docker Hub response")
        }
        let names = results.compactMap { $0["name"] as? String }
        let blocked: Set<String> = ["dev", "ci", "latest", "stable", "dev-arm64", "dev-amd64"]
        let blockedSuffixes = ["-arm64", "-amd64", "-arm", "-dev", "-ci"]
        for name in names where !blocked.contains(name) && !blockedSuffixes.contains(where: { name.hasSuffix($0) }) {
            if name.range(of: #"^v?\d+\.\d+"#, options: .regularExpression) != nil {
                return .success(name)
            }
        }
        if let fallback = names.first(where: { !$0.isEmpty && !blocked.contains($0) }) {
            return .success(fallback)
        }
        return .failure("No usable LocalStack tag found on Docker Hub")
    }

    static func parseLocalCloudLatest(_ data: Data, lite: Bool) -> RuntimeLookupResult {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else {
            return .failure("Unexpected Docker Hub response")
        }
        let names = results.compactMap { $0["name"] as? String }
        for name in names {
            if ["-arm64", "-amd64", "-arm"].contains(where: { name.hasSuffix($0) }) || name == "ci" { continue }
            let isLite = name.hasSuffix("-lite")
            if lite {
                if isLite, name.range(of: #"^\d+\.\d+\.\d+-lite$"#, options: .regularExpression) != nil {
                    return .success(name)
                }
            } else if !isLite, name.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil {
                return .success(name)
            }
        }
        return .failure("No \(lite ? "lite" : "full") LocalCloud tags found on Docker Hub")
    }

    static func cachedLocalCloudLatest(lite: Bool) -> String? {
        let url = URL(fileURLWithPath: "\(Shell.home)/.local/share/localcloud/image-updates.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let registry = obj["registry"] as? [String: Any],
              let newest = registry["newest"] as? [String: Any],
              let entry = newest[lite ? "lite" : "full"] as? [String: Any],
              let tag = entry["tag"] as? String else { return nil }
        return tag
    }
}

enum RuntimeInspector {
    static func inspect(_ cloud: CloudKind, env: [String: String], snapshot: Snapshot?) -> RuntimeInspection {
        if cloud == .gcp {
            var cli = snapshot?.gcp.version ?? ""
            if cli.isEmpty {
                let r = Shell.run("localcloud", ["--version"], timeout: 8, env: env)
                if r.ok {
                    let parts = r.out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
                    if parts.count >= 2 { cli = String(parts[1]) }
                }
            }
            var image = ""
            let ir = Shell.run("docker", ["inspect", "localcloud", "--format", "{{.Config.Image}}"], timeout: 8, env: env)
            if ir.ok { image = ir.out.trimmingCharacters(in: .whitespacesAndNewlines) }
            if image.isEmpty { image = snapshot?.gcp.image ?? RuntimeRegistry.defaultLocalCloudImage }
            var version = ""
            let vr = Shell.run("docker", ["exec", "localcloud", "sh", "-c", "cat /opt/localcloud/VERSION 2>/dev/null"], timeout: 8, env: env)
            if vr.ok {
                version = vr.out.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first ?? ""
            }
            if version.isEmpty { version = RuntimeRegistry.tagSuffix(image) }
            return RuntimeInspection(image: image, containerVersion: version, cliVersion: cli)
        } else {
            var image = ""
            let ir = Shell.run("docker", ["inspect", "localstack", "--format", "{{.Config.Image}}"], timeout: 8, env: env)
            if ir.ok { image = ir.out.trimmingCharacters(in: .whitespacesAndNewlines) }
            if image.isEmpty { image = snapshot?.aws.image ?? RuntimeRegistry.defaultLocalStackImage }
            return RuntimeInspection(image: image, containerVersion: RuntimeRegistry.tagSuffix(image), cliVersion: "")
        }
    }
}

final class RuntimeManageState: ObservableObject {
    @Published var cloud: CloudKind = .gcp
    @Published var currentImage = ""
    @Published var currentVersion = ""
    @Published var cliVersion = ""
    @Published var versionInput = ""
    @Published var latestTag: String?
    @Published var checkMessage: String?
    @Published var checkFailed = false
    @Published var checking = false
    @Published var selectedControl: String? = "version"
    @Published var editingVersion = false

    static let controlOrder = ["close", "check", "version", "apply", "upgrade", "reinstall"]
    static let controlRows = [["version", "apply"], ["upgrade", "reinstall"]]

    func prepare(for cloud: CloudKind) {
        self.cloud = cloud
        currentImage = ""
        currentVersion = ""
        cliVersion = ""
        versionInput = ""
        latestTag = nil
        checkMessage = nil
        checkFailed = false
        checking = false
        selectedControl = "version"
        editingVersion = false
    }

    func moveSelection(_ delta: Int, wrap: Bool = false) {
        let order = RuntimeManageState.controlOrder
        guard let selected = selectedControl, let index = order.firstIndex(of: selected) else {
            selectedControl = delta >= 0 ? order.first : order.last
            return
        }
        var next = index + delta
        if wrap {
            next = ((next % order.count) + order.count) % order.count
        } else {
            next = min(max(0, next), order.count - 1)
        }
        selectedControl = order[next]
    }

    func moveHorizontal(_ delta: Int) {
        guard let selected = selectedControl else {
            selectedControl = "version"
            return
        }
        for row in RuntimeManageState.controlRows where row.contains(selected) {
            guard let index = row.firstIndex(of: selected) else { return }
            let next = min(max(0, index + delta), row.count - 1)
            selectedControl = row[next]
            return
        }
    }

    var selectedLabel: String {
        switch selectedControl ?? "version" {
        case "close": return "Close"
        case "check": return "Check for updates"
        case "version": return editingVersion ? "Version field · editing" : "Version field"
        case "apply": return "Apply version"
        case "upgrade": return "Upgrade to latest"
        case "reinstall": return "Reinstall current image"
        default: return ""
        }
    }

    func applyInspection(_ info: RuntimeInspection, cachedLatest: String?) {
        currentImage = info.image
        currentVersion = info.containerVersion
        cliVersion = info.cliVersion
        if versionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            versionInput = RuntimeRegistry.tagSuffix(info.image)
        }
        if let cached = cachedLatest, latestTag == nil {
            latestTag = cached
            checkMessage = updateMessage(latest: cached)
        }
    }

    func updateMessage(latest: String) -> String {
        if !currentVersion.isEmpty, RuntimeRegistry.sameVersion(current: currentVersion, latest: latest) {
            return "Up to date — latest tag on Docker Hub is \(latest)."
        }
        if currentImageTag == latest {
            return "Up to date — latest tag on Docker Hub is \(latest)."
        }
        return "Latest tag on Docker Hub: \(latest) · update available."
    }

    var currentImageTag: String {
        RuntimeRegistry.tagSuffix(currentImage)
    }
}

struct RuntimeManagementSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var state: RuntimeManageState

    private var cloud: CloudKind { state.cloud }
    private var runtimeName: String { cloud.runtimeName }
    private var isLite: Bool { state.currentImage.lowercased().contains("lite") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                infoCard
                updateBox
                Divider()
                versionBox
                Divider()
                actionRow
            }
            .padding(18)
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                Text("j/k move · h/l side · Enter/Space activate · / edit version · Esc close")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text("Selected: \(state.selectedLabel)")
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .frame(width: 620, height: 520)
    }

    private var header: some View {
        HStack(spacing: 10) {
            IconBadge(systemName: "wrench.and.screwdriver.fill", color: .accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Manage \(runtimeName)")
                    .font(.system(size: 16, weight: .semibold))
                Text("Upgrade, reinstall, or pin a version of the \(runtimeName) runtime image.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Close") { trigger("close") }
                .buttonStyle(.bordered)
                .vimFocusRing(state.selectedControl == "close")
        }
        .padding(16)
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if cloud == .gcp {
                infoRow("CLI", state.cliVersion.isEmpty ? "Checking…" : state.cliVersion)
                infoRow("Container", state.currentVersion.isEmpty ? "Checking…" : state.currentVersion)
                infoRow("Channel", isLite ? "Lite" : "Full")
                infoRow("Image", state.currentImage.isEmpty ? "Checking…" : state.currentImage)
                note("LocalCloud ships all 23 GCP services in one image, so upgrading or reinstalling updates them together. Your data volume is kept.")
            } else {
                infoRow("Version", state.currentVersion.isEmpty ? "Checking…" : state.currentVersion)
                infoRow("Image", state.currentImage.isEmpty ? "Checking…" : state.currentImage)
                note("LocalStack ships all 35 AWS services in one image. Newer LocalStack images may require a LocalStack auth token; a failed upgrade rolls back to the previous image automatically.")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1))
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
    }

    private var updateBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Updates")
                        .font(.system(size: 12, weight: .semibold))
                    Text(state.latestTag.map { "Latest on Docker Hub: \($0)" } ?? "Check Docker Hub for the newest image tag.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    trigger("check")
                } label: {
                    if state.checking {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Checking…")
                        }
                    } else {
                        Label("Check for updates", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(state.checking || model.busy)
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .vimFocusRing(state.selectedControl == "check")
            }
            if let message = state.checkMessage {
                Label(message, systemImage: state.checkFailed ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(state.checkFailed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var examples: String {
        if cloud == .gcp {
            return "Examples: \(RuntimeRegistry.defaultLocalCloudImage.split(separator: ":").last ?? "lite"), 0.1.20-lite, 0.1.20, latest. Pulls the image, restarts LocalCloud, and rolls back if it fails."
        }
        return "Examples: 4.14.0, latest, 4.13.0. Pulls the image, recreates LocalStack, and rolls back if it fails."
    }

    private var versionBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Use a specific version")
                .font(.system(size: 12, weight: .semibold))
            HStack(spacing: 8) {
                HStack(spacing: 1) {
                    if state.versionInput.isEmpty && !state.editingVersion {
                        Text("Tag or image reference")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(state.versionInput)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.primary)
                        if state.editingVersion {
                            Text("▏")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(state.selectedControl == "version" ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: state.selectedControl == "version" ? 2 : 1)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    state.selectedControl = "version"
                    state.editingVersion = true
                }

                Button("Apply version") {
                    trigger("apply")
                }
                .buttonStyle(.bordered)
                .disabled(state.versionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                .keyboardShortcut(.return, modifiers: .command)
                .vimFocusRing(state.selectedControl == "apply")
            }
            Text(examples)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionRow: some View {
        HStack(spacing: 10) {
            Button {
                trigger("upgrade")
            } label: {
                Label("Upgrade to latest", systemImage: "arrow.up.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy)
            .keyboardShortcut("u", modifiers: .command)
            .help("Updates the CLI (LocalCloud) and moves the runtime to the newest image, rolling back if it fails. Shortcut: ⌘U")
            .vimFocusRing(state.selectedControl == "upgrade")

            Button {
                trigger("reinstall")
            } label: {
                Label("Reinstall current image", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(model.busy)
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .help("Pulls the current image again and recreates the runtime container. Data volumes are kept. Shortcut: ⇧⌘R")
            .vimFocusRing(state.selectedControl == "reinstall")
            Spacer()
        }
    }

    private func trigger(_ control: String) {
        state.selectedControl = control
        model.activateManageControl()
    }
}

struct RuntimeManageMenu: View {
    let cloud: CloudKind
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            Button {
                model.openRuntimeManagement(cloud)
            } label: {
                Label("Manage \(cloud.runtimeName)…", systemImage: "wrench.and.screwdriver")
            }
            Divider()
            Button {
                model.checkRuntimeUpdate(cloud)
            } label: {
                Label("Check for updates", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(model.busy)
            Button {
                model.upgradeRuntime(cloud)
            } label: {
                Label("Upgrade to latest", systemImage: "arrow.up.circle")
            }
            .disabled(model.busy)
            Button {
                model.reinstallRuntime(cloud)
            } label: {
                Label("Reinstall current image", systemImage: "arrow.clockwise")
            }
            .disabled(model.busy)
            Button {
                model.openRuntimeManagement(cloud)
            } label: {
                Label("Change version…", systemImage: "tag")
            }
            .disabled(model.busy)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 24, height: 24)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .focusEffectDisabled()
        .fixedSize()
        .help("Manage \(cloud.runtimeName): updates, reinstall, version")
        .accessibilityLabel("Manage \(cloud.runtimeName)")
    }
}

func runtimeManageKeyboardSelfTest() -> Bool {
    let state = RuntimeManageState()
    state.prepare(for: .aws)
    guard state.selectedControl == "version", !state.editingVersion else { return false }
    state.moveSelection(1)
    guard state.selectedControl == "apply" else { return false }
    state.moveSelection(1)
    guard state.selectedControl == "upgrade" else { return false }
    state.moveHorizontal(1)
    guard state.selectedControl == "reinstall" else { return false }
    state.moveHorizontal(-1)
    guard state.selectedControl == "upgrade" else { return false }
    state.moveSelection(-1)
    guard state.selectedControl == "apply" else { return false }
    state.moveHorizontal(-1)
    guard state.selectedControl == "version" else { return false }
    state.moveSelection(-1)
    guard state.selectedControl == "check" else { return false }
    state.moveSelection(-1)
    guard state.selectedControl == "close" else { return false }
    state.moveSelection(-1)
    guard state.selectedControl == "close" else { return false }
    state.selectedControl = "check"
    state.moveHorizontal(1)
    guard state.selectedControl == "check" else { return false }
    state.selectedControl = "reinstall"
    state.moveSelection(1, wrap: true)
    guard state.selectedControl == "close" else { return false }
    state.selectedControl = "version"
    state.editingVersion = true
    guard state.selectedLabel.contains("editing") else { return false }
    state.editingVersion = false
    guard state.selectedLabel == "Version field" else { return false }
    return true
}

func runtimeUpgradeSelfTest() -> Bool {
    guard RuntimeRegistry.normalizeLocalStackImage("4.14.0") == "localstack/localstack:4.14.0",
          RuntimeRegistry.normalizeLocalStackImage("latest") == "localstack/localstack:latest",
          RuntimeRegistry.normalizeLocalStackImage("localstack/localstack") == "localstack/localstack:latest",
          RuntimeRegistry.normalizeLocalStackImage("hello-world:latest") == "hello-world:latest",
          RuntimeRegistry.normalizeLocalStackImage("  ") == nil else { return false }
    guard RuntimeRegistry.normalizeLocalCloudImage("lite") == "agentcloud/localcloud:lite",
          RuntimeRegistry.normalizeLocalCloudImage("0.1.20-lite") == "agentcloud/localcloud:0.1.20-lite",
          RuntimeRegistry.normalizeLocalCloudImage("0.1.20") == "agentcloud/localcloud:0.1.20",
          RuntimeRegistry.normalizeLocalCloudImage("agentcloud/localcloud:0.1.20-lite") == "agentcloud/localcloud:0.1.20-lite",
          RuntimeRegistry.normalizeLocalCloudImage("agentcloud/localcloud") == "agentcloud/localcloud:latest",
          RuntimeRegistry.normalizeLocalCloudImage("") == nil else { return false }
    guard RuntimeRegistry.sameVersion(current: "0.1.20", latest: "0.1.20-lite"),
          RuntimeRegistry.sameVersion(current: "v4.14.0", latest: "4.14.0"),
          !RuntimeRegistry.sameVersion(current: "4.14.0", latest: "2026.12.2") else { return false }

    let stackJSON = #"{"results":[{"name":"dev"},{"name":"2026.12.2-arm64"},{"name":"stable"},{"name":"2026.12.2"},{"name":"4.14.0"}]}"#.data(using: .utf8)!
    guard case .success(let stackLatest) = RuntimeRegistry.parseLocalStackLatest(stackJSON), stackLatest == "2026.12.2" else { return false }
    let cloudJSON = #"{"results":[{"name":"0.1.20-lite-arm64"},{"name":"0.1.20"},{"name":"lite"},{"name":"0.1.20-lite"},{"name":"ci"}]}"#.data(using: .utf8)!
    guard case .success(let liteLatest) = RuntimeRegistry.parseLocalCloudLatest(cloudJSON, lite: true), liteLatest == "0.1.20-lite" else { return false }
    guard case .success(let fullLatest) = RuntimeRegistry.parseLocalCloudLatest(cloudJSON, lite: false), fullLatest == "0.1.20" else { return false }
    return true
}
