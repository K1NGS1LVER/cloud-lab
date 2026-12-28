import Foundation
import Darwin

enum CloudKind: String, Codable, CaseIterable, Identifiable {
    case gcp, aws

    var id: String { rawValue }
    var label: String { self == .gcp ? "GCP" : "AWS" }
    var runtimeName: String { self == .gcp ? "LocalCloud" : "LocalStack" }
    var sectionTitle: String { "\(label) · \(runtimeName)" }
}

struct ResourceSpec: Identifiable, Equatable {
    let id: String
    let cloud: CloudKind
    let serviceID: String
    let name: String
    let minMiB: Int
    let defaultMiB: Int
    let maxMiB: Int
    let nativeNote: String?
}

enum ResourceCatalog {
    private static func g(_ id: String, _ name: String, _ min: Int, _ def: Int, _ max: Int, _ note: String? = nil) -> ResourceSpec {
        ResourceSpec(id: "gcp:\(id)", cloud: .gcp, serviceID: id, name: name, minMiB: min, defaultMiB: def, maxMiB: max, nativeNote: note)
    }

    private static func a(_ id: String, _ name: String, _ min: Int, _ def: Int, _ max: Int) -> ResourceSpec {
        ResourceSpec(id: "aws:\(id)", cloud: .aws, serviceID: id, name: name, minMiB: min, defaultMiB: def, maxMiB: max, nativeNote: nil)
    }

    static let specs: [ResourceSpec] = [
        // GCP · LocalCloud (23 enabled services). Sum of defaults = 4096 MiB.
        g("gcs", "Cloud Storage", 64, 256, 1024),
        g("pubsub", "Pub/Sub", 32, 192, 1024),
        g("firestore", "Firestore", 64, 256, 1024),
        g("bigtable", "Bigtable", 64, 192, 1024),
        g("spanner", "Spanner", 128, 512, 2048),
        g("bigquery", "BigQuery", 128, 512, 2048, "Native cap: BigQuery query memory (DuckDB)"),
        g("memorystore", "Memorystore (Redis)", 64, 512, 2048, "Native cap: Valkey maxmemory"),
        g("cloudsql", "Cloud SQL", 128, 512, 2048, "Native cap: MySQL InnoDB buffer pool (allocation ÷ 8)"),
        g("cloudfunctions", "Cloud Functions", 64, 256, 1024),
        g("dataproc", "Dataproc", 64, 192, 768),
        g("alloydb", "AlloyDB", 32, 96, 384),
        g("logging", "Cloud Logging", 32, 96, 384),
        g("monitoring", "Cloud Monitoring", 16, 48, 192),
        g("cloudtasks", "Cloud Tasks", 16, 48, 192),
        g("cloudscheduler", "Cloud Scheduler", 16, 48, 192),
        g("workflows", "Cloud Workflows", 16, 48, 192),
        g("kms", "Cloud KMS", 16, 48, 192),
        g("secretmanager", "Secret Manager", 16, 48, 192),
        g("cloudiam", "Cloud IAM", 16, 48, 192),
        g("cloudresourcemanager", "Cloud Resource Manager", 16, 48, 192),
        g("serviceusage", "Service Usage", 16, 48, 192),
        g("cloudbilling", "Cloud Billing", 16, 32, 128),
        g("sheets", "Google Sheets", 16, 48, 192),

        // AWS · LocalStack (35 services). Sum of defaults = 2048 MiB.
        a("s3", "S3", 64, 224, 1024),
        a("dynamodb", "DynamoDB", 64, 224, 1024),
        a("sqs", "SQS", 16, 48, 256),
        a("sns", "SNS", 16, 48, 256),
        a("lambda", "Lambda", 64, 256, 2048),
        a("iam", "IAM", 8, 24, 128),
        a("ec2", "EC2", 32, 128, 512),
        a("cloudformation", "CloudFormation", 32, 96, 512),
        a("kms", "KMS", 8, 24, 128),
        a("secretsmanager", "Secrets Manager", 8, 24, 128),
        a("cloudwatch", "CloudWatch", 16, 48, 256),
        a("logs", "CloudWatch Logs", 16, 64, 256),
        a("events", "EventBridge (Events)", 8, 24, 128),
        a("scheduler", "EventBridge Scheduler", 8, 16, 64),
        a("kinesis", "Kinesis", 16, 64, 512),
        a("firehose", "Kinesis Firehose", 16, 48, 256),
        a("opensearch", "OpenSearch", 32, 128, 1024),
        a("es", "Elasticsearch", 32, 96, 512),
        a("redshift", "Redshift", 32, 96, 512),
        a("stepfunctions", "Step Functions", 16, 48, 256),
        a("ssm", "SSM", 8, 24, 128),
        a("ses", "SES", 8, 24, 128),
        a("acm", "ACM", 8, 24, 128),
        a("apigateway", "API Gateway", 16, 32, 256),
        a("config", "AWS Config", 8, 24, 128),
        a("dynamodbstreams", "DynamoDB Streams", 8, 24, 128),
        a("route53", "Route 53", 8, 24, 128),
        a("route53resolver", "Route 53 Resolver", 8, 16, 64),
        a("resource-groups", "Resource Groups", 8, 16, 64),
        a("resourcegroupstaggingapi", "Resource Groups Tagging", 8, 16, 64),
        a("s3control", "S3 Control", 8, 16, 64),
        a("sts", "STS", 8, 8, 32),
        a("support", "Support", 8, 8, 32),
        a("swf", "SWF", 8, 16, 64),
        a("transcribe", "Transcribe", 16, 48, 256)
    ]

