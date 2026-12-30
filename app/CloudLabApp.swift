import SwiftUI
import AppKit
import Combine
import Darwin
import Foundation

// MARK: - Shell + probing

struct CmdResult {
    let exit: Int32
    let out: String
    let err: String
    let timedOut: Bool

    var ok: Bool { exit == 0 && !timedOut }

    var message: String {
        let e = err.trimmingCharacters(in: .whitespacesAndNewlines)
        if !e.isEmpty { return String(e.suffix(280)) }
        let o = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if !o.isEmpty { return String(o.suffix(280)) }
        return timedOut ? "timed out" : "exit code \(exit)"
    }
}

enum Shell {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let pathPrefix = "\(home)/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/opt/homebrew/share/google-cloud-sdk/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static let projectRoot: String = {
        if let override = ProcessInfo.processInfo.environment["CLOUDLAB_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override).standardizedFileURL.path
        }
        let bundle = Bundle.main.bundleURL
        let appDir = bundle.pathExtension == "app" ? bundle.deletingLastPathComponent() : bundle
        let parent = appDir.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: parent.appendingPathComponent("emu").path) {
            return parent.path
        }
        return "\(home)/projects/cloud_computing/cloud-lab-app"
    }()

    static var envSourceCommand: String {
        let path = "\(projectRoot)/env.sh"
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "source '\(escaped)'"
    }

    static var displayEnvSource: String {
        if projectRoot == "\(home)/projects/cloud_computing/cloud-lab-app" {
            return "source ~/projects/cloud_computing/cloud-lab-app/env.sh"
        }
        let path = "\(projectRoot)/env.sh"
        return "source " + (path.contains(" ") ? "\"\(path)\"" : path)
    }

    static func env() -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        let existing = e["PATH"] ?? ""
        e["PATH"] = existing.isEmpty ? pathPrefix : "\(pathPrefix):\(existing)"
        e["HOME"] = home
        return e
    }

    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 45, env: [String: String]? = nil) -> CmdResult {
        let tmp = NSTemporaryDirectory()
        let token = UUID().uuidString
        let outURL = URL(fileURLWithPath: tmp + "cloudlab-\(token).out")
        let errURL = URL(fileURLWithPath: tmp + "cloudlab-\(token).err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [exe] + args
        process.environment = env ?? Self.env()
        process.standardInput = FileHandle.nullDevice
        guard let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL) else {
            return CmdResult(exit: 127, out: "", err: "could not open temp files", timedOut: false)
        }
        process.standardOutput = outHandle
        process.standardError = errHandle

        do {
            try process.run()
        } catch {
            try? outHandle.close()
            try? errHandle.close()
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
            return CmdResult(exit: 127, out: "", err: error.localizedDescription, timedOut: false)
        }

        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while process.isRunning && Date() < deadline {
            usleep(40_000)
        }
        if process.isRunning {
            timedOut = true
            process.terminate()
            usleep(250_000)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
        try? outHandle.close()
        try? errHandle.close()

        let out = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        let err = (try? String(contentsOf: errURL, encoding: .utf8)) ?? ""
        try? FileManager.default.removeItem(at: outURL)
        try? FileManager.default.removeItem(at: errURL)
        return CmdResult(exit: timedOut ? 124 : process.terminationStatus, out: out, err: err, timedOut: timedOut)
    }
}

func portOpen(_ port: Int) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    if fd < 0 { return false }
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = in_port_t(UInt16(port).bigEndian)
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let result = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    return result == 0
}

// MARK: - Models

enum ComponentState: String {
    case running, stopped, starting, blocked, notInstalled, error, unknown

    var label: String {
        switch self {
        case .running: return "Running"
        case .stopped: return "Stopped"
        case .starting: return "Starting"
        case .blocked: return "Needs Docker"
        case .notInstalled: return "Not installed"
        case .error: return "Error"
        case .unknown: return "Unknown"
        }
    }

    var color: Color {
        switch self {
        case .running, .stopped, .unknown: return Palette.neutral
        case .starting, .blocked, .notInstalled, .error: return Palette.alert
        }
    }
}

struct ColimaStatus {
    var installed = false
    var running = false
    var cpus = 0
    var memory = 0
    var disk = 0
    var arch = ""
    var runtime = ""
    var detail = "Checking…"
}

struct DockerStatus {
    var reachable = false
    var version = ""
    var arch = ""
    var detail = "Checking…"
    var error = ""
    var engine = ""   // "Colima", "Docker Desktop", or "" when unknown/unreachable
}

enum DockerEngine {
    static let dockerDesktopApp = "/Applications/Docker.app"

    /// True when the Docker Desktop application bundle exists on this Mac.
    static func dockerDesktopInstalled() -> Bool {
        FileManager.default.fileExists(atPath: dockerDesktopApp, isDirectory: nil)
    }

    /// Name of the engine backing a reachable Docker CLI ("Colima",
    /// "Docker Desktop", or "" when it cannot be determined).
    static func detect(env: [String: String]) -> String {
        let ctx = Shell.run("docker", ["context", "show"], timeout: 4, env: env)
            .out.trimmingCharacters(in: .whitespacesAndNewlines)
        if ctx.contains("colima") { return "Colima" }
        if ctx.contains("desktop") { return "Docker Desktop" }
        let os = Shell.run("docker", ["info", "--format", "{{.OperatingSystem}}"], timeout: 4, env: env)
            .out.trimmingCharacters(in: .whitespacesAndNewlines)
        if os.lowercased().contains("docker desktop") { return "Docker Desktop" }
        if os.lowercased().contains("colima") { return "Colima" }
        if ctx.isEmpty && !dockerDesktopInstalled() { return "" }
        return ""
    }
}

struct ServiceChip: Identifiable {
    let name: String
    let port: Int
    let sublabel: String
    let open: Bool
    var id: String { name }
}

struct LocalCloudStatus {
    var provider: GCPRuntime = .floci
    var installed = false
    var state: ComponentState = .unknown
    var gatewayUp = false
    var image = ""
    var serviceCount = 0
    var detail = "Checking…"
    var version = ""
    var chips: [ServiceChip] = []
    var containerHealth = ""
    var exitCode: Int? = nil
    var oomKilled = false
    var finishedAt = ""
}

struct LocalStackStatus {
    var provider: AWSRuntime = .floci
    var installed = false
    var containerExists = false
    var state: ComponentState = .unknown
    var containerHealth = ""
    var image = ""
    var availableServices = 0
    var version = ""
    var detail = "Checking…"
    var chips: [ServiceChip] = []
    var exitCode: Int = 0
    var oomKilled = false
    var finishedAt = ""
}

struct Snapshot {
    var colima = ColimaStatus()
    var docker = DockerStatus()
    var gcp = LocalCloudStatus()
    var aws = LocalStackStatus()
    var capturedAt = Date()
}

enum Probe {
    static let gcpChipDefs: [(String, Int)] = [
        ("Gateway", 5380), ("GCS", 5382), ("Pub/Sub", 5383), ("Firestore", 5384),
        ("Bigtable", 5385), ("Spanner", 5386), ("BigQuery", 5388), ("Redis", 5390),
        ("Cloud SQL", 5391), ("MySQL", 5406)
    ]

    static let awsChipDefs: [(String, String)] = [
        ("S3", "s3"), ("DynamoDB", "dynamodb"), ("SQS", "sqs"), ("SNS", "sns"),
        ("Lambda", "lambda"), ("IAM", "iam"), ("EC2", "ec2"), ("CloudFormation", "cloudformation"),
        ("KMS", "kms"), ("Secrets", "secretsmanager")
    ]

    static let flociGcpChipDefs: [(String, String)] = [
        ("GCS", "gcs"), ("Pub/Sub", "pubsub"), ("Firestore", "firestore"), ("BigQuery", "bigquery"),
        ("Cloud SQL", "cloudsql"), ("Cloud Run", "cloudrun"), ("GKE", "gke"), ("Cloud Functions", "cloudfunctions"),
        ("Cloud Tasks", "cloudtasks"), ("Scheduler", "scheduler"), ("Secret Manager", "secretmanager"),
        ("KMS", "kms"), ("Logging", "logging"), ("Monitoring", "monitoring"), ("IAM", "iam"),
        ("Datastore", "datastore"), ("Eventarc", "eventarc"), ("Firebase Auth", "firebaseauth"),
        ("Cloud DNS", "clouddns"), ("Compute", "compute"), ("Bigtable", "bigtable"),
        ("Resource Manager", "resourcemanager")
    ]

    static let flociAWSChipDefs: [(String, String)] = [
        ("S3", "s3"), ("DynamoDB", "dynamodb"), ("SQS", "sqs"), ("SNS", "sns"),
        ("Lambda", "lambda"), ("API Gateway", "apigateway"), ("Cognito", "cognito-idp"), ("IAM", "iam"),
        ("EC2", "ec2"), ("ECS", "ecs"), ("EKS", "eks"), ("RDS", "rds"),
        ("CloudFormation", "cloudformation"), ("EventBridge", "events"), ("KMS", "kms"),
        ("Secrets", "secretsmanager"), ("SSM", "ssm"), ("CloudFront", "cloudfront"),
        ("Step Functions", "states"), ("Athena", "athena"), ("Glue", "glue"), ("Bedrock", "bedrock")
    ]

    static func collect(env: [String: String] = Shell.env(), gcpProvider: GCPRuntime = .floci, awsProvider: AWSRuntime = .floci) -> Snapshot {
        let colima = collectColima(env: env)
        let docker = collectDocker(env: env, colima: colima)
        var snap = Snapshot()
        snap.colima = colima
        snap.docker = docker
        snap.gcp = collectGCP(env: env, colima: colima, docker: docker, provider: gcpProvider)
        snap.aws = collectAWS(env: env, docker: docker, provider: awsProvider)
        return snap
    }

