import Foundation
import SwiftUI

struct ActivityEvent: Identifiable, Equatable {
    let id: String
    let cloud: CloudKind
    let serviceID: String
    let service: String
    let operation: String
    let status: Int?
    let timestamp: Date
    let detail: String

    var statusText: String? {
        guard let status else { return nil }
        return status == 0 ? "OK" : "\(status)"
    }

    var failed: Bool {
        if let status { return status >= 400 }
        return false
    }

    func relativeTime(from now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(timestamp)))
        if seconds < 5 { return "just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        return "\(hours / 24)d ago"
    }
}

struct ActivitySample {
    var events: [ActivityEvent] = []
    var gcpServiceCounts: [String: Int] = [:]
}

enum ActivityDate {
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    static func parse(_ raw: String) -> Date? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.hasSuffix("Z"), value.count > 10 {
            let tail = value.dropFirst(10)
            if !tail.contains("+") && !tail.contains("-") {
                value += "Z"
            }
        }
        if let dot = value.firstIndex(of: ".") {
            let after = value.index(after: dot)
            let digitsEnd = value[after...].firstIndex(where: { !$0.isNumber }) ?? value.endIndex
            if value.distance(from: after, to: digitsEnd) > 3 {
                let cut = value.index(after, offsetBy: 3)
                value = String(value[..<cut]) + String(value[digitsEnd...])
            }
        }
        return fractional.date(from: value) ?? plain.date(from: value)
    }
}

enum ActivityNames {
    static let gcp: [String: String] = [
        "gcs": "GCS", "pubsub": "Pub/Sub", "firestore": "Firestore", "bigtable": "Bigtable",
        "spanner": "Spanner", "bigquery": "BigQuery", "memorystore": "Memorystore",
        "cloudsql": "Cloud SQL", "cloudfunctions": "Cloud Functions", "dataproc": "Dataproc",
        "alloydb": "AlloyDB", "logging": "Cloud Logging", "monitoring": "Cloud Monitoring",
        "cloudtasks": "Cloud Tasks", "cloudscheduler": "Cloud Scheduler", "workflows": "Workflows",
        "kms": "KMS", "secretmanager": "Secret Manager", "cloudiam": "Cloud IAM",
        "cloudresourcemanager": "Resource Manager", "serviceusage": "Service Usage",
        "cloudbilling": "Billing", "sheets": "Sheets", "cloudrun": "Cloud Run", "gke": "GKE",
        "compute": "Compute Engine", "vertexai": "Vertex AI"
    ]

    static let aws: [String: String] = [
        "s3": "S3", "dynamodb": "DynamoDB", "sqs": "SQS", "sns": "SNS", "lambda": "Lambda",
        "iam": "IAM", "ec2": "EC2", "cloudformation": "CloudFormation", "kms": "KMS",
        "secretsmanager": "Secrets Manager", "ssm": "SSM", "events": "EventBridge",
        "logs": "CloudWatch Logs", "cloudwatch": "CloudWatch", "sts": "STS", "kinesis": "Kinesis",
        "firehose": "Firehose", "apigateway": "API Gateway", "stepfunctions": "Step Functions",
        "ses": "SES", "acm": "ACM", "route53": "Route 53", "route53resolver": "Route 53 Resolver",
        "redshift": "Redshift", "opensearch": "OpenSearch", "es": "OpenSearch",
        "scheduler": "Scheduler", "support": "Support", "transcribe": "Transcribe", "swf": "SWF",
        "config": "Config", "resource-groups": "Resource Groups", "resourcegroupstaggingapi": "Resource Groups Tagging",
        "s3control": "S3 Control", "dynamodbstreams": "DynamoDB Streams"
    ]

    static func gcpService(_ raw: String) -> String {
        gcp[raw.lowercased()] ?? raw.capitalized
    }

    static func awsService(_ raw: String) -> String {
        aws[raw.lowercased()] ?? raw.capitalized
    }
}