    static func spec(id: String) -> ResourceSpec? { specs.first { $0.id == id } }
}

struct ServiceAllocation: Codable, Equatable {
    var enabled: Bool
    var mib: Int
}

struct ResourcePlan: Codable, Equatable {
    var version: Int = 1
    var services: [String: ServiceAllocation] = [:]

    static func defaults() -> ResourcePlan {
        var plan = ResourcePlan()
        for spec in ResourceCatalog.specs {
            plan.services[spec.id] = ServiceAllocation(enabled: true, mib: spec.defaultMiB)
        }
        return plan
    }

    func allocation(_ spec: ResourceSpec) -> ServiceAllocation {
        let a = services[spec.id] ?? ServiceAllocation(enabled: true, mib: spec.defaultMiB)
        return ServiceAllocation(enabled: a.enabled, mib: min(max(a.mib, spec.minMiB), spec.maxMiB))
    }

    var totalMiB: Int {
        ResourceCatalog.specs.reduce(0) { sum, spec in
            let a = allocation(spec)
            return sum + (a.enabled ? a.mib : 0)
        }
    }

    func totalMiB(for cloud: CloudKind) -> Int {
        ResourceCatalog.specs.reduce(0) { sum, spec in
            guard spec.cloud == cloud else { return sum }
            let a = allocation(spec)
            return sum + (a.enabled ? a.mib : 0)
        }
    }

    func enabledCount(for cloud: CloudKind) -> Int {
        ResourceCatalog.specs.filter { $0.cloud == cloud && allocation($0).enabled }.count
    }

    func enabledServiceIDs(for cloud: CloudKind) -> [String] {
        ResourceCatalog.specs.filter { $0.cloud == cloud && allocation($0).enabled }.map(\.serviceID)
    }

    func servicesEnvString() -> String {
        enabledServiceIDs(for: .aws).joined(separator: ",")
    }

    func maxAllowedMiB(for spec: ResourceSpec, budgetMiB: Int) -> Int {
        let a = allocation(spec)
        let others = totalMiB - (a.enabled ? a.mib : 0)
        return max(spec.minMiB, min(spec.maxMiB, budgetMiB - others))
    }

    mutating func setMib(_ mib: Int, for spec: ResourceSpec, budgetMiB: Int) {
        var a = allocation(spec)
        guard a.enabled else { return }
        let upper = maxAllowedMiB(for: spec, budgetMiB: budgetMiB)
        let snapped = (max(0, mib) / 8) * 8
        a.mib = min(max(spec.minMiB, snapped), upper)
        services[spec.id] = a
    }

    mutating func resetToDefault(_ spec: ResourceSpec, budgetMiB: Int) {
        guard let a = services[spec.id], a.enabled else {
            services[spec.id] = ServiceAllocation(enabled: services[spec.id]?.enabled ?? true, mib: spec.defaultMiB)
            return
        }
        let upper = maxAllowedMiB(for: spec, budgetMiB: budgetMiB)
        services[spec.id] = ServiceAllocation(enabled: true, mib: min(spec.defaultMiB, upper))
    }