    private static func parseJSONObjects(_ data: Data) -> [[String: Any]] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let arr = obj as? [[String: Any]] { return arr }
        if let dict = obj as? [String: Any] { return [dict] }
        return []
    }

    private static func formatBytes(_ b: Int) -> String {
        guard b > 0 else { return "?" }
        let gb = Double(b) / 1_073_741_824.0
        if gb >= 1 {
            return gb == gb.rounded() ? String(format: "%.0f GB", gb) : String(format: "%.1f GB", gb)
        }
        return String(format: "%.0f MB", Double(b) / 1_048_576.0)
    }

    static func collectColima(env: [String: String]) -> ColimaStatus {
        var s = ColimaStatus()
        let r = Shell.run("colima", ["list", "--json"], timeout: 10, env: env)
        guard r.ok, let data = r.out.data(using: .utf8) else {
            s.installed = r.exit != 127
            s.detail = s.installed ? "Could not read Colima status: \(r.message)" : "Colima CLI not found"
            return s
        }
        s.installed = true
        let objects = parseJSONObjects(data)
        guard let o = objects.first(where: { ($0["name"] as? String) == "default" }) ?? objects.first else {
            s.detail = "No default Colima profile found"
            return s
        }
        s.running = ((o["status"] as? String) ?? "").lowercased() == "running"
        s.cpus = o["cpus"] as? Int ?? 0
        s.memory = o["memory"] as? Int ?? 0
        s.disk = o["disk"] as? Int ?? 0
        s.arch = o["arch"] as? String ?? ""
        s.runtime = o["runtime"] as? String ?? ""
        let specs = "\(s.cpus) CPU · \(formatBytes(s.memory)) RAM · \(formatBytes(s.disk)) disk · \(s.arch) · \(s.runtime)"
        s.detail = s.running ? specs : "Stopped. \(specs)"
        return s
    }

    static func collectDocker(env: [String: String], colima: ColimaStatus) -> DockerStatus {
        var s = DockerStatus()
        let r = Shell.run("docker", ["info", "--format", "{{.ServerVersion}}|{{.Architecture}}"], timeout: 8, env: env)
        if r.ok {
            let parts = r.out.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
            s.reachable = true
            s.version = parts.first ?? ""
            s.arch = parts.count > 1 ? parts[1] : ""
            s.engine = DockerEngine.detect(env: env)
            s.detail = s.engine.isEmpty
                ? "Engine \(s.version) · \(s.arch)"
                : "\(s.engine) · Engine \(s.version) · \(s.arch)"
        } else {
            s.error = r.message
            if r.exit == 127 {
                s.detail = "Docker CLI not found"
            } else if colima.running {
                s.detail = "Colima is running but the engine is not answering."
            } else if DockerEngine.dockerDesktopInstalled() {
                s.detail = "Not reachable. Start Docker Desktop (or Colima) to connect."
            } else {
                s.detail = "Not reachable. Start Colima (or install Docker Desktop) to connect."
            }
        }
        return s
    }

    static func collectGCP(env: [String: String], colima: ColimaStatus, docker: DockerStatus, provider: GCPRuntime = .floci) -> LocalCloudStatus {
        if provider == .floci {
            return collectFlociGCP(env: env, colima: colima, docker: docker)
        }
        return collectLocalCloudGCP(env: env, colima: colima, docker: docker)
    }

    private static func collectLocalCloudGCP(env: [String: String], colima: ColimaStatus, docker: DockerStatus) -> LocalCloudStatus {
        var s = LocalCloudStatus()
        s.provider = .localCloud
        s.installed = FileManager.default.isExecutableFile(atPath: "\(Shell.home)/.local/bin/localcloud")
        s.chips = gcpChipDefs.map { ServiceChip(name: $0.0, port: $0.1, sublabel: ":\($0.1)", open: false) }

        if s.installed {
            let vr = Shell.run("localcloud", ["--version"], timeout: 8, env: env)
            if vr.ok {
                let parts = vr.out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
                if parts.count >= 2 { s.version = String(parts[1]) }
            }
        }

        guard s.installed else {
            s.state = .notInstalled
            s.detail = "LocalCloud CLI not found at ~/.local/bin/localcloud"
            return s
        }

        guard docker.reachable else {
            s.state = .blocked
            s.detail = "Docker is not running. Start Colima or Docker Desktop, then start LocalCloud."
            return s
        }

        let r = Shell.run("localcloud", ["status", "--verbose"], timeout: 20, env: env)
        guard r.ok, let data = r.out.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            s.state = .stopped
            s.detail = "No LocalCloud runtime found yet. Press Start to create one."
            return s
        }

        let statusStr = (obj["status"] as? String ?? "").lowercased()
        let container = obj["container"] as? [String: Any] ?? [:]
        let containerState = (container["state"] as? String ?? "").lowercased()
        let health = (container["health"] as? String ?? "").lowercased()
        let image = container["actual_image"] as? String ?? (container["configured_image"] as? String ?? "")
        s.image = image
        s.containerHealth = health
        if let services = obj["services"] as? [String] { s.serviceCount = services.count }

        let running = statusStr == "running" || containerState == "running"
        s.gatewayUp = portOpen(5380)

        var runtimeVersion = ""
        if running {
            let vr = Shell.run("docker", ["exec", "localcloud", "sh", "-c", "cat /opt/localcloud/VERSION 2>/dev/null"], timeout: 6, env: env)
            if vr.ok {
                runtimeVersion = vr.out.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first ?? ""
            }
        }
        if runtimeVersion.isEmpty {
            let parts = image.split(separator: ":")
            if parts.count > 1 {
                let tag = String(parts.last!)
                if !tag.isEmpty, tag != "lite", tag != "full", !tag.hasPrefix("sha256") {
                    runtimeVersion = tag
                }
            }
        }
        if !runtimeVersion.isEmpty { s.version = runtimeVersion }

        if running {
            let ready = s.gatewayUp && Shell.run("curl", ["-fsS", "--max-time", "2", "http://127.0.0.1:5380/readiness"], timeout: 4, env: env).ok
            if ready {
                s.state = .running
                let count = s.serviceCount > 0 ? s.serviceCount : 23
                s.detail = "Gateway ready · \(count) services · \(s.version.isEmpty ? image : s.version)"
                s.chips = gcpChipDefs.map { ServiceChip(name: $0.0, port: $0.1, sublabel: ":\($0.1)", open: portOpen($0.1)) }
            } else {
                s.state = .starting
                s.detail = "Container is up · waiting for the gateway on :5380\n\(image)"
            }
        } else if statusStr == "stopped" || containerState == "exited" || containerState == "created" {
            let ir = Shell.run("docker", ["inspect", "localcloud", "--format", "{{json .State}}"], timeout: 8, env: env)
            if ir.ok, let d = ir.out.data(using: .utf8), let st = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                s.exitCode = st["ExitCode"] as? Int ?? 0
                s.oomKilled = st["OOMKilled"] as? Bool ?? false
                s.finishedAt = st["FinishedAt"] as? String ?? ""
            }
            let code = s.exitCode ?? 0
            if s.oomKilled || code != 0 {
                s.state = .error
                s.detail = "\(s.oomKilled ? "Killed (out of memory)" : "Exited with code \(code)") · data persists · see logs\n\(image)"
            } else {
                s.state = .stopped
                s.detail = "Stopped · gateway offline · data persists\n\(health.isEmpty ? "" : "last health: \(health) · ")\(image)"
            }
        } else {
            s.state = .stopped
            s.detail = "Stopped\n\(image)"
        }
        return s
    }

    private static func collectFlociGCP(env: [String: String], colima: ColimaStatus, docker: DockerStatus) -> LocalCloudStatus {
        var s = LocalCloudStatus()
        s.provider = .floci
        s.chips = flociGcpChipDefs.map { ServiceChip(name: $0.0, port: 4588, sublabel: "", open: false) }
        s.installed = colima.installed || docker.reachable

        guard docker.reachable else {
            s.state = .blocked
            s.detail = "Docker is not running. Start Colima or Docker Desktop, then start Floci GCP."
            return s
        }

        let r = Shell.run("docker", ["inspect", "floci-gcp"], timeout: 10, env: env)
        guard r.ok, let data = r.out.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let container = arr.first else {
            s.state = .stopped
            s.detail = "Container not created yet. Press Start to create it."
            return s
        }

        let state = container["State"] as? [String: Any] ?? [:]
        let containerStatus = (state["Status"] as? String ?? "").lowercased()
        s.containerHealth = ((state["Health"] as? [String: Any])?["Status"] as? String ?? "").lowercased()
        s.exitCode = state["ExitCode"] as? Int ?? 0
        s.oomKilled = state["OOMKilled"] as? Bool ?? false
        s.finishedAt = state["FinishedAt"] as? String ?? ""
        let config = container["Config"] as? [String: Any] ?? [:]
        s.image = config["Image"] as? String ?? ""

        if containerStatus == "running" {
            let up = portOpen(4588)
            let hr = Shell.run("curl", ["-fsS", "--max-time", "2", "http://127.0.0.1:4588/_floci/health"], timeout: 4, env: env)
            var available = Set<String>()
            var healthStatus = ""
            var version = ""
            if hr.ok, let d = hr.out.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                healthStatus = (obj["status"] as? String ?? "").lowercased()
                version = obj["version"] as? String ?? ""
                if let services = obj["services"] as? [String: Any] {
                    for (key, raw) in services {
                        let stateText: String
                        if let text = raw as? String {
                            stateText = text.lowercased()
                        } else if let dict = raw as? [String: Any], let text = dict["status"] as? String {
                            stateText = text.lowercased()
                        } else {
                            stateText = ""
                        }
                        if stateText == "running" || stateText == "available" || stateText == "enabled" || stateText == "up" {
                            available.insert(key)
                        }
                    }
                }
            }
            if version.isEmpty {
                let parts = s.image.split(separator: ":")
                version = parts.count > 1 ? String(parts.last!) : ""
            }
            s.version = version
            s.gatewayUp = up
            if up && hr.ok && healthStatus == "up" {
                s.state = .running
                s.serviceCount = available.isEmpty ? 28 : available.count
                s.detail = "\(s.serviceCount) services ready · Floci GCP \(version.isEmpty ? "" : "v\(version)") · :4588\n\(s.image)"
                s.chips = flociGcpChipDefs.map { ServiceChip(name: $0.0, port: 4588, sublabel: "", open: available.contains($0.1)) }
            } else {
                s.state = .starting
                s.detail = "Container is up · waiting for Floci GCP health on :4588\n\(s.image)"
            }
        } else if containerStatus == "restarting" {
            s.state = .starting
            s.detail = "Container is restarting…\n\(s.image)"
            let parts = s.image.split(separator: ":")
            s.version = parts.count > 1 ? String(parts.last!) : ""
        } else if s.oomKilled || (s.exitCode ?? 0) != 0 {
            s.state = .error
            s.detail = "\(s.oomKilled ? "Killed (out of memory)" : "Exited with code \(s.exitCode ?? 0)") · data persists · see logs\n\(s.image)"
            let parts = s.image.split(separator: ":")
            s.version = parts.count > 1 ? String(parts.last!) : ""
        } else {
            s.state = .stopped
            s.detail = "Stopped · data persists\n\(s.image)"
            let parts = s.image.split(separator: ":")
            s.version = parts.count > 1 ? String(parts.last!) : ""
        }
        return s
    }

    static func collectAWS(env: [String: String], docker: DockerStatus, provider: AWSRuntime = .floci) -> LocalStackStatus {
        if provider == .floci {
            return collectFlociAWS(env: env, docker: docker)
        }
        return collectLocalStackAWS(env: env, docker: docker)
    }

    private static func collectLocalStackAWS(env: [String: String], docker: DockerStatus) -> LocalStackStatus {
        var s = LocalStackStatus()
        s.provider = .localStack
        func closedChips() -> [ServiceChip] {
            awsChipDefs.map { ServiceChip(name: $0.0, port: 4566, sublabel: "", open: false) }
        }
        s.chips = closedChips()

        guard docker.reachable else {
            s.state = .blocked
            s.detail = "Docker is not running. Start Colima or Docker Desktop, then start LocalStack."
            return s
        }

        let r = Shell.run("docker", ["inspect", "localstack"], timeout: 10, env: env)
        guard r.ok, let data = r.out.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let container = arr.first else {
            s.state = .stopped
            s.detail = "Container not created yet. Press Start to create it."
            return s
        }

        s.containerExists = true
        s.installed = true
        let state = container["State"] as? [String: Any] ?? [:]
        let containerStatus = (state["Status"] as? String ?? "").lowercased()
        s.containerHealth = ((state["Health"] as? [String: Any])?["Status"] as? String ?? "").lowercased()
        s.exitCode = state["ExitCode"] as? Int ?? 0
        s.oomKilled = state["OOMKilled"] as? Bool ?? false
        s.finishedAt = state["FinishedAt"] as? String ?? ""
        let config = container["Config"] as? [String: Any] ?? [:]
        s.image = config["Image"] as? String ?? ""

        if containerStatus == "running" {
            let up = portOpen(4566)
            let hr = Shell.run("curl", ["-fsS", "--max-time", "2", "http://127.0.0.1:4566/_localstack/health"], timeout: 4, env: env)
            var available = Set<String>()
            var edition = ""
            var version = ""
            if hr.ok, let d = hr.out.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                edition = obj["edition"] as? String ?? ""
                version = obj["version"] as? String ?? ""
                if let services = obj["services"] as? [String: Any] {
                    for (k, raw) in services {
                        let state: String
                        if let text = raw as? String {
                            state = text.lowercased()
                        } else if let dict = raw as? [String: Any], let text = dict["status"] as? String {
                            state = text.lowercased()
                        } else {
                            state = ""
                        }
                        if state == "available" || state == "running" { available.insert(k) }
                    }
                    s.availableServices = available.count
                }
            }
            if version.isEmpty {
                let parts = s.image.split(separator: ":")
                version = parts.count > 1 ? String(parts.last!) : ""
            }
            s.version = version
            if up && hr.ok {
                s.state = .running
                let editionText = edition.isEmpty ? "" : "\(edition.prefix(1).uppercased())\(edition.dropFirst()) · "
                s.detail = "\(s.availableServices) services available · \(editionText)\(version.isEmpty ? "" : "v\(version)") · :4566\n\(s.image)"
                s.chips = awsChipDefs.map { ServiceChip(name: $0.0, port: 4566, sublabel: "", open: available.contains($0.1)) }
            } else {
                s.state = .starting
                s.detail = "Container is up · waiting for the API on :4566\n\(s.image)"
            }
        } else if containerStatus == "restarting" {
            s.state = .starting
            s.detail = "Container is restarting…\n\(s.image)"
            let parts = s.image.split(separator: ":")
            s.version = parts.count > 1 ? String(parts.last!) : ""
        } else if s.oomKilled || s.exitCode != 0 {
            s.state = .error
            s.detail = "\(s.oomKilled ? "Killed (out of memory)" : "Exited with code \(s.exitCode)") · data persists · see logs\n\(s.image)"
            let parts = s.image.split(separator: ":")
            s.version = parts.count > 1 ? String(parts.last!) : ""
        } else {
            s.state = .stopped
            s.detail = "Stopped · data persists\n\(s.image)"
            let parts = s.image.split(separator: ":")
            s.version = parts.count > 1 ? String(parts.last!) : ""
        }
        return s
    }

    private static func collectFlociAWS(env: [String: String], docker: DockerStatus) -> LocalStackStatus {
        var s = LocalStackStatus()
        s.provider = .floci
        s.chips = flociAWSChipDefs.map { ServiceChip(name: $0.0, port: 4566, sublabel: "", open: false) }

        guard docker.reachable else {
            s.state = .blocked
            s.detail = "Docker is not running. Start Colima or Docker Desktop, then start Floci."
            return s
        }

        let r = Shell.run("docker", ["inspect", "floci-aws"], timeout: 10, env: env)
        guard r.ok, let data = r.out.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let container = arr.first else {
            s.state = .stopped
            s.detail = "Container not created yet. Press Start to create it."
            return s
        }

        s.containerExists = true
        s.installed = true
        let state = container["State"] as? [String: Any] ?? [:]
        let containerStatus = (state["Status"] as? String ?? "").lowercased()
        s.containerHealth = ((state["Health"] as? [String: Any])?["Status"] as? String ?? "").lowercased()
        s.exitCode = state["ExitCode"] as? Int ?? 0
        s.oomKilled = state["OOMKilled"] as? Bool ?? false
        s.finishedAt = state["FinishedAt"] as? String ?? ""
        let config = container["Config"] as? [String: Any] ?? [:]
        s.image = config["Image"] as? String ?? ""

        if containerStatus == "running" {
            let up = portOpen(4566)
            let hr = Shell.run("curl", ["-fsS", "--max-time", "2", "http://127.0.0.1:4566/_floci/health"], timeout: 4, env: env)
            var available = Set<String>()
            var healthStatus = ""
            var version = ""
            if hr.ok, let d = hr.out.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                healthStatus = (obj["status"] as? String ?? "").lowercased()
                version = obj["version"] as? String ?? ""
                if let services = obj["services"] as? [String: Any] {
                    for (key, raw) in services {
                        let stateText: String
                        if let text = raw as? String {
                            stateText = text.lowercased()
                        } else if let dict = raw as? [String: Any], let text = dict["status"] as? String {
                            stateText = text.lowercased()
                        } else {
                            stateText = ""
                        }
                        if stateText == "running" || stateText == "available" || stateText == "enabled" || stateText == "up" {
                            available.insert(key)
                        }
                    }
                }
            }
            if version.isEmpty {
                let parts = s.image.split(separator: ":")
                version = parts.count > 1 ? String(parts.last!) : ""
            }
            s.version = version
            if up && hr.ok && healthStatus == "up" {
                s.state = .running
                s.availableServices = available.count
                s.detail = "\(s.availableServices) services available · Floci v\(version) · :4566\n\(s.image)"
                s.chips = flociAWSChipDefs.map { ServiceChip(name: $0.0, port: 4566, sublabel: "", open: available.contains($0.1)) }
            } else {
                s.state = .starting
                s.detail = "Container is up · waiting for Floci health on :4566\n\(s.image)"
            }
        } else if containerStatus == "restarting" {
            s.state = .starting
            s.detail = "Container is restarting…\n\(s.image)"
            let parts = s.image.split(separator: ":")
            s.version = parts.count > 1 ? String(parts.last!) : ""
        } else if s.oomKilled || s.exitCode != 0 {
            s.state = .error
            s.detail = "\(s.oomKilled ? "Killed (out of memory)" : "Exited with code \(s.exitCode)") · data persists · see logs\n\(s.image)"
            let parts = s.image.split(separator: ":")
            s.version = parts.count > 1 ? String(parts.last!) : ""
        } else {
            s.state = .stopped
            s.detail = "Stopped · data persists\n\(s.image)"
            let parts = s.image.split(separator: ":")
            s.version = parts.count > 1 ? String(parts.last!) : ""
        }
        return s
    }

    static func describe(_ snap: Snapshot) -> String {
        var lines: [String] = []
        lines.append("colima: \(snap.colima.running ? "running" : "stopped") installed=\(snap.colima.installed) | \(snap.colima.detail)")
        lines.append("docker: \(snap.docker.reachable ? "reachable" : "offline") | \(snap.docker.detail)")
        lines.append("gcp: \(snap.gcp.state.rawValue) version=\(snap.gcp.version) services=\(snap.gcp.serviceCount) gateway=\(snap.gcp.gatewayUp) chipsOpen=\(snap.gcp.chips.filter { $0.open }.count) | \(snap.gcp.detail.replacingOccurrences(of: "\n", with: " / "))")
        lines.append("aws: \(snap.aws.state.rawValue) version=\(snap.aws.version) available=\(snap.aws.availableServices) chipsOpen=\(snap.aws.chips.filter { $0.open }.count) | \(snap.aws.detail.replacingOccurrences(of: "\n", with: " / "))")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Problems and diagnostics

struct Problem: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let target: LogTarget?
    let staticText: String?
}

struct ProblemScanResult {
    var problems: [Problem] = []
    var transient: [String: Date] = [:]
}

enum ProblemScan {
    static let dockerGrace: TimeInterval = 12
    static let startGrace: TimeInterval = 45

    static func run(_ snap: Snapshot, transient previous: [String: Date], now: Date = Date()) -> ProblemScanResult {
        var result = ProblemScanResult()
        var next: [String: Date] = [:]

        func elapsed(_ id: String, active: Bool, grace: TimeInterval) -> TimeInterval? {
            guard active else { return nil }
            let since = previous[id] ?? now
            next[id] = since
            let seconds = now.timeIntervalSince(since)
            return seconds >= grace ? seconds : nil
        }

        if !snap.colima.installed && !snap.docker.reachable && !DockerEngine.dockerDesktopInstalled() {
            result.problems.append(Problem(
                id: "colima-missing",
                title: "No Docker engine found",
                detail: "Cloud Lab needs Docker to run both cloud runtimes. Use Docker Desktop or Colima.",
                target: nil,
                staticText: "Neither Docker Desktop nor Colima was found.\n\nUse Docker Desktop (https://www.docker.com/products/docker-desktop/) or install Colima and the Docker CLI with Homebrew:\n  brew install colima docker\n\nThen open Cloud Lab again."
            ))
        }

        if snap.colima.running && !snap.docker.reachable,
           let seconds = elapsed("docker-down", active: true, grace: dockerGrace) {
            let raw = snap.docker.error.isEmpty ? snap.docker.detail : snap.docker.error
            result.problems.append(Problem(
                id: "docker-down",
                title: "Docker engine is not answering",
                detail: "Colima reports running, but Docker requests have been failing for \(Int(seconds))s.",
                target: nil,
                staticText: "$ docker info\n\(raw)\n\nColima is running but the Docker engine did not answer.\nRestart Colima from its card (Stop, then Start), or in a terminal:\n  colima stop && colima start"
            ))
        }
        if !snap.colima.running && DockerEngine.dockerDesktopInstalled() && !snap.docker.reachable,
           let seconds = elapsed("docker-down", active: true, grace: dockerGrace) {
            let raw = snap.docker.error.isEmpty ? snap.docker.detail : snap.docker.error
            result.problems.append(Problem(
                id: "docker-down-dd",
                title: "Docker Desktop is not answering",
                detail: "Docker Desktop appears installed but Docker requests have been failing for \(Int(seconds))s.",
                target: nil,
                staticText: "The Docker Desktop app may need to be started.\n\nEnsure Docker Desktop is open (or running), then try again.\n\nTo start Docker Desktop: open the Docker app from Applications.\n\nTo restart Colima instead: in a terminal run `colima stop && colima start`."
            ))
        }

        if snap.gcp.state == .error {
            let code = snap.gcp.exitCode ?? 0
            let stamp = snap.gcp.finishedAt.isEmpty ? String(code) : snap.gcp.finishedAt
            let name = snap.gcp.provider.displayName
            result.problems.append(Problem(
                id: "gcp-crashed-\(stamp)",
                title: snap.gcp.oomKilled ? "\(name) was killed (out of memory)" : "\(name) crashed with exit code \(code)",
                detail: "The \(name) container stopped on its own. Showing its last output.",
                target: .gcp(snap.gcp.provider),
                staticText: nil
            ))
        }

        if snap.aws.state == .error {
            let stamp = snap.aws.finishedAt.isEmpty ? String(snap.aws.exitCode) : snap.aws.finishedAt
            let name = snap.aws.provider.displayName
            result.problems.append(Problem(
                id: "aws-crashed-\(stamp)",
                title: snap.aws.oomKilled ? "\(name) was killed (out of memory)" : "\(name) crashed with exit code \(snap.aws.exitCode)",
                detail: "The \(name) container stopped on its own. Showing its last output.",
                target: .aws(snap.aws.provider),
                staticText: nil
            ))
        }

        if snap.gcp.installed && snap.gcp.state == .starting,
           let seconds = elapsed("gcp-stuck", active: true, grace: startGrace) {
            let health = snap.gcp.containerHealth.isEmpty ? "unknown" : snap.gcp.containerHealth
            let name = snap.gcp.provider.displayName
            result.problems.append(Problem(
                id: "gcp-stuck",
                title: "\(name) is not ready",
                detail: "Still starting after \(Int(seconds))s · container health: \(health) · endpoint :\(snap.gcp.provider.port) is not answering.",
                target: .gcp(snap.gcp.provider),
                staticText: nil
            ))
        }

        if snap.aws.containerExists && snap.aws.state == .starting,
           let seconds = elapsed("aws-stuck", active: true, grace: startGrace) {
            let health = snap.aws.containerHealth.isEmpty ? "unknown" : snap.aws.containerHealth
            let name = snap.aws.provider.displayName
            result.problems.append(Problem(
                id: "aws-stuck",
                title: "\(name) is not ready",
                detail: "Still starting after \(Int(seconds))s · container health: \(health) · endpoint :\(snap.aws.provider.port) is not answering.",
                target: .aws(snap.aws.provider),
                staticText: nil
            ))
        }

        result.transient = next
        return result
    }
}