enum ActivityParser {
    private static let awsRegex = try! NSRegularExpression(
        pattern: #"^(\S+)\s+.*?AWS\s+([A-Za-z0-9_-]+)\.([A-Za-z0-9_]+)\s*=>\s*(\d+)"#,
        options: []
    )

    private static let gcsRegex = try! NSRegularExpression(
        pattern: #"time=(\S+).*?\\?"([A-Z]+) ([^\s]+) HTTP/[0-9.]+\\?" (\d+)"#,
        options: []
    )

    static func parseLocalStackLogs(_ text: String) -> [ActivityEvent] {
        var events: [ActivityEvent] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let ns = line as NSString
            guard let match = awsRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else { continue }
            let timestampRaw = ns.substring(with: match.range(at: 1))
            let serviceRaw = ns.substring(with: match.range(at: 2))
            let operation = ns.substring(with: match.range(at: 3))
            guard let status = Int(ns.substring(with: match.range(at: 4))),
                  let timestamp = ActivityDate.parse(timestampRaw) else { continue }
            let serviceName = ActivityNames.awsService(serviceRaw)
            events.append(ActivityEvent(
                id: "aws|\(timestampRaw)|\(serviceRaw)|\(operation)|\(status)",
                cloud: .aws,
                serviceID: serviceRaw.lowercased(),
                service: serviceName,
                operation: operation,
                status: status,
                timestamp: timestamp,
                detail: "AWS \(serviceRaw).\(operation) => \(status)"
            ))
        }
        return events.sorted { $0.timestamp > $1.timestamp }
    }

    static func parseLocalCloudRequests(_ data: Data) -> [ActivityEvent] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let requests = obj["requests"] as? [[String: Any]] else { return [] }
        var events: [ActivityEvent] = []
        for request in requests {
            guard let serviceRaw = (request["service"] as? String)?.lowercased(),
                  !serviceRaw.isEmpty, serviceRaw != "unknown" else { continue }
            let path = (request["path"] as? String) ?? ""
            guard !path.isEmpty else { continue }
            let method = ((request["method"] as? String) ?? "GET").uppercased()
            let proto = ((request["protocol"] as? String) ?? "").lowercased()
            let timestampRaw = (request["timestamp"] as? String) ?? ""
            guard let timestamp = ActivityDate.parse(timestampRaw) else { continue }
            let operation = gcpOperationName(service: serviceRaw, method: method, path: path, protocol: proto)
            guard !operation.isEmpty else { continue }
            let status = intValue(request["status_code"]) ?? intValue(request["response_code"])
            let requestID = (request["id"] as? String) ?? "\(timestampRaw)|\(serviceRaw)|\(method)|\(path)"
            events.append(ActivityEvent(
                id: "gcp|\(requestID)",
                cloud: .gcp,
                serviceID: serviceRaw,
                service: ActivityNames.gcpService(serviceRaw),
                operation: operation,
                status: status,
                timestamp: timestamp,
                detail: "\(method) \(path)"
            ))
        }
        return events.sorted { $0.timestamp > $1.timestamp }
    }

    static func parseGCSLog(_ text: String) -> [ActivityEvent] {
        var events: [ActivityEvent] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let ns = line as NSString
            guard let match = gcsRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else { continue }
            let timestampRaw = ns.substring(with: match.range(at: 1))
            let method = ns.substring(with: match.range(at: 2))
            let path = ns.substring(with: match.range(at: 3))
            guard let status = Int(ns.substring(with: match.range(at: 4))),
                  let timestamp = ActivityDate.parse(timestampRaw) else { continue }
            let operation = gcsOperation(method: method, path: path)
            events.append(ActivityEvent(
                id: "gcs|\(timestampRaw)|\(method)|\(path)|\(status)",
                cloud: .gcp,
                serviceID: "gcs",
                service: "GCS",
                operation: operation,
                status: status,
                timestamp: timestamp,
                detail: "\(method) \(path)"
            ))
        }
        return events.sorted { $0.timestamp > $1.timestamp }
    }

    static func parseServiceCounts(_ data: Data) -> [String: Int] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let services = obj["services"] as? [[String: Any]] else { return [:] }
        var counts: [String: Int] = [:]
        for service in services {
            guard let id = (service["id"] as? String)?.lowercased(),
                  let count = intValue(service["request_count"]) else { continue }
            counts[id] = count
        }
        return counts
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let value = raw as? String { return Int(value) }
        return nil
    }

    // MARK: - Operation naming

    static func gcpOperationName(service: String, method: String, path: String, protocol proto: String) -> String {
        let svc = service.lowercased()
        if proto.contains("grpc") || path.hasPrefix("/google.") {
            let last = path.split(separator: "/").last.map(String.init) ?? ""
            let operation = last.split(separator: ":").first.map(String.init) ?? last
            return operation.isEmpty ? "Request" : operation
        }
        let clean = path.split(separator: "?").first.map(String.init) ?? path
        var parts = clean.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var verb = ""
        if let last = parts.last, let colon = last.firstIndex(of: ":") {
            verb = String(last[last.index(after: colon)...])
            parts[parts.count - 1] = String(last[..<colon])
        }
        if parts.first?.lowercased() == "bigquery" { parts.removeFirst() }
        if let first = parts.first {
            let lower = first.lowercased()
            if lower.hasPrefix("v"), lower.dropFirst().first?.isNumber == true {
                parts.removeFirst()
            }
        }
        if parts.first?.lowercased() == "projects" {
            parts.removeFirst()
            if !parts.isEmpty { parts.removeFirst() }
        }
        if parts.first?.lowercased() == "locations" {
            parts.removeFirst()
            if !parts.isEmpty { parts.removeFirst() }
        }
        let m = method.uppercased()
        switch svc {
        case "secretmanager": return secretManagerOp(parts, verb, m)
        case "kms": return kmsOp(parts, verb, m)
        case "cloudtasks": return tasksOp(parts, verb, m)
        case "cloudscheduler": return schedulerOp(parts, verb, m)
        case "bigquery": return bigQueryOp(parts, verb, m)
        case "spanner": return spannerOp(parts, verb, m)
        case "cloudiam": return iamOp(parts, verb, m)
        case "cloudfunctions": return functionsOp(parts, verb, m)
        case "gcs": return gcsOperation(method: m, path: clean)
        default: return genericOp(parts, verb, m)
        }
    }

    static func gcsOperation(method: String, path: String) -> String {
        let clean = path.split(separator: "?").first.map(String.init) ?? path
        let m = method.uppercased()
        if clean.hasPrefix("/upload/storage/v1/b/") { return "UploadObject" }
        if clean.hasPrefix("/download/storage/v1/b/") { return "DownloadObject" }
        if clean.hasPrefix("/storage/v1/b") {
            if clean.contains("/copyTo/") { return "CopyObject" }
            if clean.contains("/rewriteTo/") { return "RewriteObject" }
            let comps = clean.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if comps.count == 3 {
                return m == "POST" ? "CreateBucket" : m == "GET" ? "ListBuckets" : "BucketRequest"
            }
            if comps.count == 4 {
                switch m {
                case "GET": return "GetBucket"
                case "DELETE": return "DeleteBucket"
                case "PATCH", "PUT": return "UpdateBucket"
                default: return "BucketRequest"
                }
            }
            if comps.count >= 5 {
                let section = comps[4]
                if section == "o" {
                    if comps.count == 5 {
                        return m == "GET" ? "ListObjects" : m == "POST" ? "InsertObject" : "ObjectRequest"
                    }
                    if clean.hasSuffix("/compose") { return "ComposeObject" }
                    switch m {
                    case "GET": return "GetObject"
                    case "DELETE": return "DeleteObject"
                    case "PATCH", "PUT": return "UpdateObject"
                    case "POST": return "InsertObject"
                    default: return "ObjectRequest"
                    }
                }
                if section == "iam" { return m == "GET" ? "GetBucketIamPolicy" : "SetBucketIamPolicy" }
                if section == "acl" { return m == "GET" ? "ListBucketAcl" : "BucketAclRequest" }
                if section == "notificationConfigs" { return "NotificationConfigRequest" }
                if section == "labels" { return "BucketLabelsRequest" }
            }
        }
        return m == "GET" ? "Get" : m == "POST" ? "Create" : m == "DELETE" ? "Delete" : "Update"
    }

    private static func secretManagerOp(_ p: [String], _ verb: String, _ m: String) -> String {
        guard p.first == "secrets" else { return genericOp(p, verb, m) }
        if p.count == 1 {
            return m == "POST" ? "CreateSecret" : m == "GET" ? "ListSecrets" : "SecretsRequest"
        }
        if verb == "addVersion" { return "AddSecretVersion" }
        if p.count >= 3, p[2] == "versions" {
            if p.count == 3 && m == "GET" { return "ListSecretVersions" }
            switch verb {
            case "access": return "AccessSecretVersion"
            case "destroy": return "DestroySecretVersion"
            case "disable": return "DisableSecretVersion"
            case "enable": return "EnableSecretVersion"
            default: break
            }
            if m == "GET" && p.count == 4 { return "GetSecretVersion" }
            if m == "DELETE" { return "DestroySecretVersion" }
            return "SecretVersionRequest"
        }
        switch m {
        case "GET": return "GetSecret"
        case "DELETE": return "DeleteSecret"
        case "PATCH", "PUT": return "UpdateSecret"
        default: return "SecretRequest"
        }
    }

    private static func kmsOp(_ p: [String], _ verb: String, _ m: String) -> String {
        if p.contains("cryptoKeyVersions") {
            switch verb {
            case "encrypt": return "Encrypt"
            case "decrypt": return "Decrypt"
            case "asymmetricSign": return "AsymmetricSign"
            case "macSign": return "MacSign"
            default: break
            }
            if let idx = p.firstIndex(of: "cryptoKeyVersions") {
                if m == "GET" { return idx + 1 < p.count ? "GetCryptoKeyVersion" : "ListCryptoKeyVersions" }
                if m == "POST" { return "CreateCryptoKeyVersion" }
                if m == "PATCH" { return "UpdateCryptoKeyVersion" }
            }
            return "CryptoKeyVersionRequest"
        }
        if p.contains("cryptoKeys") {
            switch verb {
            case "encrypt": return "Encrypt"
            case "decrypt": return "Decrypt"
            case "asymmetricSign": return "AsymmetricSign"
            case "getIamPolicy": return "GetCryptoKeyIamPolicy"
            default: break
            }
            if let idx = p.firstIndex(of: "cryptoKeys") {
                if idx == p.count - 1 { return m == "POST" ? "CreateCryptoKey" : m == "GET" ? "ListCryptoKeys" : "CryptoKeysRequest" }
                switch m {
                case "GET": return "GetCryptoKey"
                case "PATCH": return "UpdateCryptoKey"
                default: return "CryptoKeyRequest"
                }
            }
        }
        if p.first == "keyRings" {
            if verb == "getIamPolicy" { return "GetKeyRingIamPolicy" }
            if p.count == 1 { return m == "POST" ? "CreateKeyRing" : m == "GET" ? "ListKeyRings" : "KeyRingsRequest" }
            return m == "GET" ? "GetKeyRing" : "KeyRingRequest"
        }
        return genericOp(p, verb, m)
    }

    private static func tasksOp(_ p: [String], _ verb: String, _ m: String) -> String {
        if let idx = p.firstIndex(of: "tasks") {
            switch verb {
            case "run": return "RunTask"
            default: break
            }
            if idx == p.count - 1 { return m == "POST" ? "CreateTask" : m == "GET" ? "ListTasks" : "TasksRequest" }
            switch m {
            case "GET": return "GetTask"
            case "DELETE": return "DeleteTask"
            default: return "TaskRequest"
            }
        }
        if let idx = p.firstIndex(of: "queues") {
            switch verb {
            case "pause": return "PauseQueue"
            case "resume": return "ResumeQueue"
            case "purge": return "PurgeQueue"
            default: break
            }
            if idx == p.count - 1 { return m == "POST" ? "CreateQueue" : m == "GET" ? "ListQueues" : "QueuesRequest" }
            switch m {
            case "GET": return "GetQueue"
            case "DELETE": return "DeleteQueue"
            case "PATCH", "PUT": return "UpdateQueue"
            default: return "QueueRequest"
            }
        }
        return genericOp(p, verb, m)
    }

    private static func schedulerOp(_ p: [String], _ verb: String, _ m: String) -> String {
        guard p.contains("jobs") else { return genericOp(p, verb, m) }
        switch verb {
        case "run": return "RunJob"
        case "pause": return "PauseJob"
        case "resume": return "ResumeJob"
        default: break
        }
        if let idx = p.firstIndex(of: "jobs") {
            if idx == p.count - 1 { return m == "POST" ? "CreateJob" : m == "GET" ? "ListJobs" : "JobsRequest" }
            switch m {
            case "GET": return "GetJob"
            case "DELETE": return "DeleteJob"
            case "PATCH", "PUT": return "UpdateJob"
            default: return "JobRequest"
            }
        }
        return genericOp(p, verb, m)
    }

    private static func bigQueryOp(_ p: [String], _ verb: String, _ m: String) -> String {
        if p.first == "jobs" {
            if m == "POST" { return "Query" }
            if m == "GET" { return p.count == 1 ? "ListJobs" : "GetJob" }
            return "JobsRequest"
        }
        if p.first == "queries" { return m == "GET" ? "GetQueryResults" : "QueryRequest" }
        if p.first == "datasets" {
            if p.contains("insertAll") { return "InsertAll" }
            if p.count == 1 { return m == "POST" ? "CreateDataset" : m == "GET" ? "ListDatasets" : "DatasetsRequest" }
            if p.contains("tables") {
                if let ti = p.firstIndex(of: "tables") {
                    if ti == p.count - 1 { return m == "POST" ? "CreateTable" : m == "GET" ? "ListTables" : "TablesRequest" }
                    switch m {
                    case "GET": return "GetTable"
                    case "DELETE": return "DeleteTable"
                    case "PATCH", "PUT": return "UpdateTable"
                    default: return "TableRequest"
                    }
                }
            }
            if p.count == 2 {
                switch m {
                case "GET": return "GetDataset"
                case "DELETE": return "DeleteDataset"
                case "PATCH", "PUT": return "UpdateDataset"
                default: return "DatasetRequest"
                }
            }
        }
        return genericOp(p, verb, m)
    }

    private static func spannerOp(_ p: [String], _ verb: String, _ m: String) -> String {
        guard p.first == "instances" else { return genericOp(p, verb, m) }
        if p.contains("sessions") {
            switch verb {
            case "executeSql": return "ExecuteSql"
            case "executeStreamingSql": return "ExecuteStreamingSql"
            case "executeBatchDml": return "ExecuteBatchDml"
            case "commit": return "Commit"
            case "rollback": return "Rollback"
            case "beginTransaction": return "BeginTransaction"
            case "streamingRead": return "StreamingRead"
            default: break
            }
            if let si = p.firstIndex(of: "sessions") {
                if si == p.count - 1 { return m == "POST" ? "CreateSession" : "SessionsRequest" }
                return m == "DELETE" ? "DeleteSession" : "SessionRequest"
            }
        }
        if p.contains("databases") {
            if verb == "dropDatabase" { return "DropDatabase" }
            if p.last == "ddl" { return "UpdateDatabaseDdl" }
            if let di = p.firstIndex(of: "databases") {
                if di == p.count - 1 { return m == "POST" ? "CreateDatabase" : m == "GET" ? "ListDatabases" : "DatabasesRequest" }
                switch m {
                case "GET": return "GetDatabase"
                case "PATCH", "PUT": return "UpdateDatabaseDdl"
                case "DELETE": return "DropDatabase"
                default: return "DatabaseRequest"
                }
            }
        }
        if p.count == 1 { return m == "POST" ? "CreateInstance" : m == "GET" ? "ListInstances" : "InstancesRequest" }
        if p.count == 2 {
            switch m {
            case "GET": return "GetInstance"
            case "DELETE": return "DeleteInstance"
            case "PATCH", "PUT": return "UpdateInstance"
            default: return "InstanceRequest"
            }
        }
        return genericOp(p, verb, m)
    }

    private static func iamOp(_ p: [String], _ verb: String, _ m: String) -> String {
        guard p.first == "serviceAccounts" else { return genericOp(p, verb, m) }
        if p.count == 1 { return m == "POST" ? "CreateServiceAccount" : m == "GET" ? "ListServiceAccounts" : "ServiceAccountsRequest" }
        if p.contains("keys") {
            switch m {
            case "POST": return "CreateServiceAccountKey"
            case "GET": return p.last == "keys" ? "ListServiceAccountKeys" : "GetServiceAccountKey"
            case "DELETE": return "DeleteServiceAccountKey"
            default: return "ServiceAccountKeyRequest"
            }
        }
        if verb == "signBlob" { return "SignBlob" }
        if verb == "signJwt" { return "SignJwt" }
        switch m {
        case "GET": return "GetServiceAccount"
        case "DELETE": return "DeleteServiceAccount"
        case "PATCH", "PUT": return "UpdateServiceAccount"
        default: return "ServiceAccountRequest"
        }
    }

    private static func functionsOp(_ p: [String], _ verb: String, _ m: String) -> String {
        guard p.contains("functions") else { return genericOp(p, verb, m) }
        if verb == "call" { return "CallFunction" }
        if let fi = p.firstIndex(of: "functions") {
            if fi == p.count - 1 { return m == "POST" ? "CreateFunction" : m == "GET" ? "ListFunctions" : "FunctionsRequest" }
            switch m {
            case "GET": return "GetFunction"
            case "DELETE": return "DeleteFunction"
            case "PATCH", "PUT": return "UpdateFunction"
            default: return "FunctionRequest"
            }
        }
        return genericOp(p, verb, m)
    }

    private static func genericOp(_ p: [String], _ verb: String, _ m: String) -> String {
        let resource = p.last(where: { segment in
            segment.first?.isLetter == true && segment.allSatisfy { $0.isLetter || $0 == "_" }
        }) ?? "Resource"
        let singular = singularize(resource)
        if !verb.isEmpty {
            return capitalize(verb) + singular
        }
        let isItem = p.last != resource
        switch m {
        case "GET": return (isItem ? "Get" : "List") + (isItem ? singular : pluralize(singular))
        case "POST": return "Create" + singular
        case "DELETE": return "Delete" + singular
        case "PATCH", "PUT": return "Update" + singular
        default: return capitalize(m.lowercased()) + singular
        }
    }

    private static func capitalize(_ value: String) -> String {
        guard let first = value.first else { return value }
        return String(first).uppercased() + value.dropFirst()
    }

    private static func singularize(_ value: String) -> String {
        let lower = value.lowercased()
        if lower.hasSuffix("ies"), value.count > 3 { return String(value.dropLast(3)) + "y" }
        if lower.hasSuffix("sses") || lower.hasSuffix("ches") || lower.hasSuffix("shes") || lower.hasSuffix("xes") {
            return String(value.dropLast(2))
        }
        if lower.hasSuffix("s"), !lower.hasSuffix("ss"), value.count > 1 { return String(value.dropLast()) }
        return value
    }

    private static func pluralize(_ singular: String) -> String {
        if singular.hasSuffix("y"), singular.count > 1 { return String(singular.dropLast()) + "ies" }
        if singular.hasSuffix("s") || singular.hasSuffix("x") || singular.hasSuffix("ch") || singular.hasSuffix("sh") { return singular + "es" }
        return singular + "s"
    }
}