    mutating func setEnabled(_ on: Bool, for spec: ResourceSpec, budgetMiB: Int) -> String? {
        var a = allocation(spec)
        if a.enabled == on { return nil }
        if !on {
            if enabledCount(for: spec.cloud) <= 1 {
                return "Keep at least one \(spec.cloud.label) service enabled."
            }
            a.enabled = false
            services[spec.id] = a
            return nil
        }
        let used = totalMiB
        let remaining = budgetMiB - used
        guard remaining >= spec.minMiB else {
            return "Not enough RAM budget to enable \(spec.name): needs at least \(spec.minMiB) MB, \(max(0, remaining)) MB is free."
        }
        let remembered = min(max(a.mib, spec.minMiB), spec.maxMiB)
        let desired = min(spec.maxMiB, min(remembered, remaining))
        a.enabled = true
        a.mib = max(spec.minMiB, (desired / 8) * 8)
        services[spec.id] = a
        return nil
    }

    func validationIssue(budgetMiB: Int) -> String? {
        if totalMiB > budgetMiB {
            let over = totalMiB - budgetMiB
            return "Over budget by \(over) MB. Lower allocations or disable a service to fit within \(formatMiB(budgetMiB))."
        }
        for cloud in CloudKind.allCases where enabledCount(for: cloud) == 0 {
            return "Enable at least one \(cloud.label) service."
        }
        return nil
    }

    static func load(from url: URL = ResourceStore.resourcesURL) -> ResourcePlan {
        var plan = ResourcePlan.defaults()
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(ResourcePlan.self, from: data),
              saved.version == 1 else { return plan }
        for spec in ResourceCatalog.specs {
            if let a = saved.services[spec.id] {
                plan.services[spec.id] = ServiceAllocation(enabled: a.enabled, mib: min(max(a.mib, spec.minMiB), spec.maxMiB))
            }
        }
        for cloud in CloudKind.allCases where plan.enabledCount(for: cloud) == 0 {
            if let first = ResourceCatalog.specs.first(where: { $0.cloud == cloud }) {
                let a = plan.allocation(first)
                plan.services[first.id] = ServiceAllocation(enabled: true, mib: a.mib)
            }
        }
        return plan
    }

    func matchesSearch(_ spec: ResourceSpec, query: String) -> Bool {
        let terms = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        if terms.isEmpty { return true }
        let haystack = "\(spec.name) \(spec.serviceID) \(spec.cloud.label) \(spec.cloud.runtimeName)".lowercased()
        return terms.allSatisfy { haystack.contains($0) }
    }
}

struct ResourceBudget {
    let hostMiB: Int
    let softCapMiB: Int
    let hardCapMiB: Int
    let colimaMiB: Int
    let reserveMiB: Int
    let capMiB: Int

    static func hostMemoryBytes() -> UInt64 {
        var size: UInt64 = 0
        var len = MemoryLayout<UInt64>.size
        if sysctlbyname("hw.memsize", &size, &len, nil, 0) != 0 { return 0 }
        return size
    }

    static func make(hostMiB: Int, colimaMiB: Int) -> ResourceBudget {
        let host = hostMiB > 0 ? hostMiB : 16384
        let soft = host * 50 / 100
        let hard = host * 60 / 100
        var reserve = 0
        var cap = hard
        if colimaMiB > 0 {
            reserve = min(512, max(0, colimaMiB / 16))
            cap = min(hard, max(0, colimaMiB - reserve))
        }
        return ResourceBudget(hostMiB: host, softCapMiB: soft, hardCapMiB: hard, colimaMiB: colimaMiB, reserveMiB: reserve, capMiB: cap)
    }

    static func current(colimaBytes: UInt64) -> ResourceBudget {
        make(hostMiB: Int(hostMemoryBytes() / 1_048_576), colimaMiB: Int(colimaBytes / 1_048_576))
    }

    func percentOfHost(_ mib: Int) -> Double {
        guard hostMiB > 0 else { return 0 }
        return Double(mib) / Double(hostMiB) * 100
    }
}

func formatMiB(_ mib: Int) -> String {
    if mib >= 1024 {
        return String(format: "%.1f GB", Double(mib) / 1024.0)
    }
    return "\(mib) MB"
}