func problemScanSelfTest() -> Bool {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var snap = Snapshot()
    snap.colima.installed = true
    snap.colima.running = true
    snap.docker.reachable = true
    snap.gcp.installed = true
    snap.gcp.state = .starting

    var r = ProblemScan.run(snap, transient: [:], now: t0)
    guard r.problems.isEmpty else { return false }

    r = ProblemScan.run(snap, transient: r.transient, now: t0.addingTimeInterval(46))
    guard r.problems.contains(where: { $0.id == "gcp-stuck" && $0.target == .gcp(.floci) }) else { return false }

    snap.gcp.state = .running
    r = ProblemScan.run(snap, transient: r.transient, now: t0.addingTimeInterval(50))
    guard r.problems.isEmpty, r.transient.isEmpty else { return false }

    snap.aws.containerExists = true
    snap.aws.state = .error
    snap.aws.exitCode = 137
    snap.aws.finishedAt = "2026-01-01T00:00:00Z"
    r = ProblemScan.run(snap, transient: [:], now: t0)
    guard r.problems.contains(where: { $0.id.hasPrefix("aws-crashed-") && $0.target == .aws(.floci) }) else { return false }

    snap.docker.reachable = false
    r = ProblemScan.run(snap, transient: [:], now: t0)
    guard !r.problems.contains(where: { $0.id == "docker-down" }) else { return false }
    r = ProblemScan.run(snap, transient: r.transient, now: t0.addingTimeInterval(13))
    guard r.problems.contains(where: { $0.id == "docker-down" }) else { return false }

    snap = Snapshot()
    snap.colima.installed = true
    snap.colima.running = true
    snap.docker.reachable = true
    snap.gcp.installed = true
    snap.gcp.state = .running
    snap.aws.containerExists = true
    snap.aws.state = .running
    r = ProblemScan.run(snap, transient: [:], now: t0)
    return r.problems.isEmpty
}

// MARK: - Actions

typealias CommandStep = (exe: String, args: [String], timeout: TimeInterval)

enum Scripts {
    static func terminalLauncher(root: String, awsLabel: String, gcpLabel: String, gcpPort: Int) -> String {
        """
        #!/bin/zsh
        # Interactive shell with the local emulator environment loaded (Cloud Lab "New terminal").
        \(Shell.envSourceCommand) || exit 1
        echo "Cloud Lab shell: AWS -> \(awsLabel) http://127.0.0.1:4566 · GCP -> \(gcpLabel) http://127.0.0.1:\(gcpPort)"
        echo "Run 'exit' to leave the emulator environment."
        exec /bin/zsh -i
        """
    }
}

enum ResetTarget: Equatable {
    case gcp(GCPRuntime), aws(AWSRuntime)

    var title: String {
        switch self {
        case .gcp(.localCloud): return "Reset LocalCloud project data?"
        case .gcp(.floci): return "Reset Floci GCP data?"
        case .aws(.localStack): return "Reset LocalStack data?"
        case .aws(.floci): return "Reset Floci data?"
        }
    }

    var message: String {
        switch self {
        case .gcp(.localCloud):
            return "Replaces the local-gcp-project buckets, topics, tables, and databases with a fresh seeded project. The container and its Docker volume stay. This cannot be undone."
        case .gcp(.floci):
            return "Removes the floci-gcp container and deletes its floci_gcp_data volume, including all buckets, topics, documents, tables, and secrets. Next Start creates a fresh Floci GCP. This cannot be undone."
        case .aws(.localStack):
            return "Removes the localstack container and deletes its localstack_data volume, including all buckets, tables, queues, and functions. Next Start creates a fresh LocalStack. This cannot be undone."
        case .aws(.floci):
            return "Removes the floci-aws container and deletes its floci_aws_data volume, including all buckets, tables, queues, functions, and request logs. Next Start creates a fresh Floci. This cannot be undone."
        }
    }
}

// MARK: - App model

@MainActor
final class AppModel: ObservableObject {
    @Published var snapshot: Snapshot?
    @Published var theme: AppTheme = AppTheme.load()
    @Published var gcpProvider: GCPRuntime = .floci
    @Published var awsProvider: AWSRuntime = .floci
    private var providerConfig = ProviderConfig()
    private var refreshing = false
    @Published var busy = false
    @Published var busyLabel = ""
    @Published var message: String? { didSet { scheduleMessageDismissIfNeeded() } }
    @Published var messageIsError = false { didSet { scheduleMessageDismissIfNeeded() } }
    private var dismissMessageTask: DispatchWorkItem?
    @Published var showLogs = false
    @Published var showResources = false
    @Published var showProjects = false
    @Published var projects: [ProjectLink] = []
    @Published var activities: [ActivityEvent] = []
    @Published var logsTitle = ""
    @Published var logsSubtitle = "Last 250 lines"
    @Published var logsText = ""
    @Published var logsLoading = false
    @Published var problems: [Problem] = []
    @Published var errorLogsTitle: String?
    @Published var pendingReset: ResetTarget?
    @Published var showKeyboardHelp = false
    @Published var showGCPServices = false
    @Published var showAWSServices = false
    @Published var keyboardSelected: String?
    @Published var manageRuntime: CloudKind?
    @Published var logsSelected: String?
    @Published var resetSelected: String = "cancel"

    let resourceSheet = ResourceSheetState()
    let runtimeManage = RuntimeManageState()
    let projectSheet = ProjectLinksState()
    var keyboardFrames: [String: CGRect] = [:]
    private var manageLastGAt: Date?
    private var projectLastGAt: Date?
    private var activityFetching = false
    private var gcpServiceCounts: [String: Int] = [:]

    private var errorLogsText = ""
    private var transientSince: [String: Date] = [:]
    private var autoShownProblems = Set<String>()
    private var logsToken = UUID()
    private var timer: AnyCancellable?
    private var keyMonitor: Any?
    private var pendingGAt: Date?

    let env = Shell.env()

    init() {
        Palette.current = theme.palette
        if UserDefaults.standard.string(forKey: AppTheme.storageKey) == AppTheme.legacyMochaMutedRawValue {
            UserDefaults.standard.set(theme.rawValue, forKey: AppTheme.storageKey)
        }
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        let loaded = ProviderStore.load()
        providerConfig = loaded
        gcpProvider = loaded.gcp
        awsProvider = loaded.aws
        projects = ProjectLinkStore.load()
        refresh()
        timer = Timer.publish(every: 2.5, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handleKeyEvent(event) }
        }
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    var colima: ColimaStatus { snapshot?.colima ?? ColimaStatus() }
    var docker: DockerStatus { snapshot?.docker ?? DockerStatus() }
    var gcp: LocalCloudStatus { snapshot?.gcp ?? LocalCloudStatus() }
    var aws: LocalStackStatus { snapshot?.aws ?? LocalStackStatus() }

    var gcpActive: Bool { gcp.state == .running || gcp.state == .starting }
    var awsActive: Bool { aws.state == .running || aws.state == .starting }
    var anyActive: Bool { colima.running || docker.reachable || gcpActive || awsActive }
    var everythingRunning: Bool { docker.reachable && gcp.state == .running && aws.state == .running }

    var overallText: String {
        if everythingRunning { return "Everything running" }
        if anyActive { return "Partly running" }
        return "Everything stopped"
    }

    var overallColor: Color {
        if everythingRunning { return Palette.accent }
        if anyActive { return Palette.alert }
        return Palette.neutral
    }

    var versionsText: String {
        var parts: [String] = []
        if !gcp.version.isEmpty { parts.append("\(gcpProvider.displayName) \(gcp.version)") }
        if !aws.version.isEmpty { parts.append("\(awsProvider.displayName) \(aws.version)") }
        return parts.joined(separator: "  ·  ")
    }

    func refresh() {
        guard !refreshing, !busy else { return }
        refreshing = true
        let gcpProvider = self.gcpProvider
        let awsProvider = self.awsProvider
        let env = self.env
        DispatchQueue.global(qos: .userInitiated).async {
            let snap = Probe.collect(env: env, gcpProvider: gcpProvider, awsProvider: awsProvider)
            DispatchQueue.main.async {
                self.snapshot = snap
                self.refreshing = false
                self.evaluateProblems(snap)
                self.loadActivity(snapshot: snap)
            }
        }
    }

    private func loadActivity(snapshot: Snapshot) {
        guard !activityFetching else { return }
        let gcpRunning = snapshot.gcp.state == .running
        let awsRunning = snapshot.aws.state == .running && snapshot.docker.reachable
        guard gcpRunning || awsRunning else { return }
        activityFetching = true
        let env = self.env
        DispatchQueue.global(qos: .utility).async {
            let sample = ActivityProbe.collect(env: env, snapshot: snapshot)
            DispatchQueue.main.async {
                self.activityFetching = false
                self.ingestActivity(sample)
            }
        }
    }

    private func ingestActivity(_ sample: ActivitySample) {
        var incoming = sample.events
        let fallbackServices: Set<String> = ["firestore", "bigtable", "memorystore"]
        if !sample.gcpServiceCounts.isEmpty {
            if !gcpServiceCounts.isEmpty {
                for (id, count) in sample.gcpServiceCounts where fallbackServices.contains(id) {
                    let previous = gcpServiceCounts[id] ?? count
                    let delta = count - previous
                    guard delta > 0 else { continue }
                    let service = ActivityNames.gcpService(id)
                    incoming.append(ActivityEvent(
                        id: "gcp-count|\(id)|\(count)",
                        cloud: .gcp,
                        serviceID: id,
                        service: service,
                        operation: delta == 1 ? "Request" : "\(delta) requests",
                        status: nil,
                        timestamp: Date(),
                        detail: "\(service) request counter increased by \(delta)"
                    ))
                }
            }
            gcpServiceCounts = sample.gcpServiceCounts
        }
        guard !incoming.isEmpty else { return }
        var byID = Dictionary(uniqueKeysWithValues: activities.map { ($0.id, $0) })
        var changed = false
        for event in incoming where byID[event.id] == nil {
            byID[event.id] = event
            changed = true
        }
        guard changed else { return }
        activities = Array(byID.values.sorted { $0.timestamp > $1.timestamp }.prefix(120))
    }

    func recentActivities(for cloud: CloudKind, limit: Int = 4) -> [ActivityEvent] {
        Array(activities.filter { $0.cloud == cloud }.prefix(limit))
    }

    // MARK: - Project links

    func openProjectLinks(new: Bool = false) {
        guard manageRuntime == nil, !showResources, !showLogs else { return }
        showKeyboardHelp = false
        projectSheet.prepare(projects: projects, startNew: new || projects.isEmpty)
        showProjects = true
    }

    func closeProjects() {
        projectSheet.editingField = nil
        showProjects = false
    }

    func beginNewProjectLink() {
        projectLastGAt = nil
        projectSheet.startNewLink(clearSelection: true)
    }

    func selectProjectLink(_ id: UUID) {
        projectLastGAt = nil
        guard let link = projects.first(where: { $0.id == id }) else { return }
        projectSheet.select(link)
    }

    func editProjectField(_ field: String) {
        projectLastGAt = nil
        projectSheet.focus = .editor
        projectSheet.selectedControl = field
        projectSheet.editingField = field
        projectSheet.errorMessage = nil
        projectSheet.statusMessage = nil
    }

    func selectProjectCloud(_ cloud: ProjectCloud) {
        projectLastGAt = nil
        projectSheet.focus = .editor
        projectSheet.selectedControl = "cloud"
        projectSheet.editingField = nil
        projectSheet.draftCloud = cloud
        projectSheet.errorMessage = nil
        projectSheet.statusMessage = nil
    }

    func activateProjectControl(_ control: String? = nil) {
        guard showProjects else { return }
        let state = projectSheet
        if let control {
            state.focus = .editor
            state.selectedControl = control
            state.editingField = nil
        }
        guard state.focus == .editor else { return }
        switch state.selectedControl {
        case "name":
            state.editingField = "name"
            state.errorMessage = nil
            state.statusMessage = nil
        case "url":
            state.editingField = "url"
            state.errorMessage = nil
            state.statusMessage = nil
        case "cloud":
            state.cycleCloud()
        case "save":
            saveProjectFromSheet()
        case "delete":
            deleteProjectFromSheet()
        default:
            break
        }
    }

    private func saveProjectFromSheet() {
        let state = projectSheet
        guard let normalized = ProjectLinkStore.normalizeURL(state.draftURL) else {
            state.errorMessage = "Enter a valid URL, for example http://localhost:8501."
            state.statusMessage = nil
            return
        }
        let rawName = state.draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = rawName.isEmpty ? ProjectLinkStore.defaultName(for: normalized) : rawName
        let cloud = state.draftCloud
        let editingID = state.editingID
        var updated = projects
        let savedID: UUID
        if let editingID, let index = updated.firstIndex(where: { $0.id == editingID }) {
            updated[index].name = name
            updated[index].url = normalized
            updated[index].cloud = cloud
            savedID = editingID
        } else {
            let link = ProjectLink(name: name, url: normalized, cloud: cloud)
            updated.append(link)
            savedID = link.id
        }
        if let error = ProjectLinkStore.save(updated) {
            state.errorMessage = "Could not save links: \(error)"
            state.statusMessage = nil
            return
        }
        projects = updated
        if let saved = updated.first(where: { $0.id == savedID }) {
            state.finishSave(saved, wasEditing: editingID != nil)
        }
    }

    private func deleteProjectFromSheet() {
        let state = projectSheet
        let targetID = state.editingID ?? state.selectedLinkID
        guard let targetID, let index = projects.firstIndex(where: { $0.id == targetID }) else { return }
        var updated = projects
        updated.remove(at: index)
        if let error = ProjectLinkStore.save(updated) {
            state.errorMessage = "Could not save links: \(error)"
            state.statusMessage = nil
            return
        }
        projects = updated
        let next = updated.isEmpty ? nil : updated[min(index, updated.count - 1)]
        state.finishDelete(next: next)
    }

    func openProjectLink(_ link: ProjectLink) {
        guard let url = link.parsedURL else {
            message = "Invalid project link: \(link.url)"
            messageIsError = true
            return
        }
        if !NSWorkspace.shared.open(url) {
            message = "Could not open \(link.url)"
            messageIsError = true
        }
    }

    private func selectAdjacentProject(_ delta: Int) {
        guard let id = projectSheet.moveListSelection(delta: delta, projects: projects) else { return }
        guard let link = projects.first(where: { $0.id == id }) else { return }
        projectSheet.select(link)
    }