enum ActivityProbe {
    static func localCloudProjectID() -> String {
        let config = "\(Shell.home)/.local/share/localcloud/localcloud.yaml"
        if let text = try? String(contentsOfFile: config, encoding: .utf8) {
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("project:") {
                    let value = trimmed.dropFirst("project:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleaned = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    if !cleaned.isEmpty { return cleaned }
                }
            }
        }
        return "local-gcp-project"
    }

    static func collect(env: [String: String], snapshot: Snapshot?) -> ActivitySample {
        var sample = ActivitySample()
        if snapshot?.gcp.state == .running {
            let project = localCloudProjectID().addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? localCloudProjectID()
            let requestsURL = "http://127.0.0.1:5380/requests?project=\(project)&limit=60"
            let requestResult = Shell.run("curl", ["-fsS", "--max-time", "4", requestsURL], timeout: 6, env: env)
            if requestResult.ok, let data = requestResult.out.data(using: .utf8) {
                sample.events.append(contentsOf: ActivityParser.parseLocalCloudRequests(data))
            }
            let gcsResult = Shell.run("docker", ["exec", "localcloud", "sh", "-c", "tail -n 80 /var/log/localcloud/fake-gcs-server-stderr.log 2>/dev/null"], timeout: 6, env: env)
            if gcsResult.ok {
                sample.events.append(contentsOf: ActivityParser.parseGCSLog(gcsResult.out))
            }
            let servicesResult = Shell.run("curl", ["-fsS", "--max-time", "3", "http://127.0.0.1:5380/services"], timeout: 5, env: env)
            if servicesResult.ok, let data = servicesResult.out.data(using: .utf8) {
                sample.gcpServiceCounts = ActivityParser.parseServiceCounts(data)
            }
        }
        if snapshot?.aws.state == .running, snapshot?.docker.reachable == true {
            let logsResult = Shell.run("docker", ["logs", "--tail", "160", "localstack"], timeout: 8, env: env)
            if logsResult.ok {
                sample.events.append(contentsOf: ActivityParser.parseLocalStackLogs(logsResult.out + "\n" + logsResult.err))
            }
        }
        return sample
    }
}