enum ResourceValues {
    static func localcloudMemoryArg(_ mib: Int) -> String {
        mib % 1024 == 0 ? "\(mib / 1024)g" : "\(mib)m"
    }

    static func bigqueryMemory(_ plan: ResourcePlan) -> Int {
        guard let spec = ResourceCatalog.spec(id: "gcp:bigquery") else { return 512 }
        return plan.allocation(spec).mib
    }

    static func memorystoreMaxMemory(_ plan: ResourcePlan) -> Int {
        guard let spec = ResourceCatalog.spec(id: "gcp:memorystore") else { return 512 }
        return plan.allocation(spec).mib
    }

    static func cloudsqlBufferPool(_ plan: ResourcePlan) -> Int {
        guard let spec = ResourceCatalog.spec(id: "gcp:cloudsql") else { return 64 }
        return min(512, max(32, plan.allocation(spec).mib / 8))
    }
}

enum ResourceStore {
    static var resourcesURL: URL { URL(fileURLWithPath: "\(Shell.projectRoot)/resources.json") }
    static var catalogCacheURL: URL { URL(fileURLWithPath: "\(Shell.projectRoot)/localcloud-catalog.json") }
    static var localcloudConfigURL: URL { URL(fileURLWithPath: "\(Shell.home)/.local/share/localcloud/localcloud.yaml") }

    static let rubyUpdateScript = """
    path, mem, enabled_csv, bq, redis, sql, mode = ARGV
    cfg = File.exist?(path) ? (YAML.load_file(path) || {}) : {}
    cfg = {} unless cfg.is_a?(Hash)
    cfg['version'] ||= 1
    host = cfg['host'].is_a?(Hash) ? cfg['host'] : {}
    host['memory'] = mem
    cfg['host'] = host
    services = cfg['services'].is_a?(Hash) ? cfg['services'] : {}
    services['enabled'] = enabled_csv.split(',').reject { |x| x.empty? }
    if mode == 'omit_catalog'
      services.delete('catalog')
    else
      catalog = services['catalog'].is_a?(Hash) ? services['catalog'] : {}
      { 'bigquery' => { 'memory_limit' => bq + 'MB' }, 'memorystore' => { 'max_memory' => redis + 'mb' }, 'cloudsql' => { 'mysql_innodb_buffer_pool_size' => sql + 'M' } }.each do |sid, values|
        entry = catalog[sid].is_a?(Hash) ? catalog[sid] : {}
        conf = entry['config'].is_a?(Hash) ? entry['config'] : {}
        values.each { |k, v| conf[k] = v }
        entry['config'] = conf
        catalog[sid] = entry
      end
      services['catalog'] = catalog
    end
    cfg['services'] = services
    File.write(path + '.cloudlab.tmp', YAML.dump(cfg))
    File.rename(path + '.cloudlab.tmp', path)
    """

    static func knownLocalCloudServiceIDs(env: [String: String]) -> [String] {
        let r = Shell.run("/usr/bin/curl", ["-fsS", "--max-time", "2", "http://127.0.0.1:5380/services"], timeout: 4, env: env)
        if r.ok, let data = r.out.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let services = obj["services"] as? [[String: Any]] {
            let ids = services.compactMap { $0["id"] as? String }
            if !ids.isEmpty {
                if let encoded = try? JSONEncoder().encode(ids) {
                    try? encoded.write(to: catalogCacheURL, options: .atomic)
                }
                return ids
            }
        }
        if let data = try? Data(contentsOf: catalogCacheURL),
           let ids = try? JSONDecoder().decode([String].self, from: data), !ids.isEmpty {
            return ids
        }
        return ResourceCatalog.specs.filter { $0.cloud == .gcp }.map(\.serviceID)
    }

    private static func runRubyConfigUpdate(candidateURL: URL, memArg: String, enabled: String, bq: Int, redis: Int, sql: Int, omitCatalog: Bool, env: [String: String]) -> CmdResult {
        let mode = omitCatalog ? "omit_catalog" : "with_catalog"
        return Shell.run("/usr/bin/ruby", ["-ryaml", "-e", rubyUpdateScript, candidateURL.path, memArg, enabled, "\(bq)", "\(redis)", "\(sql)", mode], timeout: 20, env: env)
    }