    private func handleProjectsKey(_ event: NSEvent) -> SheetKeyOutcome {
        guard showProjects else { return .pass }
        let state = projectSheet
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        let chars = event.characters ?? ""
        let keyCode = event.keyCode
        let shift = event.modifierFlags.contains(.shift)

        if state.editingField != nil && mods == .command && (event.charactersIgnoringModifiers ?? "").lowercased() == "v" {
            if let pasted = NSPasteboard.general.string(forType: .string) {
                let cleaned: String
                if state.editingField == "url" {
                    cleaned = pasted.replacingOccurrences(of: "\n", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    cleaned = pasted.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !cleaned.isEmpty { state.appendText(cleaned) }
            }
            return .handled
        }
        if !mods.isEmpty { return .pass }

        if state.editingField != nil {
            if keyCode == 53 { state.editingField = nil; return .handled }
            if keyCode == 36 || keyCode == 76 { state.editingField = nil; return .handled }
            if keyCode == 51 || keyCode == 117 { state.deleteLastCharacter(); return .handled }
            if keyCode == 48 {
                state.editingField = nil
                state.moveEditorSelection(shift ? -1 : 1)
                return .handled
            }
            if keyCode == 125 { state.editingField = nil; state.moveEditorSelection(1); return .handled }
            if keyCode == 126 { state.editingField = nil; state.moveEditorSelection(-1); return .handled }
            if !chars.isEmpty && chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                state.appendText(chars)
            }
            return .handled
        }

        if keyCode == 53 {
            projectLastGAt = nil
            if state.focus == .editor {
                state.focus = .list
                state.statusMessage = nil
                return .handled
            }
            return .close
        }

        if state.focus == .list {
            if keyCode == 48 {
                projectLastGAt = nil
                state.focus = .editor
                state.selectedControl = "name"
                return .handled
            }
            if keyCode == 36 || keyCode == 76 || keyCode == 49 || chars == " " || chars == "\r" {
                projectLastGAt = nil
                if let id = state.selectedLinkID, let link = projects.first(where: { $0.id == id }) {
                    openProjectLink(link)
                }
                return .handled
            }
            if keyCode == 125 { projectLastGAt = nil; selectAdjacentProject(1); return .handled }
            if keyCode == 126 { projectLastGAt = nil; selectAdjacentProject(-1); return .handled }
            if keyCode == 124 {
                projectLastGAt = nil
                state.focus = .editor
                state.selectedControl = "name"
                return .handled
            }
            if keyCode == 123 { projectLastGAt = nil; return .handled }
            switch chars {
            case "j":
                projectLastGAt = nil
                selectAdjacentProject(1)
            case "k":
                projectLastGAt = nil
                selectAdjacentProject(-1)
            case "G":
                projectLastGAt = nil
                if let last = projects.last { state.select(last) }
            case "g":
                let now = Date()
                if let last = projectLastGAt, now.timeIntervalSince(last) < 1.0 {
                    projectLastGAt = nil
                    if let first = projects.first { state.select(first) }
                } else {
                    projectLastGAt = now
                }
            case "e":
                projectLastGAt = nil
                if state.selectedLinkID != nil {
                    state.focus = .editor
                    state.selectedControl = "name"
                    state.editingField = nil
                }
            case "n":
                projectLastGAt = nil
                state.startNewLink(clearSelection: true)
            case "o":
                projectLastGAt = nil
                if let id = state.selectedLinkID, let link = projects.first(where: { $0.id == id }) {
                    openProjectLink(link)
                }
            case "l":
                projectLastGAt = nil
                state.focus = .editor
                state.selectedControl = "name"
            default:
                projectLastGAt = nil
            }
            return .handled
        }

        // Editor focus
        if keyCode == 48 || keyCode == 125 { projectLastGAt = nil; state.moveEditorSelection(1); return .handled }
        if keyCode == 126 { projectLastGAt = nil; state.moveEditorSelection(-1); return .handled }
        if keyCode == 123 { projectLastGAt = nil; state.moveEditorHorizontal(-1); return .handled }
        if keyCode == 124 { projectLastGAt = nil; state.moveEditorHorizontal(1); return .handled }
        if keyCode == 36 || keyCode == 76 || keyCode == 49 || chars == " " || chars == "\r" {
            projectLastGAt = nil
            activateProjectControl()
            return .handled
        }
        switch chars {
        case "j": projectLastGAt = nil; state.moveEditorSelection(1)
        case "k": projectLastGAt = nil; state.moveEditorSelection(-1)
        case "h": projectLastGAt = nil; state.moveEditorHorizontal(-1)
        case "l": projectLastGAt = nil; state.moveEditorHorizontal(1)
        case "G": projectLastGAt = nil; state.selectedControl = state.controls.last ?? "save"
        case "g":
            let now = Date()
            if let last = projectLastGAt, now.timeIntervalSince(last) < 1.0 {
                projectLastGAt = nil
                state.selectedControl = state.controls.first ?? "name"
            } else {
                projectLastGAt = now
            }
        case "/":
            projectLastGAt = nil
            state.selectedControl = "name"
            state.editingField = "name"
            state.errorMessage = nil
            state.statusMessage = nil
        case "e":
            projectLastGAt = nil
            state.focus = .list
        case "n":
            projectLastGAt = nil
            state.startNewLink(clearSelection: true)
        default:
            projectLastGAt = nil
        }
        return .handled
    }

    private func evaluateProblems(_ snap: Snapshot) {
        let scan = ProblemScan.run(snap, transient: transientSince, now: Date())
        transientSince = scan.transient
        let ids = Set(scan.problems.map(\.id))
        autoShownProblems.formIntersection(ids)
        let fresh = scan.problems.filter { !autoShownProblems.contains($0.id) }
        problems = scan.problems
        for p in fresh {
            autoShownProblems.insert(p.id)
            if !showLogs && !busy {
                showProblem(p)
            }
        }
    }

    private func step(_ exe: String, _ args: [String], _ timeout: TimeInterval = 60) -> CommandStep {
        (exe, args, timeout)
    }

    private func colimaStartSteps() -> [CommandStep] {
        ensureDockerEngineSteps()
    }

    /// Returns the commands needed to make a Docker engine reachable:
    /// Colima (if installed), Docker Desktop (if available), or nothing if
    /// an engine is already answering. Starts whichever engine is installed.
    private func ensureDockerEngineSteps() -> [CommandStep] {
        // Engine already reachable — nothing to do.
        if docker.reachable { return [] }

        // Colima installed → start it (if stopped); nothing if already running.
        if colima.installed {
            return colima.running ? [] : [step("colima", ["start", "--vz-rosetta", "--cpu", "4", "--memory", "8", "--disk", "60"], 300)]
        }

        // Docker Desktop installed → launch the app, then wait for its engine.
        if DockerEngine.dockerDesktopInstalled() {
            return [
                step("/usr/bin/open", ["-a", "Docker"], 20),
                step("/bin/bash", ["-c", "for i in $(seq 1 120); do docker info >/dev/null 2>&1 && exit 0; sleep 1; done; echo 'Docker Desktop did not start' >&2; exit 1"], 150),
            ]
        }

        // Neither Colima nor Docker Desktop installed — colima start will fail
        // informatively and surface the missing-engine problem.
        return [step("colima", ["start", "--vz-rosetta", "--cpu", "4", "--memory", "8", "--disk", "60"], 300)]
    }

    private func localStackRunStep(_ mode: String, extra: [String] = [], timeout: TimeInterval = 180) -> CommandStep {
        step("/usr/bin/python3", ["\(Shell.projectRoot)/localstack-run.py", mode] + extra, timeout)
    }

    private func flociRunStep(_ cloud: String, _ mode: String, extra: [String] = [], timeout: TimeInterval = 180) -> CommandStep {
        step("/usr/bin/python3", ["\(Shell.projectRoot)/floci-run.py", cloud, mode] + extra, timeout)
    }

    func runtimeDisplayName(for cloud: CloudKind) -> String {
        switch cloud {
        case .gcp: return gcpProvider.displayName
        case .aws: return awsProvider.displayName
        }
    }

    func runtimeRole(for cloud: CloudKind) -> String {
        switch cloud {
        case .gcp: return gcpProvider.roleLabel
        case .aws: return awsProvider.roleLabel
        }
    }

    func setTheme(_ newTheme: AppTheme) {
        Palette.current = newTheme.palette
        theme = newTheme
        UserDefaults.standard.set(newTheme.rawValue, forKey: AppTheme.storageKey)
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }

    func toggleServices(_ cloud: CloudKind) {
        switch cloud {
        case .gcp: showGCPServices.toggle()
        case .aws: showAWSServices.toggle()
        }
    }

    private func scheduleMessageDismissIfNeeded() {
        dismissMessageTask?.cancel()
        guard message != nil, !messageIsError, !busy else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.busy, !self.messageIsError else { return }
            self.message = nil
        }
        dismissMessageTask = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: item)
    }

    func runtimeSwitchLabel(for cloud: CloudKind) -> String {
        switch cloud {
        case .gcp:
            return gcpProvider == .floci ? "Switch to LocalCloud (fallback)" : "Switch to Floci GCP (primary)"
        case .aws:
            return awsProvider == .floci ? "Switch to LocalStack (fallback)" : "Switch to Floci (primary)"
        }
    }

    func switchRuntime(for cloud: CloudKind) {
        switch cloud {
        case .gcp: switchGCPProvider(gcpProvider == .floci ? .localCloud : .floci)
        case .aws: switchAWSProvider(awsProvider == .floci ? .localStack : .floci)
        }
    }

    private func perform(_ label: String, steps: [CommandStep], ignoreFailure: Bool = false, doneMessage: String? = nil) {
        guard !busy else { return }
        if steps.isEmpty {
            message = doneMessage ?? "\(label): nothing to do"
            messageIsError = false
            return
        }
        busy = true
        busyLabel = label
        message = nil
        let env = self.env
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: (step: CommandStep, result: CmdResult)?
            for s in steps {
                let r = Shell.run(s.exe, s.args, timeout: s.timeout, env: env)
                if !r.ok {
                    if failure == nil { failure = (s, r) }
                    if !ignoreFailure { break }
                }
            }
            let failureText = failure.map { AppModel.diagnostic(step: $0.step, result: $0.result) }
            DispatchQueue.main.async {
                self.busy = false
                if let f = failure, let text = failureText {
                    self.message = "\(label) failed: \(f.result.message)"
                    self.messageIsError = true
                    self.errorLogsTitle = "\(label) failed"
                    self.errorLogsText = text
                    self.logsToken = UUID()
                    self.logsTitle = "\(label) failed"
                    self.logsSubtitle = "Error output"
                    self.logsText = text
                    self.logsLoading = false
                    self.showLogs = true
                } else {
                    self.message = doneMessage ?? "\(label) complete"
                    self.messageIsError = false
                    self.errorLogsTitle = nil
                    self.errorLogsText = ""
                }
                self.refresh()
            }
        }
    }

    // Dependency actions
    func startColima() {
        perform("Start Docker engine", steps: ensureDockerEngineSteps())
    }

    func stopColima() {
        perform("Stop Colima (also stops both clouds)", steps: colima.running ? [step("colima", ["stop"], 120)] : [])
    }

    // GCP actions
    func startGCP() {
        switch gcpProvider {
        case .localCloud:
            perform("Start LocalCloud", steps: colimaStartSteps() + [step("localcloud", ["start", "--local-only", "--tail", "0"], 300)])
        case .floci:
            perform("Start Floci GCP", steps: colimaStartSteps() + [flociRunStep("gcp", "ensure")])
        }
    }

    func stopGCP() {
        guard gcpActive else { perform("Stop GCP", steps: [], doneMessage: "GCP already stopped"); return }
        switch gcpProvider {
        case .localCloud:
            perform("Stop LocalCloud", steps: [step("localcloud", ["stop"], 90)])
        case .floci:
            perform("Stop Floci GCP", steps: [flociRunStep("gcp", "stop", timeout: 90)])
        }
    }

    func restartGCP() {
        guard gcpActive else { startGCP(); return }
        switch gcpProvider {
        case .localCloud:
            perform("Restart LocalCloud", steps: [step("localcloud", ["restart", "--local-only", "--tail", "0"], 300)])
        case .floci:
            perform("Restart Floci GCP", steps: [flociRunStep("gcp", "restart")])
        }
    }

    // AWS actions
    func startAWS() {
        let ensure: CommandStep = awsProvider == .floci ? flociRunStep("aws", "ensure") : localStackRunStep("ensure")
        perform("Start \(awsProvider.displayName)", steps: colimaStartSteps() + [ensure])
    }

    func stopAWS() {
        guard awsActive else { perform("Stop AWS", steps: [], doneMessage: "AWS already stopped"); return }
        switch awsProvider {
        case .localStack:
            perform("Stop LocalStack", steps: [step("docker", ["stop", "localstack"], 60)])
        case .floci:
            perform("Stop Floci", steps: [flociRunStep("aws", "stop", timeout: 90)])
        }
    }

    func restartAWS() {
        guard aws.containerExists else { startAWS(); return }
        let restart: CommandStep = awsProvider == .floci ? flociRunStep("aws", "restart") : localStackRunStep("restart")
        perform("Restart \(awsProvider.displayName)", steps: colimaStartSteps() + [restart])
    }

    // Combined actions
    func startAll() {
        var steps = colimaStartSteps()
        steps.append(awsProvider == .floci ? flociRunStep("aws", "ensure") : localStackRunStep("ensure"))
        switch gcpProvider {
        case .localCloud:
            steps.append(step("localcloud", ["start", "--local-only", "--tail", "0"], 300))
        case .floci:
            steps.append(flociRunStep("gcp", "ensure"))
        }
        perform("Start everything", steps: steps)
    }

    // Runtime provider switching (Floci primary / LocalCloud & LocalStack fallback)
    func switchGCPProvider(_ newProvider: GCPRuntime) {
        guard !busy, newProvider != gcpProvider else { return }
        let old = gcpProvider
        providerConfig.gcp = newProvider
        if let error = ProviderStore.save(providerConfig) {
            message = "Could not save provider selection: \(error)"
            messageIsError = true
            return
        }
        gcpProvider = newProvider
        activities.removeAll { $0.cloud == .gcp }
        gcpServiceCounts = [:]
        var steps = colimaStartSteps()
        if gcpActive {
            switch old {
            case .localCloud: steps.append(step("localcloud", ["stop"], 90))
            case .floci: steps.append(flociRunStep("gcp", "stop", timeout: 60))
            }
        }
        switch newProvider {
        case .localCloud:
            steps.append(step("localcloud", ["start", "--local-only", "--tail", "0"], 300))
        case .floci:
            steps.append(flociRunStep("gcp", "ensure"))
        }
        perform("Switch GCP runtime to \(newProvider.displayName)", steps: steps, doneMessage: "GCP runtime is now \(newProvider.displayName) · source env.sh again in open terminals")
    }

    func switchAWSProvider(_ newProvider: AWSRuntime) {
        guard !busy, newProvider != awsProvider else { return }
        let old = awsProvider
        providerConfig.aws = newProvider
        if let error = ProviderStore.save(providerConfig) {
            message = "Could not save provider selection: \(error)"
            messageIsError = true
            return
        }
        awsProvider = newProvider
        activities.removeAll { $0.cloud == .aws }
        var steps = colimaStartSteps()
        if awsActive {
            switch old {
            case .localStack: steps.append(step("docker", ["stop", "localstack"], 60))
            case .floci: steps.append(flociRunStep("aws", "stop", timeout: 60))
            }
        }
        steps.append(newProvider == .floci ? flociRunStep("aws", "ensure") : localStackRunStep("ensure"))
        perform("Switch AWS runtime to \(newProvider.displayName)", steps: steps, doneMessage: "AWS runtime is now \(newProvider.displayName) · source env.sh again in open terminals")
    }

    // Resource allocation
    @discardableResult
    func applyResources(_ plan: ResourcePlan) -> String? {
        guard !busy else { return "Another action is still running. Wait for it to finish." }
        let budget = ResourceBudget.current(colimaBytes: UInt64(max(0, colima.memory)))
        if let issue = plan.validationIssue(budgetMiB: budget.capMiB) { return issue }

        let hadSaved = FileManager.default.fileExists(atPath: ResourceStore.resourcesURL.path)
        let previous = ResourcePlan.load()
        if let error = ResourceStore.apply(plan: plan, env: env, gcpProvider: gcpProvider) {
            message = "Resource allocation failed: \(error)"
            messageIsError = true
            errorLogsTitle = nil
            errorLogsText = ""
            return error
        }

        let gcpNativeChanged = gcpProvider == .localCloud && (
            ResourceValues.bigqueryMemory(previous) != ResourceValues.bigqueryMemory(plan)
            || ResourceValues.memorystoreMaxMemory(previous) != ResourceValues.memorystoreMaxMemory(plan)
            || ResourceValues.cloudsqlBufferPool(previous) != ResourceValues.cloudsqlBufferPool(plan)
        )
        let gcpChanged = !hadSaved
            || previous.totalMiB(for: .gcp) != plan.totalMiB(for: .gcp)
            || previous.enabledServiceIDs(for: .gcp) != plan.enabledServiceIDs(for: .gcp)
            || gcpNativeChanged
        let awsChanged = !hadSaved
            || previous.totalMiB(for: .aws) != plan.totalMiB(for: .aws)
            || previous.enabledServiceIDs(for: .aws) != plan.enabledServiceIDs(for: .aws)

        let gcpRunning = gcpActive
        let awsRunning = awsActive && docker.reachable
        let gcpName = runtimeDisplayName(for: .gcp)
        let awsName = runtimeDisplayName(for: .aws)
        var steps: [CommandStep] = []
        if gcpRunning && gcpChanged {
            switch gcpProvider {
            case .localCloud:
                steps.append(step("localcloud", ["restart", "--local-only", "--no-pull", "--tail", "0"], 240))
            case .floci:
                steps.append(flociRunStep("gcp", "ensure", timeout: 240))
            }
        }
        if awsRunning && awsChanged {
            steps.append(awsProvider == .floci ? flociRunStep("aws", "ensure", timeout: 240) : localStackRunStep("ensure"))
        }

        let gcpNote: String
        if !gcpRunning { gcpNote = "\(gcpName) applies on next start" }
        else if gcpChanged { gcpNote = "\(gcpName) restarting" }
        else { gcpNote = "\(gcpName) unchanged" }
        let awsNote: String
        if !awsRunning { awsNote = "\(awsName) applies on next start" }
        else if awsChanged { awsNote = "\(awsName) updated" }
        else { awsNote = "\(awsName) unchanged" }
        let done = "Resource allocation applied · \(gcpNote) · \(awsNote)"

        if steps.isEmpty {
            message = done
            messageIsError = false
            refresh()
            return nil
        }
        perform("Apply resource allocation", steps: steps, doneMessage: done)
        return nil
    }

    // MARK: - Keyboard navigation

    func openResources(search: Bool = false) {
        guard manageRuntime == nil else { return }
        showKeyboardHelp = false
        if showResources {
            if search { resourceSheet.setSearchActive(true) }
            return
        }
        resourceSheet.prepareForOpen(search: search)
        showResources = true
    }

    // MARK: - Popup keyboard navigation

    func closeRuntimeManagement() {
        runtimeManage.editingVersion = false
        manageRuntime = nil
    }

    func activateManageControl() {
        guard let cloud = manageRuntime else { return }
        let state = runtimeManage
        switch state.selectedControl ?? "version" {
        case "close":
            closeRuntimeManagement()
        case "check":
            if !state.checking && !busy { checkRuntimeUpdate(cloud) }
        case "version":
            state.editingVersion = true
        case "apply":
            guard !busy else { return }
            if let error = setRuntimeVersion(cloud, state.versionInput) {
                state.checkFailed = true
                state.checkMessage = error
            } else {
                state.editingVersion = false
                manageRuntime = nil
            }
        case "upgrade":
            guard !busy else { return }
            upgradeRuntime(cloud)
            manageRuntime = nil
        case "reinstall":
            guard !busy else { return }
            reinstallRuntime(cloud)
            manageRuntime = nil
        default:
            break
        }
    }

    private func handleManageKey(_ event: NSEvent) -> SheetKeyOutcome {
        guard manageRuntime != nil else { return .pass }
        let state = runtimeManage
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        let chars = event.characters ?? ""
        let keyCode = event.keyCode
        let shift = event.modifierFlags.contains(.shift)

        if state.editingVersion && mods == .command && (event.charactersIgnoringModifiers ?? "").lowercased() == "v" {
            if let pasted = NSPasteboard.general.string(forType: .string) {
                let cleaned = pasted.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { state.versionInput += cleaned }
            }
            return .handled
        }
        if !mods.isEmpty { return .pass }

        if state.editingVersion {
            if keyCode == 53 {
                state.editingVersion = false
                return .handled
            }
            if keyCode == 36 || keyCode == 76 {
                state.editingVersion = false
                return .handled
            }
            if keyCode == 51 || keyCode == 117 {
                if !state.versionInput.isEmpty { state.versionInput.removeLast() }
                return .handled
            }
            if keyCode == 48 {
                state.editingVersion = false
                state.moveSelection(shift ? -1 : 1, wrap: true)
                return .handled
            }
            if keyCode == 125 {
                state.editingVersion = false
                state.moveSelection(1)
                return .handled
            }
            if keyCode == 126 {
                state.editingVersion = false
                state.moveSelection(-1)
                return .handled
            }
            if !chars.isEmpty && chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                state.versionInput += chars
            }
            return .handled
        }

        if keyCode == 53 { return .close }
        if keyCode == 48 {
            manageLastGAt = nil
            state.moveSelection(shift ? -1 : 1, wrap: true)
            return .handled
        }
        if keyCode == 125 {
            manageLastGAt = nil
            state.moveSelection(1)
            return .handled
        }
        if keyCode == 126 {
            manageLastGAt = nil
            state.moveSelection(-1)
            return .handled
        }
        if keyCode == 123 {
            manageLastGAt = nil
            state.moveHorizontal(-1)
            return .handled
        }
        if keyCode == 124 {
            manageLastGAt = nil
            state.moveHorizontal(1)
            return .handled
        }
        if keyCode == 36 || keyCode == 76 || keyCode == 49 || chars == " " || chars == "\r" {
            manageLastGAt = nil
            activateManageControl()
            return .handled
        }
        switch chars {
        case "/":
            manageLastGAt = nil
            state.selectedControl = "version"
            state.editingVersion = true
        case "j":
            manageLastGAt = nil
            state.moveSelection(1)
        case "k":
            manageLastGAt = nil
            state.moveSelection(-1)
        case "h":
            manageLastGAt = nil
            state.moveHorizontal(-1)
        case "l":
            manageLastGAt = nil
            state.moveHorizontal(1)
        case "g":
            let now = Date()
            if let t = manageLastGAt, now.timeIntervalSince(t) < 1.0 {
                manageLastGAt = nil
                state.selectedControl = RuntimeManageState.controlOrder.first
            } else {
                manageLastGAt = now
            }
        case "G":
            manageLastGAt = nil
            state.selectedControl = RuntimeManageState.controlOrder.last
        default:
            manageLastGAt = nil
        }
        return .handled
    }

    var logsSelectedLabel: String? {
        guard let selected = logsSelected else { return nil }
        return selected == "copy" ? "Copy" : "Close"
    }

    private func handleLogsKey(_ event: NSEvent) -> SheetKeyOutcome {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if !mods.isEmpty { return .pass }
        let keyCode = event.keyCode
        let chars = event.characters ?? ""
        let shift = event.modifierFlags.contains(.shift)
        let controls = ["copy", "close"]

        if keyCode == 53 { return .close }
        if keyCode == 48 || keyCode == 125 || keyCode == 126 || keyCode == 123 || keyCode == 124 || chars == "j" || chars == "k" || chars == "h" || chars == "l" {
            let forward: Bool
            if keyCode == 48 {
                forward = !shift
            } else if keyCode == 125 || keyCode == 124 || chars == "j" || chars == "l" {
                forward = true
            } else {
                forward = false
            }
            if let selected = logsSelected, let index = controls.firstIndex(of: selected) {
                logsSelected = controls[min(max(0, index + (forward ? 1 : -1)), controls.count - 1)]
            } else {
                logsSelected = forward ? controls.first : controls.last
            }
            return .handled
        }
        if keyCode == 36 || keyCode == 76 || keyCode == 49 || chars == " " || chars == "\r" {
            let selected = logsSelected ?? "copy"
            if selected == "close" { return .close }
            if selected == "copy" && !logsLoading && !logsText.isEmpty {
                copyLogs()
            }
            return .handled
        }
        if chars == "G" {
            logsSelected = "close"
            return .handled
        }
        if chars == "g" {
            logsSelected = "copy"
            return .handled
        }
        return .handled
    }

    var resetSelectedLabel: String {
        resetSelected == "reset" ? "Reset data" : "Cancel"
    }

    private func handleResetKey(_ event: NSEvent) -> SheetKeyOutcome {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if !mods.isEmpty { return .pass }
        let keyCode = event.keyCode
        let chars = event.characters ?? ""
        let shift = event.modifierFlags.contains(.shift)

        if keyCode == 53 { return .close }
        if keyCode == 48 || keyCode == 125 || keyCode == 126 || keyCode == 123 || keyCode == 124 || chars == "j" || chars == "k" || chars == "h" || chars == "l" {
            let towardReset: Bool
            if keyCode == 48 {
                towardReset = !shift
            } else if keyCode == 125 || keyCode == 124 || chars == "j" || chars == "l" {
                towardReset = true
            } else {
                towardReset = false
            }
            resetSelected = towardReset ? "reset" : "cancel"
            return .handled
        }
        if keyCode == 36 || keyCode == 76 || keyCode == 49 || chars == " " || chars == "\r" {
            if resetSelected == "reset" { confirmPendingReset() } else { pendingReset = nil }
            return .handled
        }
        if chars == "G" {
            resetSelected = "reset"
            return .handled
        }
        if chars == "g" {
            resetSelected = "cancel"
            return .handled
        }
        return .handled
    }

    // MARK: - Runtime management

    func openRuntimeManagement(_ cloud: CloudKind) {
        guard !busy, !showResources, !showLogs else { return }
        showKeyboardHelp = false
        let state = runtimeManage
        let providerKey = cloud == .gcp ? gcpProvider.rawValue : awsProvider.rawValue
        let name = runtimeDisplayName(for: cloud)
        state.prepare(for: cloud, providerKey: providerKey, runtimeName: name)
        let env = self.env
        let snap = snapshot
        DispatchQueue.global(qos: .userInitiated).async {
            let info = RuntimeInspector.inspect(cloud, env: env, snapshot: snap)
            let cached: String? = (cloud == .gcp && providerKey == "localcloud")
                ? RuntimeRegistry.cachedLocalCloudLatest(lite: info.image.lowercased().contains("lite"))
                : nil
            DispatchQueue.main.async {
                guard state.cloud == cloud else { return }
                state.applyInspection(info, cachedLatest: cached)
            }
        }
        manageRuntime = cloud
    }

    func checkRuntimeUpdate(_ cloud: CloudKind) {
        let state = runtimeManage
        let tracksState = state.cloud == cloud && manageRuntime == cloud
        if tracksState {
            state.checking = true
            state.checkMessage = nil
            state.checkFailed = false
        }
        let env = self.env
        let providerKey = cloud == .gcp ? gcpProvider.rawValue : awsProvider.rawValue
        let stateImage = state.cloud == cloud ? state.currentImage : ""
        let snapshotImage = cloud == .gcp ? gcp.image : aws.image
        let fallback = providerConfig.image(for: cloud)
        let image = !stateImage.isEmpty ? stateImage : (!snapshotImage.isEmpty ? snapshotImage : fallback)
        let lite = image.lowercased().contains("lite")
        DispatchQueue.global(qos: .userInitiated).async {
            let result: RuntimeLookupResult
            if cloud == .gcp {
                if providerKey == "localcloud" {
                    result = RuntimeRegistry.latestLocalCloudTag(env: env, lite: lite)
                } else {
                    result = RuntimeRegistry.latestFlociTag(repo: RuntimeRegistry.flociGCPRepo, env: env)
                }
            } else if providerKey == "localstack" {
                result = RuntimeRegistry.latestLocalStackTag(env: env)
            } else {
                result = RuntimeRegistry.latestFlociTag(repo: RuntimeRegistry.flociAWSRepo, env: env)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let tag):
                    if tracksState {
                        state.checking = false
                        state.latestTag = tag
                        state.checkFailed = false
                        state.checkMessage = state.updateMessage(latest: tag)
                    }
                    self.message = self.updateBannerText(cloud: cloud, latest: tag)
                    self.messageIsError = false
                    self.errorLogsTitle = nil
                    self.errorLogsText = ""
                case .failure(let error):
                    if tracksState {
                        state.checking = false
                        state.checkFailed = true
                        state.checkMessage = "Update check failed: \(error)"
                    }
                    self.message = "\(self.runtimeDisplayName(for: cloud)) update check failed: \(error)"
                    self.messageIsError = true
                }
            }
        }
    }

    private func updateBannerText(cloud: CloudKind, latest: String) -> String {
        let name = runtimeDisplayName(for: cloud)
        let providerKey = cloud == .gcp ? gcpProvider.rawValue : awsProvider.rawValue
        let fallback = providerConfig.image(for: cloud)
        let snapshotImage = cloud == .gcp ? gcp.image : aws.image
        let stateImage = runtimeManage.cloud == cloud ? runtimeManage.currentImage : ""
        let image = !stateImage.isEmpty ? stateImage : (!snapshotImage.isEmpty ? snapshotImage : fallback)
        let currentTag = RuntimeRegistry.tagSuffix(image)
        let current = runtimeManage.cloud == cloud ? runtimeManage.currentVersion : ""
        let upToDate = RuntimeRegistry.sameVersion(current: current, latest: latest)
            || RuntimeRegistry.sameVersion(current: currentTag, latest: latest)
            || currentTag == latest
        if cloud == .gcp && providerKey == "localcloud" {
            let channel = image.lowercased().contains("lite") ? "lite" : "full"
            return "LocalCloud latest \(channel) image: \(latest)" + (upToDate ? " · up to date" : " · update available")
        }
        if upToDate { return "\(name) is up to date (\(latest))" }
        let hint = (cloud == .aws && providerKey == "localstack")
            ? " · newer images may need a LocalStack auth token; failures roll back automatically"
            : " · failures roll back automatically"
        return "\(name) latest tag: \(latest) (current \(currentTag))\(hint)"
    }

    func upgradeRuntime(_ cloud: CloudKind) {
        guard !busy else { return }
        let name = runtimeDisplayName(for: cloud)
        var steps: [CommandStep]
        if cloud == .gcp {
            if gcpProvider == .localCloud {
                steps = [step("/usr/bin/ruby", ["\(Shell.projectRoot)/localcloud-manage.rb", "upgrade"], 900)]
            } else {
                steps = [flociRunStep("gcp", "upgrade", timeout: 900)]
            }
        } else if awsProvider == .localStack {
            steps = [localStackRunStep("upgrade", timeout: 900)]
        } else {
            steps = [flociRunStep("aws", "upgrade", timeout: 900)]
        }
        perform("Upgrade \(name)", steps: steps, doneMessage: "\(name) upgrade complete")
    }

    func reinstallRuntime(_ cloud: CloudKind) {
        guard !busy else { return }
        let name = runtimeDisplayName(for: cloud)
        var steps: [CommandStep]
        if cloud == .gcp {
            if gcpProvider == .localCloud {
                steps = [step("/usr/bin/ruby", ["\(Shell.projectRoot)/localcloud-manage.rb", "reinstall"], 900)]
            } else {
                steps = [flociRunStep("gcp", "reinstall", timeout: 900)]
            }
        } else if awsProvider == .localStack {
            steps = [localStackRunStep("reinstall", timeout: 900)]
        } else {
            steps = [flociRunStep("aws", "reinstall", timeout: 900)]
        }
        perform("Reinstall \(name)", steps: steps, doneMessage: "\(name) reinstalled")
    }

    @discardableResult
    func setRuntimeVersion(_ cloud: CloudKind, _ raw: String) -> String? {
        guard !busy else { return "Another action is still running." }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "Enter a version tag or image reference." }
        guard !value.contains(where: { $0.isWhitespace }) else { return "Version tags and image references cannot contain spaces." }
        if cloud == .gcp {
            if gcpProvider == .localCloud {
                guard let image = RuntimeRegistry.normalizeLocalCloudImage(value) else { return "Enter a LocalCloud tag such as lite, 0.1.20-lite, or a full image." }
                perform("Set LocalCloud version", steps: [
                    step("/usr/bin/ruby", ["\(Shell.projectRoot)/localcloud-manage.rb", "set-version", image], 900)
                ], doneMessage: "LocalCloud version set to \(image)")
            } else {
                guard let image = RuntimeRegistry.normalizeFlociImage(value, repo: RuntimeRegistry.flociGCPRepo) else { return "Enter a Floci GCP tag such as 0.16.0 or latest." }
                perform("Set Floci GCP version", steps: [
                    flociRunStep("gcp", "set-version", extra: [image], timeout: 900)
                ], doneMessage: "Floci GCP version set to \(image)")
            }
        } else if awsProvider == .localStack {
            guard let image = RuntimeRegistry.normalizeLocalStackImage(value) else { return "Enter a LocalStack tag such as 4.14.0 or latest." }
            perform("Set LocalStack version", steps: [
                localStackRunStep("set-version", extra: [image], timeout: 900)
            ], doneMessage: "LocalStack version set to \(image)")
        } else {
            guard let image = RuntimeRegistry.normalizeFlociImage(value, repo: RuntimeRegistry.flociAWSRepo) else { return "Enter a Floci tag such as 2.7.0 or latest." }
            perform("Set Floci version", steps: [
                flociRunStep("aws", "set-version", extra: [image], timeout: 900)
            ], doneMessage: "Floci version set to \(image)")
        }
        return nil
    }

    var keyboardSelectedLabel: String? {
        guard let sel = keyboardSelected else { return nil }
        return mainKeyboardTargets().first(where: { $0.id == sel })?.label
    }

    func mainKeyboardTargets() -> [KeyboardTarget] {
        var targets: [KeyboardTarget] = []
        targets.append(KeyboardTarget(id: "refresh", label: "Refresh status") { [weak self] in self?.refresh() })
        targets.append(KeyboardTarget(id: "menu", label: "Resource allocation") { [weak self] in self?.openResources() })
        if !busy && messageIsError, errorLogsTitle != nil {
            targets.append(KeyboardTarget(id: "errorLogs", label: "View error logs") { [weak self] in self?.showErrorLogs() })
        }
        for problem in problems {
            let label = (problem.target == nil ? "Details" : "View logs") + ": " + problem.title
            targets.append(KeyboardTarget(id: "problem.\(problem.id)", label: label) { [weak self] in self?.showProblem(problem) })
        }
        if !busy && !everythingRunning {
            targets.append(KeyboardTarget(id: "startAll", label: "Start Everything") { [weak self] in self?.startAll() })
        }
        if !busy {
            targets.append(KeyboardTarget(id: "health", label: "Health check") { [weak self] in self?.runHealthCheck() })
        }
        if !busy && anyActive {
            targets.append(KeyboardTarget(id: "stopAll", label: "Stop Everything") { [weak self] in self?.stopAll() })
        }
        if !busy {
            let gcpName = gcpProvider.displayName
            let awsName = awsProvider.displayName
            let otherGCP = gcpProvider == .floci ? GCPRuntime.localCloud : GCPRuntime.floci
            let otherAWS = awsProvider == .floci ? AWSRuntime.localStack : AWSRuntime.floci
            targets.append(KeyboardTarget(id: "gcp.provider", label: "GCP runtime: \(gcpName) · switch to \(otherGCP.displayName)") { [weak self] in self?.switchGCPProvider(otherGCP) })
            targets.append(KeyboardTarget(id: "gcp.manage", label: "Manage \(gcpName) (updates, reinstall, version)") { [weak self] in self?.openRuntimeManagement(.gcp) })
            targets.append(KeyboardTarget(id: "gcp.services", label: showGCPServices ? "Hide \(gcpName) services" : "Show \(gcpName) services") { [weak self] in self?.toggleServices(.gcp) })
            if gcpActive {
                targets.append(KeyboardTarget(id: "gcp.stop", label: "Stop \(gcpName)") { [weak self] in self?.stopGCP() })
                targets.append(KeyboardTarget(id: "gcp.restart", label: "Restart \(gcpName)") { [weak self] in self?.restartGCP() })
                if gcpProvider == .localCloud && gcp.gatewayUp {
                    targets.append(KeyboardTarget(id: "gcp.console", label: "Open LocalCloud Console") { [weak self] in self?.openConsole() })
                }
            } else if gcp.installed {
                targets.append(KeyboardTarget(id: "gcp.start", label: "Start \(gcpName)") { [weak self] in self?.startGCP() })
            }
            targets.append(KeyboardTarget(id: "gcp.logs", label: "\(gcpName) logs") { [weak self] in self?.openLogs(.gcp(self?.gcpProvider ?? .floci)) })
            if gcp.installed && docker.reachable {
                targets.append(KeyboardTarget(id: "gcp.reset", label: "Reset \(gcpName) data") { [weak self] in self?.pendingReset = .gcp(self?.gcpProvider ?? .floci) })
            }

            targets.append(KeyboardTarget(id: "aws.provider", label: "AWS runtime: \(awsName) · switch to \(otherAWS.displayName)") { [weak self] in self?.switchAWSProvider(otherAWS) })
            targets.append(KeyboardTarget(id: "aws.manage", label: "Manage \(awsName) (updates, reinstall, version)") { [weak self] in self?.openRuntimeManagement(.aws) })
            targets.append(KeyboardTarget(id: "aws.services", label: showAWSServices ? "Hide \(awsName) services" : "Show \(awsName) services") { [weak self] in self?.toggleServices(.aws) })
            if awsActive {
                targets.append(KeyboardTarget(id: "aws.stop", label: "Stop \(awsName)") { [weak self] in self?.stopAWS() })
                targets.append(KeyboardTarget(id: "aws.restart", label: "Restart \(awsName)") { [weak self] in self?.restartAWS() })
            } else {
                targets.append(KeyboardTarget(id: "aws.start", label: "Start \(awsName)") { [weak self] in self?.startAWS() })
            }
            targets.append(KeyboardTarget(id: "aws.logs", label: "\(awsName) logs") { [weak self] in self?.openLogs(.aws(self?.awsProvider ?? .floci)) })
            if aws.containerExists && docker.reachable {
                targets.append(KeyboardTarget(id: "aws.reset", label: "Reset \(awsName) data") { [weak self] in self?.pendingReset = .aws(self?.awsProvider ?? .floci) })
            }
        }
        if !busy && colima.installed {
            targets.append(KeyboardTarget(id: "colima.toggle", label: colima.running ? "Stop Colima" : "Start Colima") { [weak self] in
                guard let self else { return }
                if self.colima.running { self.stopColima() } else { self.startColima() }
            })
        }
        for link in projects {
            targets.append(KeyboardTarget(id: "project.\(link.id.uuidString)", label: "Open \(link.name)") { [weak self] in
                self?.openProjectLink(link)
            })
        }
        targets.append(KeyboardTarget(id: "projects.manage", label: projects.isEmpty ? "Add project link" : "Manage project links") { [weak self] in
            guard let self else { return }
            self.openProjectLinks(new: self.projects.isEmpty)
        })
        targets.append(KeyboardTarget(id: "terminal.new", label: "New terminal") { [weak self] in self?.openTerminal() })
        targets.append(KeyboardTarget(id: "terminal.copy", label: "Copy terminal setup command") { [weak self] in self?.copyEnv() })
        return targets
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        if showResources {
            let budget = ResourceBudget.current(colimaBytes: UInt64(max(0, colima.memory)))
            switch resourceSheet.handleKey(event, budgetMiB: budget.capMiB) {
            case .handled: return nil
            case .close:
                showResources = false
                return nil
            case .pass: return event
            }
        }
        if showProjects {
            switch handleProjectsKey(event) {
            case .handled: return nil
            case .close:
                closeProjects()
                return nil
            case .pass: return event
            }
        }

        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if showKeyboardHelp {
            if mods.isEmpty {
                let chars = event.characters ?? ""
                if event.keyCode == 53 || chars == "?" || chars == "\u{1b}" {
                    showKeyboardHelp = false
                }
                return nil
            }
            return event
        }
        if showLogs || pendingReset != nil || manageRuntime != nil {
            if manageRuntime != nil {
                switch handleManageKey(event) {
                case .handled: return nil
                case .close:
                    closeRuntimeManagement()
                    return nil
                case .pass: return event
                }
            }
            if pendingReset != nil {
                switch handleResetKey(event) {
                case .handled: return nil
                case .close:
                    pendingReset = nil
                    return nil
                case .pass: return event
                }
            }
            if showLogs {
                switch handleLogsKey(event) {
                case .handled: return nil
                case .close:
                    showLogs = false
                    return nil
                case .pass: return event
                }
            }
        }
        guard let window = NSApp.keyWindow, window.title == "Cloud Lab", window.sheetParent == nil else { return event }
        if !mods.isEmpty { return event }
        return handleMainKey(event)
    }

    private func handleMainKey(_ event: NSEvent) -> NSEvent? {
        let keyCode = event.keyCode
        let chars = event.characters ?? ""
        let shift = event.modifierFlags.contains(.shift)

        if keyCode == 53 {
            keyboardSelected = nil
            pendingGAt = nil
            return nil
        }
        if keyCode == 48 {
            pendingGAt = nil
            moveMainSelection(shift ? -1 : 1)
            return nil
        }
        if keyCode == 125 {
            pendingGAt = nil
            moveMainSelection(1)
            return nil
        }
        if keyCode == 126 {
            pendingGAt = nil
            moveMainSelection(-1)
            return nil
        }
        if keyCode == 123 {
            pendingGAt = nil
            moveMainSpatial(right: false)
            return nil
        }
        if keyCode == 124 {
            pendingGAt = nil
            moveMainSpatial(right: true)
            return nil
        }
        if keyCode == 36 || keyCode == 76 || keyCode == 49 || chars == " " || chars == "\r" {
            pendingGAt = nil
            activateKeyboardSelection()
            return nil
        }

        switch chars {
        case "/":
            pendingGAt = nil
            openResources(search: true)
        case "?":
            pendingGAt = nil
            showKeyboardHelp = true
        case "p":
            pendingGAt = nil
            openProjectLinks(new: projects.isEmpty)
        case "g":
            let now = Date()
            if let t = pendingGAt, now.timeIntervalSince(t) < 1.0 {
                pendingGAt = nil
                keyboardSelected = mainKeyboardTargets().first?.id
            } else {
                pendingGAt = now
            }
        case "G":
            pendingGAt = nil
            keyboardSelected = mainKeyboardTargets().last?.id
        case "j":
            pendingGAt = nil
            moveMainSelection(1)
        case "k":
            pendingGAt = nil
            moveMainSelection(-1)
        case "h":
            pendingGAt = nil
            moveMainSpatial(right: false)
        case "l":
            pendingGAt = nil
            moveMainSpatial(right: true)
        default:
            pendingGAt = nil
            return event
        }
        return nil
    }

    private func moveMainSelection(_ delta: Int) {
        let ids = mainKeyboardTargets().map(\.id)
        guard !ids.isEmpty else {
            keyboardSelected = nil
            return
        }
        if let sel = keyboardSelected, let index = ids.firstIndex(of: sel) {
            keyboardSelected = ids[min(max(0, index + delta), ids.count - 1)]
        } else {
            keyboardSelected = delta >= 0 ? ids.first : ids.last
        }
    }

    private func moveMainSpatial(right: Bool) {
        let ids = mainKeyboardTargets().map(\.id)
        guard !ids.isEmpty else {
            keyboardSelected = nil
            return
        }
        if let sel = keyboardSelected, ids.contains(sel),
           let next = KeyboardNav.movedSpatial(current: sel, right: right, ids: ids, frames: keyboardFrames) {
            keyboardSelected = next
        } else if keyboardSelected == nil || !ids.contains(keyboardSelected ?? "") {
            keyboardSelected = ids.first
        }
    }

    private func activateKeyboardSelection() {
        let targets = mainKeyboardTargets()
        guard let sel = keyboardSelected, let target = targets.first(where: { $0.id == sel }) else { return }
        target.action()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let ids = self.mainKeyboardTargets().map(\.id)
            if let cur = self.keyboardSelected, !ids.contains(cur) {
                self.keyboardSelected = ids.first
            }
        }
    }

    func stopAll() {
        var steps: [CommandStep] = []
        if gcpActive {
            switch gcpProvider {
            case .localCloud: steps.append(step("localcloud", ["stop"], 90))
            case .floci: steps.append(flociRunStep("gcp", "stop", timeout: 90))
            }
        }
        if awsActive {
            switch awsProvider {
            case .localStack: steps.append(step("docker", ["stop", "localstack"], 60))
            case .floci: steps.append(flociRunStep("aws", "stop", timeout: 90))
            }
        }
        if colima.running { steps.append(step("colima", ["stop"], 120)) }
        perform("Stop everything", steps: steps, ignoreFailure: true)
    }

    func confirmPendingReset() {
        guard let target = pendingReset else { return }
        pendingReset = nil
        switch target {
        case .gcp(let provider):
            activities.removeAll { $0.cloud == .gcp }
            gcpServiceCounts = [:]
            resetGCP(provider)
        case .aws(let provider):
            activities.removeAll { $0.cloud == .aws }
            resetAWS(provider)
        }
    }

    func resetGCP(_ provider: GCPRuntime? = nil) {
        switch provider ?? gcpProvider {
        case .localCloud:
            perform("Reset LocalCloud data", steps: [step("localcloud", ["reset", "--local-only"], 180)])
        case .floci:
            perform("Reset Floci GCP data", steps: [flociRunStep("gcp", "reset", timeout: 60)])
        }
    }

    func resetAWS(_ provider: AWSRuntime? = nil) {
        switch provider ?? awsProvider {
        case .localStack:
            perform("Reset LocalStack data", steps: [
                step("docker", ["rm", "-f", "localstack"], 60),
                step("docker", ["volume", "rm", "localstack_data"], 60)
            ])
        case .floci:
            perform("Reset Floci data", steps: [flociRunStep("aws", "reset", timeout: 60)])
        }
    }

    // Misc actions
    func openConsole() {
        switch gcpProvider {
        case .localCloud:
            guard let url = URL(string: "http://127.0.0.1:5380") else { return }
            NSWorkspace.shared.open(url)
        case .floci:
            guard let url = URL(string: "http://127.0.0.1:4588/_floci/info") else { return }
            NSWorkspace.shared.open(url)
        }
    }

    func openTerminal() {
        let path = "\(Shell.projectRoot)/terminal.command"
        let fm = FileManager.default
        do {
            let script = Scripts.terminalLauncher(
                root: Shell.projectRoot,
                awsLabel: awsProvider.displayName,
                gcpLabel: gcpProvider.displayName,
                gcpPort: gcpProvider.port
            )
            try script.write(toFile: path, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        } catch {
            message = "Could not prepare terminal launcher: \(error.localizedDescription)"
            messageIsError = true
            return
        }
        if NSWorkspace.shared.open(URL(fileURLWithPath: path)) {
            message = "Opened Terminal with the emulator environment"
            messageIsError = false
        } else {
            message = "Could not open Terminal"
            messageIsError = true
        }
    }

    func runHealthCheck() {
        guard !busy else { return }
        busy = true
        busyLabel = "Running health check"
        message = nil
        let snap = snapshot
        let env = self.env
        DispatchQueue.global(qos: .userInitiated).async {
            let report = AppModel.healthReport(snapshot: snap, env: env)
            DispatchQueue.main.async {
                self.busy = false
                if report.failed > 0 {
                    self.message = "Health check: \(report.failed) failed, \(report.passed) passed"
                    self.messageIsError = true
                } else if report.passed == 0 {
                    self.message = "Health check: nothing to test, both clouds are stopped"
                    self.messageIsError = false
                } else {
                    self.message = "Health check passed: \(report.passed) checks" + (report.skipped > 0 ? " · \(report.skipped) skipped" : "")
                    self.messageIsError = false
                }
                self.errorLogsTitle = nil
                self.errorLogsText = ""
                self.logsToken = UUID()
                self.logsTitle = "Health check"
                self.logsSubtitle = "End-to-end requests to your active GCP and AWS runtimes"
                self.logsText = report.text
                self.logsLoading = false
                self.showLogs = true
                self.refresh()
            }
        }
    }

    nonisolated private static func healthReport(snapshot: Snapshot?, env: [String: String]) -> (text: String, passed: Int, failed: Int, skipped: Int) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        var lines: [String] = ["Cloud Lab health check · \(df.string(from: Date()))"]
        var passed = 0, failed = 0, skipped = 0
        let prefix = Shell.envSourceCommand + " >/dev/null 2>&1 || { echo 'could not source env.sh'; exit 1; }; "

        func check(_ label: String, _ command: String) {
            let r = Shell.run("/bin/zsh", ["-c", prefix + command], timeout: 25, env: env)
            var detail = combined(r)
                .replacingOccurrences(of: "\t", with: " · ")
                .replacingOccurrences(of: "\n", with: ", ")
            if r.timedOut { detail = "timed out after 25s" }
            if detail.isEmpty { detail = r.ok ? "(none)" : "exit code \(r.exit)" }
            if detail.count > 140 { detail = String(detail.prefix(139)) + "…" }
            if r.ok { passed += 1 } else { failed += 1 }
            let padded = label.count < 24 ? label.padding(toLength: 24, withPad: " ", startingAt: 0) : label
            lines.append("  \(r.ok ? "PASS" : "FAIL")  \(padded)  \(detail)")
        }

        lines.append("")
        if let g = snapshot?.gcp {
            lines.append("GCP · \(g.provider.displayName) (:\(g.provider.port))")
            if g.state == .running {
                switch g.provider {
                case .localCloud:
                    check("Cloud Storage buckets", #"gcloud storage buckets list --format="value(name)""#)
                    check("Pub/Sub topics", #"gcloud pubsub topics list --format="value(name)" | sed "s#projects/[^/]*/topics/##""#)
                    check("Spanner instances", #"gcloud spanner instances list --format="value(name)""#)
                    check("BigQuery query", #"curl -fsS --max-time 6 "${BIGQUERY_EMULATOR_HOST%/}/bigquery/v2/projects/${GOOGLE_CLOUD_PROJECT}/queries" -H "Content-Type: application/json" -d '{"query":"SELECT 1 AS value","useLegacySql":false}' | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); print("rows=" + str(len(d.get("rows", []))))'"#)
                case .floci:
                    check("Cloud Storage buckets", #"gcloud storage buckets list --format="value(name)""#)
                    check("Pub/Sub topics", #"gcloud pubsub topics list --format="value(name)" | sed "s#projects/[^/]*/topics/##""#)
                    check("Secret Manager secrets", #"gcloud secrets list --format="value(name)" | sed "s#projects/[^/]*/secrets/##""#)
                    check("BigQuery query", #"curl -fsS --max-time 6 "${BIGQUERY_EMULATOR_HOST%/}/bigquery/v2/projects/${GOOGLE_CLOUD_PROJECT}/queries" -H "Content-Type: application/json" -d '{"query":"SELECT 1 AS value","useLegacySql":false}' | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); print("rows=" + str(len(d.get("rows", []))))'"#)
                }
            } else {
                lines.append("  SKIP  \(g.provider.displayName) is not running")
                skipped += 4
            }
        }

        lines.append("")
        if let a = snapshot?.aws {
            lines.append("AWS · \(a.provider.displayName) (:4566)")
            if a.state == .running {
                check("STS caller identity", #"aws sts get-caller-identity --query "[Account, Arn]" --output text"#)
                check("S3 buckets", #"aws s3api list-buckets --query "Buckets[].Name" --output text"#)
                check("DynamoDB tables", #"aws dynamodb list-tables --query "TableNames" --output text"#)
                check("SQS queues", #"aws sqs list-queues --query "QueueUrls" --output text"#)
            } else {
                lines.append("  SKIP  \(a.provider.displayName) is not running")
                skipped += 4
            }
        }

        lines.append("")
        if failed > 0 {
            lines.append("Result: \(failed) failed, \(passed) passed" + (skipped > 0 ? " · \(skipped) skipped (not running)" : ""))
        } else if passed + failed == 0 {
            lines.append("Result: nothing to test, both clouds are stopped")
        } else {
            lines.append("Result: all \(passed) checks passed" + (skipped > 0 ? " · \(skipped) skipped (not running)" : ""))
        }
        return (lines.joined(separator: "\n"), passed, failed, skipped)
    }

    func copyEnv() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(Shell.displayEnvSource, forType: .string)
        message = "Copied terminal setup command"
        messageIsError = false
    }

    func copyLogs() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(logsText, forType: .string)
        message = "Copied logs"
        messageIsError = false
    }

    func openLogs(_ target: LogTarget) {
        loadLogs(target, title: target.title, subtitle: "Last 250 lines")
    }

    private func loadLogs(_ target: LogTarget, title: String, subtitle: String) {
        let token = UUID()
        logsToken = token
        logsTitle = title
        logsSubtitle = subtitle
        logsText = ""
        logsLoading = true
        showLogs = true
        let env = self.env
        DispatchQueue.global(qos: .userInitiated).async {
            let text = AppModel.fetchLogs(target, env: env)
            DispatchQueue.main.async {
                guard self.logsToken == token else { return }
                self.logsText = text
                self.logsLoading = false
            }
        }
    }

    func showErrorLogs() {
        guard let title = errorLogsTitle else { return }
        logsToken = UUID()
        logsTitle = title
        logsSubtitle = "Error output"
        logsText = errorLogsText
        logsLoading = false
        showLogs = true
    }

    func showProblem(_ p: Problem) {
        if let target = p.target {
            loadLogs(target, title: "\(p.title) - logs", subtitle: "Last 250 lines")
        } else {
            logsToken = UUID()
            logsTitle = p.title
            logsSubtitle = "Details"
            logsText = p.staticText ?? p.detail
            logsLoading = false
            showLogs = true
        }
    }

    nonisolated private static func diagnostic(step: CommandStep, result: CmdResult) -> String {
        var lines: [String] = []
        lines.append("$ \(step.exe) \(step.args.joined(separator: " "))")
        lines.append(result.timedOut ? "Timed out after \(Int(step.timeout))s" : "Exit code: \(result.exit)")
        let out = result.out.trimmingCharacters(in: .whitespacesAndNewlines)
        let err = result.err.trimmingCharacters(in: .whitespacesAndNewlines)
        if !out.isEmpty {
            lines.append("")
            lines.append("--- stdout ---")
            lines.append(out)
        }
        if !err.isEmpty {
            lines.append("")
            lines.append("--- stderr ---")
            lines.append(err)
        }
        if out.isEmpty && err.isEmpty { lines.append("(no output)") }
        return lines.joined(separator: "\n")
    }

    nonisolated private static func combined(_ r: CmdResult) -> String {
        [r.out, r.err]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func fetchLogs(_ target: LogTarget, env: [String: String]) -> String {
        switch target {
        case .gcp(.localCloud):
            let primary = Shell.run("localcloud", ["logs", "--tail", "250"], timeout: 20, env: env)
            var text = combined(primary)
            if !primary.ok || text.isEmpty {
                let fallback = Shell.run("docker", ["logs", "--tail", "250", "localcloud"], timeout: 20, env: env)
                let fallbackText = combined(fallback)
                if !fallbackText.isEmpty { text = fallbackText }
            }
            if text.isEmpty { return primary.ok ? "No logs yet." : primary.message }
            return text
        case .gcp(.floci):
            let r = Shell.run("docker", ["logs", "--tail", "250", "floci-gcp"], timeout: 20, env: env)
            let text = combined(r)
            if text.isEmpty { return r.ok ? "No logs yet." : r.message }
            return text
        case .aws(.localStack):
            let r = Shell.run("docker", ["logs", "--tail", "250", "localstack"], timeout: 20, env: env)
            let text = combined(r)
            if text.isEmpty { return r.ok ? "No logs yet." : r.message }
            return text
        case .aws(.floci):
            let r = Shell.run("docker", ["logs", "--tail", "250", "floci-aws"], timeout: 20, env: env)
            let text = combined(r)
            if text.isEmpty { return r.ok ? "No logs yet." : r.message }
            return text
        }
    }
}

enum LogTarget: Equatable {
    case gcp(GCPRuntime), aws(AWSRuntime)
    var title: String {
        switch self {
        case .gcp(.localCloud): return "LocalCloud logs (GCP)"
        case .gcp(.floci): return "Floci GCP logs (GCP)"
        case .aws(.localStack): return "LocalStack logs (AWS)"
        case .aws(.floci): return "Floci logs (AWS)"
        }
    }
}

// MARK: - Shared views

struct CardStyle: ViewModifier {
    var minHeight: CGFloat = 0
    var padding: CGFloat = 16
    var borderTint: Color = Palette.border
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Palette.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(borderTint, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.02), radius: 4, x: 0, y: 1)
    }
}

extension View {
    func cardStyle(minHeight: CGFloat = 0, padding: CGFloat = 16, borderTint: Color = Palette.border) -> some View {
        modifier(CardStyle(minHeight: minHeight, padding: padding, borderTint: borderTint))
    }
}

struct StatusBadge: View {
    let state: ComponentState
    var overrideText: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(state.color).frame(width: 7, height: 7)
            Text(overrideText ?? state.label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(state.color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(state.color.opacity(0.13)))
        .fixedSize()
    }
}

struct IconBadge: View {
    let systemName: String
    let color: Color
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.opacity(0.14))
            Image(systemName: systemName)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
    }
}

struct ChipGrid: View {
    let chips: [ServiceChip]
    let tint: Color
    private let columns = [GridItem(.adaptive(minimum: 112), spacing: 6, alignment: .leading)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(chips) { chip in
                HStack(spacing: 5) {
                    Circle()
                        .fill(chip.open ? tint : Palette.textTertiary.opacity(0.45))
                        .frame(width: 5, height: 5)
                    Text(chip.name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(chip.open ? Palette.text : Palette.textTertiary)
                        .lineLimit(1)
                    if !chip.sublabel.isEmpty {
                        Spacer(minLength: 2)
                        Text(chip.sublabel)
                            .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Palette.textTertiary)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.subtleFill))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.border, lineWidth: 1))
                .help(chip.open
                      ? (chip.sublabel.isEmpty ? "\(chip.name) is available on this runtime" : "\(chip.name) is listening on 127.0.0.1:\(chip.port)")
                      : "\(chip.name) is not available")
            }
        }
    }
}

struct SectionHeader: View {
    let title: String
    var subtitle: String = ""

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.textSecondary)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.textTertiary)
            }
            Spacer()
        }
        .padding(.top, 4)
    }
}