// MARK: - Recent activity card

struct RecentActivityCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                IconBadge(systemName: "bolt.fill", color: .accentColor, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Recent activity")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Latest API requests observed on each runtime")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(model.activities.isEmpty ? "Waiting for requests" : "\(model.activities.count) observed")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 16) {
                ActivityColumn(cloud: .gcp, events: model.recentActivities(for: .gcp, limit: 4))
                Divider().frame(height: 108)
                ActivityColumn(cloud: .aws, events: model.recentActivities(for: .aws, limit: 4))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.18), Color.orange.opacity(0.09)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1)
        )
    }
}

struct ActivityColumn: View {
    let cloud: CloudKind
    let events: [ActivityEvent]

    private var accent: Color {
        cloud == .gcp ? Color(red: 0.16, green: 0.45, blue: 0.96) : Color(red: 0.93, green: 0.56, blue: 0.12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text("\(cloud.label) · \(cloud.runtimeName)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            if events.isEmpty {
                Text("No requests yet. Run an SDK or CLI call and it will show up here.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(events) { event in
                        ActivityRow(event: event, accent: accent)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ActivityRow: View {
    let event: ActivityEvent
    let accent: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(event.service)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(accent.opacity(0.16)))
                .lineLimit(1)
                .fixedSize()
            Text(event.operation)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .lineLimit(1)
            if let status = event.statusText {
                Text(status)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(event.failed ? Color.red : Color.green)
                    .fixedSize()
            }
            Spacer(minLength: 4)
            Text(event.relativeTime())
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize()
        }
        .help("\(event.service) · \(event.operation) · \(event.detail)")
    }
}

func activityFeedSelfTest() -> Bool {
    let awsLogs = """
    2026-12-28T17:01:29.512  INFO --- [et.reactor-2] localstack.request.aws     : AWS s3.CreateBucket => 200
    2026-12-28T17:01:29.514  INFO --- [et.reactor-2] localstack.request.aws     : AWS s3.PutObject => 200
    2026-12-28T17:01:29.515  INFO --- [et.reactor-2] localstack.request.aws     : AWS s3.GetBucketWebsite => 404
    2026-12-28T17:01:29.520  INFO --- [et.reactor-2] localstack.request.aws     : AWS lambda.Invoke => 409 (ResourceConflictException)
    """
    let aws = ActivityParser.parseLocalStackLogs(awsLogs)
    guard aws.count == 4,
          aws.contains(where: { $0.operation == "GetBucketWebsite" && $0.service == "S3" && $0.failed && $0.statusText == "404" }),
          aws.contains(where: { $0.operation == "PutObject" && $0.service == "S3" && $0.cloud == .aws }),
          let awsDate = aws.first?.timestamp else { return false }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    guard calendar.component(.hour, from: awsDate) == 17 else { return false }

    let gcpJSON = #"{"requests":[{"id":"a1","timestamp":"2026-12-28T17:01:29.209069793Z","service":"pubsub","method":"POST","path":"/google.pubsub.v1.Publisher/CreateTopic","protocol":"grpc","status_code":0},{"id":"a2","timestamp":"2026-12-28T17:01:29.121280025Z","service":"secretmanager","method":"POST","path":"/v1/projects/local-gcp-project/secrets","protocol":"http","status_code":200},{"id":"a3","timestamp":"2026-12-28T17:01:29.100000000Z","service":"unknown","method":"GET","path":"/projects","protocol":"http","status_code":200},{"id":"a4","timestamp":"2026-12-28T17:01:29.000000000Z","service":"cloudtasks","method":"DELETE","path":"/v2/projects/local-gcp-project/locations/us-central1/queues/my-queue","protocol":"http","status_code":200},{"id":"a5","timestamp":"2026-12-28T17:01:28.900000000Z","service":"kms","method":"POST","path":"/v1/projects/local-gcp-project/locations/global/keyRings/r/cryptoKeys/k:cryptoKeyVersions/1:encrypt","protocol":"http","status_code":200}]}"#.data(using: .utf8)!
    let gcp = ActivityParser.parseLocalCloudRequests(gcpJSON)
    guard gcp.count == 4,
          gcp.contains(where: { $0.operation == "CreateTopic" && $0.service == "Pub/Sub" && $0.statusText == "OK" }),
          gcp.contains(where: { $0.operation == "CreateSecret" }),
          gcp.contains(where: { $0.operation == "DeleteQueue" }),
          gcp.contains(where: { $0.operation == "Encrypt" }) else { return false }

    let gcsLog = #"""
    time=2026-12-28T17:01:28.365Z level=INFO msg="127.0.0.1 - - [28/Dec/2026:17:01:28 +0000] \"POST /storage/v1/b?project=local-gcp-project&prettyPrint=false HTTP/1.1\" 200 667\n"
    time=2026-12-28T17:01:28.377Z level=INFO msg="127.0.0.1 - - [28/Dec/2026:17:01:28 +0000] \"POST /upload/storage/v1/b/my-bucket/o?uploadType=multipart HTTP/1.1\" 200 1702\n"
    time=2026-12-28T17:01:28.380Z level=INFO msg="127.0.0.1 - - [28/Dec/2026:17:01:28 +0000] \"GET /download/storage/v1/b/my-bucket/o/hello.txt?alt=media HTTP/1.1\" 200 0\n"
    time=2026-12-28T17:01:28.389Z level=INFO msg="127.0.0.1 - - [28/Dec/2026:17:01:28 +0000] \"DELETE /storage/v1/b/my-bucket/o/hello.txt?generation=123&prettyPrint=false HTTP/1.1\" 204 0\n"
    """#
    let gcs = ActivityParser.parseGCSLog(gcsLog)
    guard gcs.count == 4,
          gcs.contains(where: { $0.operation == "CreateBucket" }),
          gcs.contains(where: { $0.operation == "UploadObject" }),
          gcs.contains(where: { $0.operation == "DownloadObject" }),
          gcs.contains(where: { $0.operation == "DeleteObject" }) else { return false }

    let countsJSON = #"{"services":[{"id":"firestore","request_count":7},{"id":"gcs","request_count":3}]}"#.data(using: .utf8)!
    let counts = ActivityParser.parseServiceCounts(countsJSON)
    guard counts["firestore"] == 7, counts["gcs"] == 3 else { return false }
    return true
}