    private static func validateCandidate(_ url: URL, env: [String: String]) -> (ok: Bool, message: String) {
        let docker = Shell.run("docker", ["info"], timeout: 6, env: env)
        guard docker.ok else { return (true, "") }
        let r = Shell.run("localcloud", ["start", "--dry-run", "--local-only", "--no-pull", "--tail", "0", url.path], timeout: 30, env: env)
        if r.ok { return (true, "") }
        let text = [r.err, r.out].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (false, String(text.suffix(500)))
    }

    static func updateLocalCloudYAML(plan: ResourcePlan, env: [String: String]) -> String? {
        let gcpTotal = plan.totalMiB(for: .gcp)
        let memArg = ResourceValues.localcloudMemoryArg(gcpTotal)
        let known = Set(knownLocalCloudServiceIDs(env: env))
        let desired = plan.enabledServiceIDs(for: .gcp)
        let filtered = desired.filter { known.contains($0) }
        guard !filtered.isEmpty else {
            return "None of the configured GCP services are available in the installed LocalCloud version."
        }
        let enabled = filtered.joined(separator: ",")
        let bq = ResourceValues.bigqueryMemory(plan)
        let redis = ResourceValues.memorystoreMaxMemory(plan)
        let sql = ResourceValues.cloudsqlBufferPool(plan)

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: localcloudConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return "Could not prepare LocalCloud config folder: \(error.localizedDescription)"
        }
        let original = try? Data(contentsOf: localcloudConfigURL)
        let candidateURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cloudlab-localcloud-\(UUID().uuidString).yaml")
        defer {
            try? fm.removeItem(at: candidateURL)
            try? fm.removeItem(at: URL(fileURLWithPath: candidateURL.path + ".cloudlab.tmp"))
        }

        func prepareCandidate(omitCatalog: Bool) -> (ok: Bool, message: String) {
            if let original {
                do { try original.write(to: candidateURL, options: .atomic) } catch { return (false, error.localizedDescription) }
            } else {
                fm.createFile(atPath: candidateURL.path, contents: nil)
            }
            let r = runRubyConfigUpdate(candidateURL: candidateURL, memArg: memArg, enabled: enabled, bq: bq, redis: redis, sql: sql, omitCatalog: omitCatalog, env: env)
            guard r.ok else { return (false, "Could not generate LocalCloud config: \(r.message)") }
            return validateCandidate(candidateURL, env: env)
        }

        var result = prepareCandidate(omitCatalog: false)
        if !result.ok {
            // A new LocalCloud version may change native per-service config keys; retry without those overrides.
            let fallback = prepareCandidate(omitCatalog: true)
            if fallback.ok {
                result = fallback
            } else {
                return "LocalCloud rejected the generated config (compatibility fallback failed): \(result.message) \(fallback.message)"
            }
        }
        guard result.ok, let newData = try? Data(contentsOf: candidateURL) else {
            return "Could not read validated LocalCloud config: \(result.message)"
        }
        do {
            if let original {
                try original.write(to: URL(fileURLWithPath: localcloudConfigURL.path + ".cloudlab.bak"), options: .atomic)
            }
            try newData.write(to: localcloudConfigURL, options: .atomic)
        } catch {
            return "Could not save LocalCloud config: \(error.localizedDescription)"
        }
        return nil
    }

    static func save(_ plan: ResourcePlan, to url: URL = resourcesURL) -> String? {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(plan)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return "Could not write resources.json: \(error.localizedDescription)"
        }
    }

    static func apply(plan: ResourcePlan, env: [String: String]) -> String? {
        if let err = updateLocalCloudYAML(plan: plan, env: env) { return err }
        return save(plan)
    }
}