// MARK: - Content view

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        GeometryReader { _ in
            ZStack {
                Palette.windowBackground
                    .ignoresSafeArea()

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            header
                            if model.busy || model.message != nil {
                                banner
                            }
                            if !model.problems.isEmpty {
                                problemsBanner
                            }
                            quickActions
                            SectionHeader(title: "Cloud runtimes")
                            HStack(alignment: .top, spacing: 16) {
                                LocalCloudCard()
                                LocalStackCard()
                            }
                            SectionHeader(title: "Environment")
                            EnvironmentStrip()
                            ProjectsStrip()
                            TerminalCard()
                            RecentActivityCard()
                            footer
                        }
                        .padding(.horizontal, 30)
                        .padding(.vertical, 24)
                    }
                    .onChange(of: model.keyboardSelected) { _, newID in
                        guard let newID else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }

                if model.showKeyboardHelp {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture { model.showKeyboardHelp = false }
                    KeyboardHelpCard(onClose: { model.showKeyboardHelp = false })
                        .id(model.theme)
                }

                if model.pendingReset != nil {
                    resetConfirmation
                }
            }
            .coordinateSpace(name: "cloudlab-main")
            .onPreferenceChange(KeyboardFrameKey.self) { frames in
                model.keyboardFrames = frames
            }
        }
        .frame(minWidth: 920, minHeight: 760)
        .id(model.theme)
        .foregroundStyle(Palette.text)
        .tint(Palette.accent)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $model.showLogs) {
            LogsSheet().environmentObject(model).id(model.theme)
        }
        .sheet(isPresented: $model.showResources) {
            ResourceAllocationSheet().environmentObject(model).environmentObject(model.resourceSheet).id(model.theme)
        }
        .sheet(item: $model.manageRuntime) { cloud in
            RuntimeManagementSheet().environmentObject(model).environmentObject(model.runtimeManage).id(model.theme)
        }
        .sheet(isPresented: $model.showProjects) {
            ProjectLinksSheet().environmentObject(model).environmentObject(model.projectSheet).id(model.theme)
        }
    }

    private var resetConfirmation: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { model.pendingReset = nil }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    IconBadge(systemName: "exclamationmark.triangle.fill", color: Palette.alert)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(resetAlertTitle)
                            .font(.system(size: 15, weight: .semibold))
                        Text("This cannot be undone.")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.textSecondary)
                    }
                }
                Text(resetAlertMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel") { model.pendingReset = nil }
                        .buttonStyle(.bordered)
                        .vimFocusRing(model.resetSelected == "cancel")
                    Button(role: .destructive) {
                        model.confirmPendingReset()
                    } label: {
                        Text("Reset data")
                            .foregroundStyle(Palette.onAccent)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.alert)
                    .vimFocusRing(model.resetSelected == "reset")
                }
                HStack(spacing: 6) {
                    Image(systemName: "keyboard")
                    Text("j/k or Tab move · Enter/Space activate · Esc cancel")
                    Spacer(minLength: 8)
                    Text("Selected: \(model.resetSelectedLabel)")
                        .foregroundStyle(Palette.accent)
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Palette.textSecondary)
            }
            .padding(18)
            .frame(width: 460)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.text.opacity(0.12), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.28), radius: 24, x: 0, y: 10)
            .onAppear { model.resetSelected = "cancel" }
        }
    }

    private var resetAlertTitle: String {
        model.pendingReset?.title ?? "Reset data?"
    }

    private var resetAlertMessage: String {
        model.pendingReset?.message ?? ""
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Palette.accentFill)
                Image(systemName: "cloud.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Palette.onAccent)
            }
            .frame(width: 52, height: 52)

            VStack(alignment: .leading, spacing: 2) {
                Text("Cloud Lab")
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.text)
                Text("Local GCP and AWS emulators")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textSecondary)
            }

            Spacer()

            Button {
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.borderless)
            .background(Circle().fill(Palette.mutedFill))
            .disabled(model.busy)
            .help("Refresh status now")
            .accessibilityLabel("Refresh status")
            .keyboardTarget("refresh")

            Menu {
                Button {
                    model.openResources()
                } label: {
                    Label("Resource allocation…", systemImage: "slider.horizontal.3")
                }
                Divider()
                Button {
                    model.openProjectLinks()
                } label: {
                    Label("Project links…", systemImage: "link")
                }
                Divider()
                Menu {
                    ForEach(AppTheme.allCases) { theme in
                        Button {
                            model.setTheme(theme)
                        } label: {
                            Label(theme.title, systemImage: model.theme == theme ? "checkmark.circle.fill" : theme.symbol)
                        }
                    }
                } label: {
                    Label("Theme: \(model.theme.shortTitle)", systemImage: "paintpalette")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 32, height: 32)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .focusEffectDisabled()
            .fixedSize()
            .background(Circle().fill(Palette.mutedFill))
            .help("More actions")
            .accessibilityLabel("More actions")
            .keyboardTarget("menu")
        }
    }

    private var banner: some View {
        let tone: Color = model.busy ? Palette.accent : (model.messageIsError ? Palette.alert : Palette.neutral)
        return HStack(spacing: 10) {
            if model.busy {
                ProgressView().controlSize(.small)
                Text("\(model.busyLabel)…")
                    .font(.system(size: 13, weight: .medium))
            } else {
                Image(systemName: model.messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .foregroundStyle(tone)
                Text(model.message ?? "")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(model.messageIsError ? Palette.alert : Palette.text)
                    .lineLimit(2)
            }
            Spacer()
            if !model.busy && model.messageIsError, model.errorLogsTitle != nil {
                Button {
                    model.showErrorLogs()
                } label: {
                    Label("View error logs", systemImage: "doc.text")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardTarget("errorLogs")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tone.opacity(model.messageIsError ? 0.10 : 0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tone.opacity(model.messageIsError ? 0.25 : 0.10), lineWidth: 1)
        )
    }

    private var problemsBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.problems) { problem in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.alert)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.title)
                            .font(.system(size: 13, weight: .semibold))
                        Text(problem.detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button {
                        model.showProblem(problem)
                    } label: {
                        Label(problem.target == nil ? "Details" : "View logs", systemImage: "doc.text")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardTarget("problem.\(problem.id)")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Palette.alert.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Palette.alert.opacity(0.28), lineWidth: 1)
        )
    }

    private var quickActions: some View {
        HStack(spacing: 8) {
            if !model.everythingRunning {
                Button {
                    model.startAll()
                } label: {
                    Label("Start Everything", systemImage: "play.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Palette.onAccent)
                        .frame(minWidth: 148)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accentFill)
                .controlSize(.large)
                .disabled(model.busy)
                .help("Starts Colima (if needed), then the active AWS and GCP runtimes")
                .keyboardTarget("startAll")

                Button {
                    model.runHealthCheck()
                } label: {
                    Label("Health check", systemImage: "checkmark.shield")
                        .font(.system(size: 13.5, weight: .semibold))
                        .frame(minWidth: 120)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.busy)
                .help("Run real requests against the active AWS and GCP runtimes and show what passed")
                .keyboardTarget("health")
            } else {
                Button {
                    model.runHealthCheck()
                } label: {
                    Label("Health check", systemImage: "checkmark.shield")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Palette.onAccent)
                        .frame(minWidth: 120)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accentFill)
                .controlSize(.large)
                .disabled(model.busy)
                .help("Run real requests against the active AWS and GCP runtimes and show what passed")
                .keyboardTarget("health")
            }

            Spacer()

            if model.anyActive {
                Button {
                    model.stopAll()
                } label: {
                    Label("Stop Everything", systemImage: "stop.fill")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.textSecondary)
                }
                .buttonStyle(.borderless)
                .tint(Palette.neutral)
                .controlSize(.large)
                .disabled(model.busy)
                .help("Stops the active cloud runtimes and the Colima VM. Data is kept.")
                .keyboardTarget("stopAll")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Image(systemName: "keyboard")
            Text("j/k h/l move   Enter activate   / services   p projects   ? help")
                .lineLimit(1)
            if let label = model.keyboardSelectedLabel {
                Text("Selected: \(label)")
                    .foregroundStyle(Palette.accent)
                    .lineLimit(1)
            }
            Spacer()
            Text("Updates every 2.5 s")
            Text("Local only · no billing")
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.textSecondary)
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
    }
}

// MARK: - Cards

func allocationLabel(for cloud: CloudKind) -> String {
    let mib = ResourcePlan.load().totalMiB(for: cloud)
    guard mib > 0 else { return "" }
    let gb = Double(mib) / 1024.0
    return gb == gb.rounded() ? "\(Int(gb)) GB budget" : String(format: "%.1f GB budget", gb)
}

struct RuntimeMetric: View {
    let value: String?
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let value {
                    Text(value)
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Palette.text)
                }
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Palette.text)
                Spacer(minLength: 0)
            }
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EnvironmentStrip: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let c = model.colima
        let d = model.docker
        let dockerDesktopInstalled = DockerEngine.dockerDesktopInstalled()
        let colimaVMTitle: String = c.installed ? "Colima VM" : dockerDesktopInstalled ? "Docker Desktop" : "Colima VM"
        HStack(alignment: .center, spacing: 16) {
            HStack(spacing: 12) {
                IconBadge(systemName: "desktopcomputer", color: Palette.textSecondary, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(colimaVMTitle)
                        .font(.system(size: 14, weight: .semibold))
                    Text(colimaSummary(c, dockerDesktopInstalled: dockerDesktopInstalled))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if c.running {
                    Button("Stop Colima") { model.stopColima() }
                        .buttonStyle(.bordered)
                        .disabled(model.busy)
                        .keyboardTarget("colima.toggle")
                } else if dockerDesktopInstalled || c.installed {
                    Button("Start Docker engine") { model.startColima() }
                        .buttonStyle(.bordered)
                        .disabled(model.busy)
                        .keyboardTarget("colima.toggle")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().frame(height: 40)

            HStack(spacing: 12) {
                IconBadge(systemName: "shippingbox.fill", color: Palette.textSecondary, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Docker Engine")
                        .font(.system(size: 14, weight: .semibold))
                    Text(dockerSummary(d))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .controlSize(.regular)
        .tint(Palette.textSecondary)
        .cardStyle(padding: 14)
    }

    private func colimaSummary(_ c: ColimaStatus, dockerDesktopInstalled: Bool) -> String {
        guard c.installed else { return dockerDesktopInstalled ? "Using Docker Desktop" : "Not installed" }
        if !c.running { return "Stopped · start before running either cloud" }
        return "\(c.cpus) CPU · \(capacity(c.memory)) RAM · \(capacity(c.disk)) disk"
    }

    private func dockerSummary(_ d: DockerStatus) -> String {
        if d.reachable {
            let engineLabel = d.engine.isEmpty ? "" : "· \(d.engine)"
            return "Engine \(d.version)\(engineLabel) · \(d.arch)"
        }
        return d.detail.components(separatedBy: "\n").first ?? d.detail
    }

    private func capacity(_ bytes: Int) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        guard gb > 0 else { return "?" }
        return gb == gb.rounded() ? "\(Int(gb)) GB" : String(format: "%.1f GB", gb)
    }
}

struct LocalCloudCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let g = model.gcp
        let active = model.gcpActive
        let metric = metricFor(g)
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                IconBadge(systemName: "cloud.fill", color: Palette.gcp, size: 42)
                VStack(alignment: .leading, spacing: 1) {
                    Text("GCP")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(Palette.gcp)
                    Text(g.provider.displayName + (g.version.isEmpty ? "" : " \(g.version)"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                RuntimeProviderMenu(cloud: .gcp)
                    .keyboardTarget("gcp.provider")
                RuntimeManageMenu(cloud: .gcp)
                    .keyboardTarget("gcp.manage")
            }

            RuntimeMetric(value: metric.value, title: metric.title, detail: metric.detail)

            Button {
                model.toggleServices(.gcp)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.showGCPServices ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .frame(width: 11)
                    Text(model.showGCPServices ? "Hide services" : "Show services")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Palette.textSecondary)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardTarget("gcp.services")

            if model.showGCPServices {
                ChipGrid(chips: g.chips, tint: Palette.gcp)
            }

            Divider().opacity(0.65)

            HStack(spacing: 8) {
                if active {
                    Button("Stop") { model.stopGCP() }
                        .buttonStyle(.bordered)
                        .keyboardTarget("gcp.stop")
                    Button("Restart") { model.restartGCP() }
                        .buttonStyle(.bordered)
                        .keyboardTarget("gcp.restart")
                    if g.provider == .localCloud {
                        Button {
                            model.openConsole()
                        } label: {
                            Label("Console", systemImage: "macwindow")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!g.gatewayUp)
                        .help("Open the LocalCloud web console at http://127.0.0.1:5380")
                        .keyboardTarget("gcp.console")
                    }
                } else {
                    Button {
                        model.startGCP()
                    } label: {
                        Label("Start", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.busy || !g.installed)
                    .help("Starts Colima first if needed, then \(g.provider.displayName) on :\(g.provider.port)")
                    .keyboardTarget("gcp.start")
                }
                Spacer()
                Button {
                    model.openLogs(.gcp(g.provider))
                } label: {
                    Label("Logs", systemImage: "doc.text")
                }
                .buttonStyle(.bordered)
                .keyboardTarget("gcp.logs")
                Button(role: .destructive) {
                    model.pendingReset = .gcp(g.provider)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(model.busy || !g.installed || !model.docker.reachable)
                .help("Reset \(g.provider.displayName) data…")
                .accessibilityLabel("Reset \(g.provider.displayName) data")
                .keyboardTarget("gcp.reset")
            }
            .controlSize(.regular)
            .tint(Palette.textSecondary)
            .disabled(model.busy)
        }
        .cardStyle(padding: 18, borderTint: Palette.gcp.opacity(0.34))
        .animation(.easeInOut(duration: 0.16), value: model.showGCPServices)
    }

    private func metricFor(_ g: LocalCloudStatus) -> (value: String?, title: String, detail: String) {
        if g.state == .running {
            let count = g.serviceCount > 0 ? g.serviceCount : (g.provider == .floci ? 28 : 23)
            var parts = [g.provider == .floci ? "Always free" : "Gateway", ":\(g.provider.port)"]
            let budget = allocationLabel(for: .gcp)
            if !budget.isEmpty { parts.append(budget) }
            return ("\(count)", "services ready", parts.joined(separator: " · "))
        }
        if g.detail == "Checking…" {
            return (nil, "Checking…", "Reading \(g.provider.displayName) status")
        }
        let line = g.detail.components(separatedBy: "\n").first ?? g.detail
        let prefix = "\(g.state.label) · "
        let detail = line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : line
        return (nil, g.state.label, detail)
    }
}

struct LocalStackCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let a = model.aws
        let active = model.awsActive
        let metric = metricFor(a)
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                IconBadge(systemName: "server.rack", color: Palette.aws, size: 42)
                VStack(alignment: .leading, spacing: 1) {
                    Text("AWS")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(Palette.aws)
                    Text(a.provider.displayName + (a.version.isEmpty ? "" : " \(a.version)"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                RuntimeProviderMenu(cloud: .aws)
                    .keyboardTarget("aws.provider")
                RuntimeManageMenu(cloud: .aws)
                    .keyboardTarget("aws.manage")
            }

            RuntimeMetric(value: metric.value, title: metric.title, detail: metric.detail)

            Button {
                model.toggleServices(.aws)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.showAWSServices ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .frame(width: 11)
                    Text(model.showAWSServices ? "Hide services" : "Show services")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Palette.textSecondary)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardTarget("aws.services")

            if model.showAWSServices {
                ChipGrid(chips: a.chips, tint: Palette.aws)
            }

            Divider().opacity(0.65)

            HStack(spacing: 8) {
                if active {
                    Button("Stop") { model.stopAWS() }
                        .buttonStyle(.bordered)
                        .keyboardTarget("aws.stop")
                    Button("Restart") { model.restartAWS() }
                        .buttonStyle(.bordered)
                        .keyboardTarget("aws.restart")
                } else {
                    Button {
                        model.startAWS()
                    } label: {
                        Label("Start", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.busy)
                    .help("Starts Colima first if needed, then \(a.provider.displayName) on :4566")
                    .keyboardTarget("aws.start")
                }
                Spacer()
                Button {
                    model.openLogs(.aws(a.provider))
                } label: {
                    Label("Logs", systemImage: "doc.text")
                }
                .buttonStyle(.bordered)
                .keyboardTarget("aws.logs")
                Button(role: .destructive) {
                    model.pendingReset = .aws(a.provider)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(model.busy || !a.containerExists || !model.docker.reachable)
                .help("Reset \(a.provider.displayName) data…")
                .accessibilityLabel("Reset \(a.provider.displayName) data")
                .keyboardTarget("aws.reset")
            }
            .controlSize(.regular)
            .tint(Palette.textSecondary)
            .disabled(model.busy)
        }
        .cardStyle(padding: 18, borderTint: Palette.aws.opacity(0.34))
        .animation(.easeInOut(duration: 0.16), value: model.showAWSServices)
    }

    private func metricFor(_ a: LocalStackStatus) -> (value: String?, title: String, detail: String) {
        if a.state == .running {
            let count = a.availableServices > 0 ? a.availableServices : (a.provider == .floci ? 139 : 35)
            var parts = [a.provider == .floci ? "Always free" : "Community", ":4566"]
            let budget = allocationLabel(for: .aws)
            if !budget.isEmpty { parts.append(budget) }
            return ("\(count)", "services available", parts.joined(separator: " · "))
        }
        if a.detail == "Checking…" {
            return (nil, "Checking…", "Reading \(a.provider.displayName) status")
        }
        let line = a.detail.components(separatedBy: "\n").first ?? a.detail
        let prefix = "\(a.state.label) · "
        let detail = line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : line
        return (nil, a.state.label, detail)
    }
}

struct TerminalCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(systemName: "terminal.fill", color: Palette.textSecondary, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("Terminal")
                    .font(.system(size: 14, weight: .semibold))
                Text(Shell.displayEnvSource)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Palette.textSecondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Button {
                model.openTerminal()
            } label: {
                Label("New terminal", systemImage: "terminal")
            }
            .buttonStyle(.bordered)
            .tint(Palette.textSecondary)
            .help("Opens Terminal with the AWS + GCP emulator environment loaded")
            .keyboardTarget("terminal.new")
            Button {
                model.copyEnv()
            } label: {
                Label("Copy command", systemImage: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Palette.textSecondary)
            .keyboardTarget("terminal.copy")
        }
        .controlSize(.regular)
        .tint(Palette.textSecondary)
        .cardStyle(padding: 14)
    }
}

// MARK: - Logs sheet

struct LogsSheet: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                IconBadge(systemName: "doc.text.fill", color: Palette.textSecondary, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.logsTitle)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.text)
                    Text(model.logsSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Button {
                    model.copyLogs()
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .tint(Palette.textSecondary)
                .disabled(model.logsLoading || model.logsText.isEmpty)
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .help("Copy logs (⇧⌘C)")
                .vimFocusRing(model.logsSelected == "copy")
                Button {
                    model.showLogs = false
                } label: {
                    Text("Close")
                        .foregroundStyle(Palette.onAccent)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accentFill)
                .keyboardShortcut(.cancelAction)
                .vimFocusRing(model.logsSelected == "close")
            }
            .padding(16)

            Divider()

            ZStack(alignment: .topLeading) {
                Palette.windowBackground
                if model.logsLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Loading logs…")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(model.logsText.isEmpty ? "No logs." : model.logsText)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Color.clear.frame(height: 1).id("bottom")
                            }
                        }
                        .onAppear {
                            DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                        .onChange(of: model.logsText) { _, _ in
                            DispatchQueue.main.async { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                    }
                }
            }

            Divider()
            HStack(spacing: 6) {
                Image(systemName: "keyboard")
                Text("j/k select · h/l side · Enter/Space activate · Esc close")
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let label = model.logsSelectedLabel {
                    Text("Selected: \(label)")
                        .foregroundStyle(Palette.accent)
                        .lineLimit(1)
                }
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .frame(minWidth: 760, idealWidth: 820, minHeight: 500, idealHeight: 580)
        .foregroundStyle(Palette.text)
        .tint(Palette.textSecondary)
        .background(Palette.windowBackground)
        .preferredColorScheme(.dark)
        .onAppear { model.logsSelected = nil }
    }
}

// MARK: - Menu bar

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.overallText)
        if !model.versionsText.isEmpty {
            Text(model.versionsText)
        }
        Divider()
        Button("Open Cloud Lab") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button(model.gcpProvider == .localCloud ? "Open LocalCloud Console" : "Open Floci GCP API info") {
            model.openConsole()
        }
        .disabled(!model.gcp.gatewayUp)
        Button("Resource allocation…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                model.openResources()
            }
        }
        Button("Project links…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                model.openProjectLinks()
            }
        }
        Menu("GCP runtime: \(model.gcpProvider.displayName)") {
            Button("Floci GCP (primary)") {
                model.switchGCPProvider(.floci)
            }
            .disabled(model.busy || model.gcpProvider == .floci)
            Button("LocalCloud (fallback)") {
                model.switchGCPProvider(.localCloud)
            }
            .disabled(model.busy || model.gcpProvider == .localCloud)
        }
        Menu("AWS runtime: \(model.awsProvider.displayName)") {
            Button("Floci (primary)") {
                model.switchAWSProvider(.floci)
            }
            .disabled(model.busy || model.awsProvider == .floci)
            Button("LocalStack (fallback)") {
                model.switchAWSProvider(.localStack)
            }
            .disabled(model.busy || model.awsProvider == .localStack)
        }
        Menu("Theme: \(model.theme.shortTitle)") {
            ForEach(AppTheme.allCases) { theme in
                Button {
                    model.setTheme(theme)
                } label: {
                    Label(theme.title, systemImage: model.theme == theme ? "checkmark.circle.fill" : theme.symbol)
                }
            }
        }
        Divider()
        Button("Start Everything") {
            model.startAll()
        }
        .disabled(model.busy || model.everythingRunning)
        Button("Stop Everything") {
            model.stopAll()
        }
        .disabled(model.busy || !model.anyActive)
        if model.busy {
            Text("\(model.busyLabel)…")
        }
        Divider()
        Button("Quit Cloud Lab") {
            NSApp.terminate(nil)
        }
    }
}