func resourcePlanSelfTest() -> Bool {
    let specs = ResourceCatalog.specs
    guard specs.count == 58, Set(specs.map(\.id)).count == 58 else { return false }
    guard specs.filter({ $0.cloud == .gcp }).count == 23, specs.filter({ $0.cloud == .aws }).count == 35 else { return false }
    for s in specs {
        guard s.minMiB >= 8, s.minMiB <= s.defaultMiB, s.defaultMiB <= s.maxMiB,
              s.minMiB % 8 == 0, s.defaultMiB % 8 == 0, s.maxMiB % 8 == 0 else { return false }
    }

    let defaults = ResourcePlan.defaults()
    guard defaults.totalMiB(for: .gcp) == 4096, defaults.totalMiB(for: .aws) == 2048, defaults.totalMiB == 6144 else { return false }

    let budget = ResourceBudget.make(hostMiB: 16384, colimaMiB: 8192)
    guard budget.hardCapMiB == 9830, budget.softCapMiB == 8192, budget.reserveMiB == 512, budget.capMiB == 7680 else { return false }
    guard defaults.validationIssue(budgetMiB: budget.capMiB) == nil else { return false }
    guard defaults.validationIssue(budgetMiB: 6143) != nil else { return false }

    guard let bq = ResourceCatalog.spec(id: "gcp:bigquery"), let s3 = ResourceCatalog.spec(id: "aws:s3") else { return false }

    var clamped = defaults
    clamped.setMib(99_999, for: bq, budgetMiB: budget.capMiB)
    guard clamped.totalMiB == budget.capMiB, clamped.allocation(bq).mib == 2048 else { return false }

    let s3Before = clamped.allocation(s3).mib
    clamped.setMib(s3Before + 256, for: s3, budgetMiB: budget.capMiB)
    guard clamped.allocation(s3).mib == s3Before, clamped.totalMiB <= budget.capMiB else { return false }

    guard clamped.setEnabled(false, for: s3, budgetMiB: budget.capMiB) == nil else { return false }
    guard clamped.setEnabled(true, for: s3, budgetMiB: budget.capMiB) == nil else { return false }
    guard clamped.allocation(s3).mib == s3Before, clamped.totalMiB == budget.capMiB else { return false }

    // Enabling needs at least the minimum allocation; disabling the last service in a cloud is blocked.
    var tiny = ResourcePlan()
    for spec in specs { tiny.services[spec.id] = ServiceAllocation(enabled: false, mib: spec.defaultMiB) }
    let gcs = ResourceCatalog.spec(id: "gcp:gcs")!
    let pubsub = ResourceCatalog.spec(id: "gcp:pubsub")!
    tiny.services[gcs.id] = ServiceAllocation(enabled: true, mib: 1024)
    guard tiny.setEnabled(true, for: pubsub, budgetMiB: 1040) != nil else { return false }
    guard !tiny.allocation(pubsub).enabled else { return false }
    guard tiny.setEnabled(false, for: gcs, budgetMiB: 1040) != nil else { return false }
    guard tiny.allocation(gcs).enabled else { return false }
    guard tiny.setEnabled(true, for: pubsub, budgetMiB: 2048) == nil else { return false }
    guard tiny.allocation(pubsub).mib >= pubsub.minMiB, tiny.totalMiB <= 2048 else { return false }

    // Persistence round-trip.
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cloudlab-res-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: tmp) }
    var changed = defaults
    changed.setMib(128, for: bq, budgetMiB: budget.capMiB)
    changed.services[s3.id] = ServiceAllocation(enabled: false, mib: 224)
    guard ResourceStore.save(changed, to: tmp) == nil else { return false }
    let loaded = ResourcePlan.load(from: tmp)
    guard loaded.allocation(bq).mib == 128, !loaded.allocation(s3).enabled, loaded.allocation(s3).mib == 224 else { return false }

    guard ResourceValues.localcloudMemoryArg(4096) == "4g", ResourceValues.localcloudMemoryArg(3584) == "3584m" else { return false }
    guard ResourceValues.cloudsqlBufferPool(defaults) == 64 else { return false }

    // Search matches name, ID, cloud or runtime; every whitespace-separated term must match.
    guard let s3Spec = ResourceCatalog.spec(id: "aws:s3"),
          let redisSpec = ResourceCatalog.spec(id: "gcp:memorystore"),
          let lambdaSpec = ResourceCatalog.spec(id: "aws:lambda") else { return false }
    guard defaults.matchesSearch(redisSpec, query: "bigquery") == false,
          defaults.matchesSearch(s3Spec, query: "s3"),
          defaults.matchesSearch(lambdaSpec, query: "aws lambda"),
          defaults.matchesSearch(redisSpec, query: "gcp redis"),
          !defaults.matchesSearch(lambdaSpec, query: "dynamodb"),
          defaults.matchesSearch(lambdaSpec, query: "  ") else { return false }
    return true
}