// MARK: - App entry

@main
struct CloudLabApp: App {
    @StateObject private var model = AppModel()

    init() {
        if CommandLine.arguments.contains("--selftest") {
            let cfg = ProviderStore.load()
            let snap = Probe.collect(gcpProvider: cfg.gcp, awsProvider: cfg.aws)
            print(Probe.describe(snap))
            let ok = problemScanSelfTest()
            print("problem scan: \(ok ? "ok" : "FAILED")")
            let resourcesOK = resourcePlanSelfTest()
            print("resource plan: \(resourcesOK ? "ok" : "FAILED")")
            let navOK = keyboardNavigationSelfTest()
            print("keyboard navigation: \(navOK ? "ok" : "FAILED")")
            let sheetKeysOK = resourceSheetKeyboardSelfTest()
            print("resource sheet keys: \(sheetKeysOK ? "ok" : "FAILED")")
            let runtimeOK = runtimeUpgradeSelfTest()
            print("runtime management: \(runtimeOK ? "ok" : "FAILED")")
            let popupKeysOK = runtimeManageKeyboardSelfTest()
            print("popup keys: \(popupKeysOK ? "ok" : "FAILED")")
            let activityOK = activityFeedSelfTest()
            print("activity feed: \(activityOK ? "ok" : "FAILED")")
            let projectLinksOK = projectLinksSelfTest()
            print("project links: \(projectLinksOK ? "ok" : "FAILED")")
            let formatOK = formatMiBSelfTest()
            print("format MiB: \(formatOK ? "ok" : "FAILED")")
            let themeOK = themeSelfTest()
            print("theme palette: \(themeOK ? "ok" : "FAILED")")
            let colorOK = colorHexSelfTest()
            print("color hex: \(colorOK ? "ok" : "FAILED")")
            exit(ok && resourcesOK && navOK && sheetKeysOK && runtimeOK && popupKeysOK && activityOK && projectLinksOK && formatOK && themeOK && colorOK ? 0 : 1)
        }
    }

    var body: some Scene {
        Window("Cloud Lab", id: "main") {
            ContentView()
                .environmentObject(model)
        }
        .defaultSize(width: 980, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button("Resource Allocation…") { model.openResources() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Navigate") {
                Button("Find a Service…") { model.openResources(search: true) }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Project Links…") { model.openProjectLinks() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Keyboard Shortcuts") { model.showKeyboardHelp.toggle() }
                    .keyboardShortcut("/", modifiers: [.command, .shift])
                Divider()
                Button("Health Check") { model.runHealthCheck() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
            }
            CommandMenu("Theme") {
                ForEach(AppTheme.allCases) { theme in
                    Button(model.theme == theme ? "✓ \(theme.title)" : theme.title) {
                        model.setTheme(theme)
                    }
                }
            }
        }
        MenuBarExtra {
            MenuBarContent()
                .environmentObject(model)
        } label: {
            Image(systemName: model.everythingRunning ? "cloud.fill" : "cloud")
                .accessibilityLabel("Cloud Lab")
        }
        .menuBarExtraStyle(.menu)
    }
}
