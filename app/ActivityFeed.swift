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
        "kms": "KMS", "secretmanager": "Secret Manager", "iam": "Cloud IAM", "cloudiam": "Cloud IAM",
        "resourcemanager": "Resource Manager", "cloudresourcemanager": "Resource Manager",
        "serviceusage": "Service Usage", "cloudbilling": "Cloud Billing", "sheets": "Sheets",
        "cloudrun": "Cloud Run", "gke": "GKE", "compute": "Compute Engine", "vertexai": "Vertex AI",
        "firebaseauth": "Firebase Auth", "iamcredentials": "IAM Credentials", "clouddns": "Cloud DNS",
        "eventarc": "Eventarc", "kafka": "Managed Kafka", "sts": "STS", "billingbudgets": "Billing Budgets",
        "datastore": "Datastore"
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
        if parts.first?.lowercased() == "compute" { parts.removeFirst() }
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

enum FlociActivityParser {
    private static let gcpLineRegex = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2},\d{3})\s+.*?Incoming request: ([A-Z]+) ([^,\s]+)(?:, content-type=([^\s]+))?"#,
        options: []
    )

    private static let targetServiceMap: [String: String] = [
        "amazonsqs": "sqs", "amazonssm": "ssm", "amazonsns": "sns", "amazonec2": "ec2",
        "amazonrds": "rds", "amazonecs": "ecs", "awsevents": "events",
        "awsstepfunctions": "stepfunctions", "awsidentityandaccessmanagement": "iam",
        "amazonkinesis": "kinesis", "trentservice": "kms", "awskms": "kms",
        "logs_20140328": "logs", "graniteserviceversion20100801": "cloudwatch",
        "amazoncognitoidentityprovider": "cognito", "amazoncognitoidentity": "cognitoidentity",
        "awslambda": "lambda", "awsscheduler": "scheduler",
        "amazonbedrockruntime": "bedrock-runtime", "amazonbedrock": "bedrock",
        "amazonopensearchservice": "opensearch", "amazonelasticache": "elasticache",
        "amazonroute53": "route53", "amazonrdsdata": "rds-data", "amazonapigateway": "apigateway",
        "amazoncloudformation": "cloudformation", "amazonelasticmapreduce": "emr",
        "amazonathena": "athena", "amazoncloudwatch": "cloudwatch",
        "amazonec2containerservicev20141113": "ecs", "amazonelasticcontainerservice": "ecs",
        "amazonaws": "aws", "awsdynamodbservice": "dynamodb", "dynamodb_20120810": "dynamodb"
    ]

    private static let versionServiceMap: [String: String] = [
        "2011-06-15": "sts", "2010-03-31": "sns", "2016-11-15": "ec2",
        "2010-05-15": "cloudformation", "2010-05-08": "iam", "2012-11-05": "sqs",
        "2010-08-01": "cloudwatch", "2014-10-31": "elasticache", "2015-10-01": "rds",
        "2015-02-01": "codebuild", "2016-09-29": "efs"
    ]

    // MARK: Floci GCP (plain INFO request log)

    static func parseFlociGCPLogs(_ text: String) -> [ActivityEvent] {
        var events: [ActivityEvent] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, line.contains("Incoming request:") else { continue }
            let ns = line as NSString
            guard let match = gcpLineRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: ns.length)) else { continue }
            let timestampRaw = ns.substring(with: match.range(at: 1))
            let method = ns.substring(with: match.range(at: 2)).uppercased()
            let path = ns.substring(with: match.range(at: 3))
            let contentType = match.range(at: 4).location == NSNotFound ? "" : ns.substring(with: match.range(at: 4)).lowercased()
            let pathOnly = path.split(separator: "?").first.map(String.init) ?? path
            if pathOnly.hasPrefix("/_floci") || pathOnly.hasPrefix("/health") || pathOnly.hasPrefix("/_floci-gcp") || pathOnly.hasPrefix("/q/") { continue }
            let service = flociGCPService(path: path, contentType: contentType)
            guard !service.isEmpty else { continue }
            let proto = (contentType.contains("grpc") || pathOnly.hasPrefix("/google.")) ? "grpc" : "http"
            let operation = ActivityParser.gcpOperationName(service: service, method: method, path: pathOnly, protocol: proto)
            guard !operation.isEmpty else { continue }
            let iso = timestampRaw
                .replacingOccurrences(of: ",", with: ".")
                .replacingOccurrences(of: " ", with: "T") + "Z"
            guard let timestamp = ActivityDate.parse(iso) else { continue }
            events.append(ActivityEvent(
                id: "floci-gcp|\(timestampRaw)|\(method)|\(path)",
                cloud: .gcp,
                serviceID: service,
                service: ActivityNames.gcpService(service),
                operation: operation,
                status: nil,
                timestamp: timestamp,
                detail: "\(method) \(pathOnly)"
            ))
        }
        return events.sorted { $0.timestamp > $1.timestamp }
    }

    static func flociGCPService(path: String, contentType: String) -> String {
        let clean = path.split(separator: "?").first.map(String.init) ?? path
        let lower = clean.lowercased()
        if lower.hasPrefix("/google.pubsub") { return "pubsub" }
        if lower.hasPrefix("/google.firestore") { return "firestore" }
        if lower.hasPrefix("/google.datastore") { return "datastore" }
        if lower.hasPrefix("/google.cloud.secretmanager") { return "secretmanager" }
        if lower.hasPrefix("/google.cloud.kms") { return "kms" }
        if lower.hasPrefix("/google.cloud.tasks") { return "cloudtasks" }
        if lower.hasPrefix("/google.cloud.scheduler") { return "cloudscheduler" }
        if lower.hasPrefix("/google.cloud.functions") { return "cloudfunctions" }
        if lower.hasPrefix("/google.iam") { return "cloudiam" }
        if lower.hasPrefix("/google.storage") { return "gcs" }
        if lower.hasPrefix("/google.bigtable") { return "bigtable" }
        if lower.hasPrefix("/google.longrunning") || lower.hasPrefix("/google.cloud.location") { return "" }
        if lower.contains("/storage/v1") || lower.hasPrefix("/upload/storage/") || lower.hasPrefix("/download/storage/") { return "gcs" }
        if lower.hasPrefix("/bigquery/") || lower.contains("/bigquery/v2") { return "bigquery" }
        if lower.hasPrefix("/compute/") || lower.contains("/compute.googleapis.com") { return "compute" }
        if lower.hasPrefix("/container/") || lower.contains("/container.googleapis.com") { return "gke" }
        if lower.hasPrefix("/run.googleapis.com") || (lower.hasPrefix("/v2/projects/") && (lower.contains("/services") || lower.contains("/jobs") || lower.contains("/workerpools") || lower.contains("/instances") || lower.contains("/revisions"))) { return "cloudrun" }
        if lower.contains("/v2/projects/") && lower.contains("/functions") { return "cloudfunctions" }
        if lower.hasPrefix("/v2/entries") || lower.contains("logging.googleapis.com") { return "logging" }
        if lower.contains("monitoring.googleapis.com") || lower.contains("/timeseries") || lower.contains("/metricdescriptors") { return "monitoring" }
        if lower.contains("eventarc.googleapis.com") || lower.contains("/triggers") { return "eventarc" }
        if lower.contains("identitytoolkit") || lower.contains("firebase") { return "firebaseauth" }
        if lower.contains("iamcredentials") || (lower.contains("/serviceaccounts/") && (lower.contains(":generateaccesstoken") || lower.contains(":signblob") || lower.contains(":signjwt") || lower.contains(":generateidtoken"))) { return "iamcredentials" }
        if lower.contains("/serviceaccounts") || lower.contains("iam.googleapis.com") { return "cloudiam" }
        if lower.hasPrefix("/v2/projects/") && lower.contains("/queues") { return "cloudtasks" }
        if lower.hasPrefix("/v1/projects/") && lower.contains("/jobs") { return "cloudscheduler" }
        if lower.contains("/secrets") { return "secretmanager" }
        if lower.contains("/keyrings") || lower.contains("/cryptokeys") { return "kms" }
        if lower.contains("/topics") || lower.contains("/subscriptions") || lower.contains("/snapshots") { return "pubsub" }
        if lower.contains("/documents") || (lower.hasPrefix("/v1/projects/") && lower.contains("/databases/")) { return "firestore" }
        if lower.hasPrefix("/v1/projects/") && (lower.contains(":lookup") || lower.contains(":runquery") || lower.contains(":allocateids")) { return "datastore" }
        if lower.contains("clouddns") || lower.contains("/managedzones") { return "clouddns" }
        if lower.contains("billingbudgets") { return "billingbudgets" }
        if lower.contains("/billinginfo") || lower.contains("cloudbilling") { return "cloudbilling" }
        if lower.hasPrefix("/v1/projects/") && lower.contains("/services") { return "serviceusage" }
        if lower.hasPrefix("/v1/projects") && !lower.contains("/locations/") { return "resourcemanager" }
        if lower.contains("managedkafka") || lower.contains("/kafka") { return "kafka" }
        if lower == "/v1/token" || lower.contains("sts.googleapis.com") { return "sts" }
        return lower.hasPrefix("/google.") ? "" : ""
    }

    // MARK: Floci AWS (HAR JSONL request log)

    static func parseFlociAWSEvents(_ text: String) -> [ActivityEvent] {
        var events: [ActivityEvent] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let request = obj["request"] as? [String: Any] else { continue }
            let timestampRaw = (obj["startedDateTime"] as? String) ?? ""
            guard let timestamp = ActivityDate.parse(timestampRaw) else { continue }
            let method = ((request["method"] as? String) ?? "GET").uppercased()
            let urlString = (request["url"] as? String) ?? ""
            guard let comps = URLComponents(string: urlString) else { continue }
            let path = comps.path.isEmpty ? "/" : comps.path
            let lowerPath = path.lowercased()
            if lowerPath.hasPrefix("/_floci") || lowerPath.hasPrefix("/health") || lowerPath.hasPrefix("/_floci-gcp") || lowerPath.hasPrefix("/q/") { continue }
            let headers = headerMap(request["headers"])
            let queries = queryNames(request, components: comps)
            let form = formFields(request, components: comps)
            let status = intValue((obj["response"] as? [String: Any])?["status"]) ?? 0

            var service = ""
            var operation = ""
            var target = headers["x-amz-target"] ?? ""

            if let targetValue = headers["x-amz-target"], let dot = targetValue.firstIndex(of: ".") {
                let prefix = String(targetValue[..<dot])
                operation = String(targetValue[targetValue.index(after: dot)...])
                service = awsServiceFromTarget(prefix)
                target = targetValue
            }
            if operation.isEmpty, let action = form["action"] ?? queries["action"], !action.isEmpty {
                operation = action
                service = awsServiceFromVersion(form["version"] ?? queries["version"]) ?? "aws"
                target = "Action=\(action)"
            }
            if operation.isEmpty {
                let rest = awsRestOperation(method: method, path: path, queries: queries, headers: headers)
                service = rest.service
                operation = rest.operation
            }
            guard !service.isEmpty, !operation.isEmpty else { continue }
            let display = service == "aws" ? "AWS" : ActivityNames.awsService(service)
            let requestID = headers["x-amz-request-id"] ?? headers["x-amzn-requestid"] ?? ""
            let id = requestID.isEmpty
                ? "floci-aws|\(timestampRaw)|\(method)|\(path)|\(status)|\(target)|\(operation)"
                : "floci-aws|\(requestID)"
            events.append(ActivityEvent(
                id: id,
                cloud: .aws,
                serviceID: service,
                service: display,
                operation: operation,
                status: status,
                timestamp: timestamp,
                detail: "\(method) \(path)"
            ))
        }
        return events.sorted { $0.timestamp > $1.timestamp }
    }

    private static func headerMap(_ raw: Any?) -> [String: String] {
        var map: [String: String] = [:]
        if let arr = raw as? [[String: Any]] {
            for item in arr {
                if let n = item["name"] as? String, let v = item["value"] as? String { map[n.lowercased()] = v }
            }
        }
        return map
    }

    private static func queryNames(_ request: [String: Any], components: URLComponents?) -> [String: String] {
        var map: [String: String] = [:]
        if let items = request["queryString"] as? [[String: Any]] {
            for item in items {
                if let name = item["name"] as? String {
                    map[name.lowercased()] = (item["value"] as? String) ?? ""
                }
            }
        }
        if map.isEmpty, let components, let items = components.queryItems {
            for item in items { map[item.name.lowercased()] = item.value ?? "" }
        }
        return map
    }

    private static func formFields(_ request: [String: Any], components: URLComponents?) -> [String: String] {
        var fields: [String: String] = [:]
        if let postData = request["postData"] as? [String: Any], let text = postData["text"] as? String {
            for pair in text.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard let key = parts.first else { continue }
                let rawValue = parts.count > 1 ? String(parts[1]) : ""
                let value = rawValue.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? rawValue
                fields[String(key).lowercased()] = value
            }
        }
        if let components, let items = components.queryItems {
            for item in items where fields[item.name.lowercased()] == nil {
                fields[item.name.lowercased()] = item.value ?? ""
            }
        }
        return fields
    }

    private static func awsServiceFromTarget(_ prefix: String) -> String {
        let lower = prefix.lowercased()
        if let mapped = targetServiceMap[lower] { return mapped }
        var value = lower
        if value.hasPrefix("amazon") { value.removeFirst(6) }
        else if value.hasPrefix("aws") { value.removeFirst(3) }
        if let underscore = value.firstIndex(of: "_") { value = String(value[..<underscore]) }
        if ActivityNames.aws[value] != nil { return value }
        let normalized = value.replacingOccurrences(of: #"\d+$"#, with: "", options: .regularExpression)
        if ActivityNames.aws[normalized] != nil { return normalized }
        return normalized.isEmpty ? "aws" : normalized
    }

    private static func awsServiceFromVersion(_ version: String?) -> String? {
        guard let version, !version.isEmpty else { return nil }
        return versionServiceMap[version]
    }

    private static func awsRestOperation(method: String, path: String, queries: [String: String], headers: [String: String]) -> (service: String, operation: String) {
        let lower = path.lowercased()
        let segments = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if lower.hasPrefix("/2015-03-31") || lower.hasPrefix("/2018-10-31") {
            return ("lambda", lambdaOperation(method: method, segments: segments))
        }
        if lower.hasPrefix("/restapis") || lower.hasPrefix("/domainnames") || lower.hasPrefix("/vpclinks") {
            return ("apigateway", genericRestOperation(method: method, segments: segments))
        }
        if lower.hasPrefix("/v2/apis") || lower.hasPrefix("/v2/domainnames") {
            return ("apigatewayv2", genericRestOperation(method: method, segments: segments))
        }
        if lower.hasPrefix("/v2/email") {
            return ("ses", genericRestOperation(method: method, segments: segments))
        }
        if lower.hasPrefix("/2020-05-31") {
            return ("cloudfront", genericRestOperation(method: method, segments: segments))
        }
        if lower.hasPrefix("/2013-04-01") {
            return ("route53", genericRestOperation(method: method, segments: segments))
        }
        if lower.contains("/opensearch/") || lower.hasPrefix("/2021-01-01/opensearch") {
            return ("opensearch", genericRestOperation(method: method, segments: segments))
        }
        if lower.hasPrefix("/2015-02-01") || lower.hasPrefix("/2016-09-29") {
            return ("codebuild", genericRestOperation(method: method, segments: segments))
        }
        return ("s3", s3Operation(method: method, path: path, queries: queries, headers: headers))
    }

    private static func lambdaOperation(method: String, segments: [String]) -> String {
        guard segments.count >= 2 else { return genericRestOperation(method: method, segments: segments) }
        let version = segments[0]
        if version == "2015-03-31", segments[1] == "functions" {
            if segments.count == 2 {
                switch method { case "GET": return "ListFunctions"; case "POST": return "CreateFunction"; default: return "FunctionRequest" }
            }
            if segments.count == 3 {
                switch method { case "GET": return "GetFunction"; case "DELETE": return "DeleteFunction"; case "PUT", "PATCH": return "UpdateFunction"; default: return "FunctionRequest" }
            }
            let tail = segments[3].lowercased()
            switch tail {
            case "invocations": return "Invoke"
            case "code": return method == "PUT" ? "UpdateFunctionCode" : "GetFunctionCode"
            case "configuration": return method == "PUT" ? "UpdateFunctionConfiguration" : "GetFunctionConfiguration"
            case "concurrency": return method == "PUT" ? "PutFunctionConcurrency" : (method == "DELETE" ? "DeleteFunctionConcurrency" : "GetFunctionConcurrency")
            case "policy": return method == "POST" ? "AddPermission" : (method == "DELETE" ? "RemovePermission" : "GetPolicy")
            case "aliases": return method == "POST" ? "CreateAlias" : (method == "DELETE" ? "DeleteAlias" : (method == "PUT" ? "UpdateAlias" : "ListAliases"))
            case "versions": return "ListVersionsByFunction"
            case "tags": return "ListTags"
            default: return genericRestOperation(method: method, segments: segments)
            }
        }
        return genericRestOperation(method: method, segments: segments)
    }

    private static func genericRestOperation(method: String, segments: [String]) -> String {
        let resource = segments.last(where: { seg in
            seg.first?.isLetter == true && seg.allSatisfy { $0.isLetter || $0 == "_" }
        }) ?? "Resource"
        let singular = singularize(resource)
        let verb: String
        switch method {
        case "GET": verb = "Get"
        case "POST": verb = "Create"
        case "PUT", "PATCH": verb = "Update"
        case "DELETE": verb = "Delete"
        default: verb = method.capitalized
        }
        return verb + singular
    }

    private static func singularize(_ value: String) -> String {
        let lower = value.lowercased()
        if lower.hasSuffix("ies"), value.count > 3 { return String(value.dropLast(3)) + "y" }
        if lower.hasSuffix("sses") || lower.hasSuffix("ches") || lower.hasSuffix("shes") || lower.hasSuffix("xes") { return String(value.dropLast(2)) }
        if lower.hasSuffix("s"), !lower.hasSuffix("ss"), value.count > 1 { return String(value.dropLast()) }
        return value
    }

    static func s3Operation(method: String, path: String, queries: [String: String], headers: [String: String]) -> String {
        let m = method.uppercased()
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.isEmpty { return m == "GET" ? "ListBuckets" : "BucketRequest" }
        let hasObject = parts.count > 1
        let q = Set(queries.keys.map { $0.lowercased() })
        let queryValues = Dictionary(uniqueKeysWithValues: queries.map { ($0.key.lowercased(), $0.value) })

        if let uploadID = queryValues["uploadid"], !uploadID.isEmpty {
            switch m {
            case "PUT": return headers["x-amz-copy-source"] != nil ? "UploadPartCopy" : "UploadPart"
            case "POST": return "CompleteMultipartUpload"
            case "DELETE": return "AbortMultipartUpload"
            case "GET": return "ListParts"
            default: return "MultipartRequest"
            }
        }
        if q.contains("uploads") {
            if hasObject { return m == "POST" ? "CreateMultipartUpload" : "MultipartRequest" }
            return m == "GET" ? "ListMultipartUploads" : "MultipartRequest"
        }
        if q.contains("delete") && m == "POST" { return "DeleteObjects" }
        if let sub = s3Subresource(method: m, queries: queries, hasObject: hasObject) { return sub }

        if !hasObject {
            switch m {
            case "PUT": return "CreateBucket"
            case "DELETE": return "DeleteBucket"
            case "HEAD": return "HeadBucket"
            case "GET":
                if q.contains("versions") { return "ListObjectVersions" }
                return queryValues["list-type"] == "2" ? "ListObjectsV2" : "ListObjects"
            case "POST": return "BucketRequest"
            default: return "BucketRequest"
            }
        }
        if headers["x-amz-copy-source"] != nil && m == "PUT" { return "CopyObject" }
        switch m {
        case "GET": return "GetObject"
        case "HEAD": return "HeadObject"
        case "PUT": return "PutObject"
        case "DELETE": return "DeleteObject"
        case "POST":
            if q.contains("restore") { return "RestoreObject" }
            if q.contains("select") { return "SelectObjectContent" }
            return "ObjectRequest"
        default: return "ObjectRequest"
        }
    }

    private static func s3Subresource(method: String, queries: [String: String], hasObject: Bool) -> String? {
        let q = Set(queries.keys.map { $0.lowercased() })
        let bucketMap: [(String, String)] = [
            ("website", "BucketWebsite"), ("acl", "BucketAcl"), ("tagging", "BucketTagging"),
            ("versioning", "BucketVersioning"), ("policy", "BucketPolicy"), ("policyStatus", "BucketPolicyStatus"),
            ("cors", "BucketCors"), ("lifecycle", "BucketLifecycle"), ("encryption", "BucketEncryption"),
            ("notification", "BucketNotification"), ("logging", "BucketLogging"), ("replication", "BucketReplication"),
            ("accelerate", "BucketAccelerate"), ("requestpayment", "BucketRequestPayment"),
            ("publicaccessblock", "BucketPublicAccessBlock"), ("ownershipcontrols", "BucketOwnershipControls"),
            ("object-lock", "ObjectLockConfiguration"), ("location", "BucketLocation")
        ]
        if hasObject {
            if q.contains("tagging") {
                switch method { case "GET": return "GetObjectTagging"; case "PUT": return "PutObjectTagging"; case "DELETE": return "DeleteObjectTagging"; default: break }
            }
            if q.contains("acl") {
                switch method { case "GET": return "GetObjectAcl"; case "PUT": return "PutObjectAcl"; default: break }
            }
            if q.contains("retention") {
                switch method { case "GET": return "GetObjectRetention"; case "PUT": return "PutObjectRetention"; default: break }
            }
            if q.contains("legal-hold") {
                switch method { case "GET": return "GetObjectLegalHold"; case "PUT": return "PutObjectLegalHold"; default: break }
            }
            if q.contains("torrent") && method == "GET" { return "GetObjectTorrent" }
            if q.contains("attributes") && method == "GET" { return "GetObjectAttributes" }
            return nil
        }
        let lowered = Dictionary(uniqueKeysWithValues: queries.map { ($0.key.lowercased(), $0.value) })
        for (key, suffix) in bucketMap {
            guard lowered[key] != nil else { continue }
            if suffix == "BucketLocation" { return method == "GET" ? "GetBucketLocation" : "BucketRequest" }
            if suffix == "BucketPolicyStatus" { return "GetBucketPolicyStatus" }
            switch method {
            case "GET": return "Get" + suffix
            case "PUT": return "Put" + suffix
            case "DELETE": return "Delete" + suffix
            case "HEAD": return "Head" + suffix
            default: return "Get" + suffix
            }
        }
        return nil
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? NSNumber { return value.intValue }
        if let value = raw as? String { return Int(value) }
        return nil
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
            switch snapshot?.gcp.provider ?? .floci {
            case .floci:
                let logsResult = Shell.run("docker", ["logs", "--tail", "300", "floci-gcp"], timeout: 8, env: env)
                if logsResult.ok {
                    sample.events.append(contentsOf: FlociActivityParser.parseFlociGCPLogs(logsResult.out + "\n" + logsResult.err))
                }
            case .localCloud:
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
        }
        if snapshot?.aws.state == .running, snapshot?.docker.reachable == true {
            switch snapshot?.aws.provider ?? .floci {
            case .floci:
                let logResult = Shell.run("docker", ["exec", "floci-aws", "sh", "-c", "tail -n 200 /app/data/floci-requests.jsonl 2>/dev/null"], timeout: 8, env: env)
                if logResult.ok {
                    sample.events.append(contentsOf: FlociActivityParser.parseFlociAWSEvents(logResult.out))
                }
            case .localStack:
                let logsResult = Shell.run("docker", ["logs", "--tail", "160", "localstack"], timeout: 8, env: env)
                if logsResult.ok {
                    sample.events.append(contentsOf: ActivityParser.parseLocalStackLogs(logsResult.out + "\n" + logsResult.err))
                }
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
                ActivityColumn(cloud: .gcp, providerName: model.gcp.provider.displayName, events: model.recentActivities(for: .gcp, limit: 4))
                Divider().frame(height: 108)
                ActivityColumn(cloud: .aws, providerName: model.aws.provider.displayName, events: model.recentActivities(for: .aws, limit: 4))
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
    let providerName: String
    let events: [ActivityEvent]

    private var accent: Color {
        cloud == .gcp ? Color(red: 0.16, green: 0.45, blue: 0.96) : Color(red: 0.93, green: 0.56, blue: 0.12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text("\(cloud.label) · \(providerName)")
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

    let flociGCPLog = """
    2026-12-28 17:37:49,439 INFO  [io.flo.gcp.lif.GrpcServerManager] Incoming request: POST /google.firestore.v1.Firestore/Commit, content-type=application/grpc
    2026-12-28 17:37:49,472 INFO  [io.flo.gcp.lif.GrpcServerManager] Incoming request: POST /bigquery/v2/projects/floci-local/jobs?prettyPrint=false, content-type=application/json
    2026-12-28 17:38:10,411 INFO  [io.flo.gcp.lif.GrpcServerManager] Incoming request: POST /v1/projects/floci-local/secrets?secretId=my-secret, content-type=application/json
    2026-12-28 17:38:25,549 INFO  [io.flo.gcp.lif.GrpcServerManager] Incoming request: POST /v2/projects/floci-local/locations/us-central1/queues, content-type=application/json
    2026-12-28 17:38:30,100 INFO  [io.flo.gcp.lif.GrpcServerManager] Incoming request: GET /_floci/health, content-type=null
    2026-12-28 17:38:31,100 INFO  [io.flo.gcp.ser.s3.S3Service] stored object
    """
    let flociGCP = FlociActivityParser.parseFlociGCPLogs(flociGCPLog)
    guard flociGCP.count == 4,
          flociGCP.contains(where: { $0.service == "Firestore" && $0.operation == "Commit" }),
          flociGCP.contains(where: { $0.service == "BigQuery" && $0.operation == "Query" }),
          flociGCP.contains(where: { $0.service == "Secret Manager" && $0.operation == "CreateSecret" }),
          flociGCP.contains(where: { $0.service == "Cloud Tasks" && $0.operation == "CreateQueue" }) else { return false }

    let flociAWSLines = """
    {"startedDateTime":"2026-12-28T17:47:53.111183405Z","time":1,"request":{"method":"PUT","url":"http://127.0.0.1:4566/bucket-name","headers":[],"queryString":[],"postData":{"text":""}},"response":{"status":200,"headers":[{"name":"x-amz-request-id","value":"REQCREATEBUCKET"}]}}
    {"startedDateTime":"2026-12-28T17:47:53.114689983Z","time":1,"request":{"method":"PUT","url":"http://127.0.0.1:4566/bucket-name/a.txt","headers":[],"queryString":[],"postData":{"text":""}},"response":{"status":200,"headers":[{"name":"x-amz-request-id","value":"REQPUTOBJECT"}]}}
    {"startedDateTime":"2026-12-28T17:47:53.126434715Z","time":0,"request":{"method":"GET","url":"http://127.0.0.1:4566/bucket-name/a.txt","headers":[],"queryString":[],"postData":{"text":""}},"response":{"status":200,"headers":[{"name":"x-amz-request-id","value":"REQGETOBJECT"}]}}
    {"startedDateTime":"2026-12-28T17:47:53.129527627Z","time":0,"request":{"method":"GET","url":"http://127.0.0.1:4566/bucket-name?website","headers":[],"queryString":[{"name":"website","value":""}],"postData":{"text":""}},"response":{"status":404,"headers":[{"name":"x-amz-request-id","value":"REQGETWEBSITE"}]}}
    {"startedDateTime":"2026-12-28T17:47:53.140669902Z","time":0,"request":{"method":"POST","url":"http://127.0.0.1:4566/","headers":[{"name":"X-Amz-Target","value":"AmazonSQS.SendMessage"}],"queryString":[],"postData":{"text":"{\\"QueueUrl\\":\\"x\\"}"}},"response":{"status":200,"headers":[{"name":"x-amzn-RequestId","value":"REQSQS"}]}}
    """
    let flociAWS = FlociActivityParser.parseFlociAWSEvents(flociAWSLines)
    guard flociAWS.count == 5,
          flociAWS.contains(where: { $0.service == "S3" && $0.operation == "CreateBucket" && $0.status == 200 }),
          flociAWS.contains(where: { $0.service == "S3" && $0.operation == "PutObject" }),
          flociAWS.contains(where: { $0.service == "S3" && $0.operation == "GetObject" }),
          flociAWS.contains(where: { $0.service == "S3" && $0.operation == "GetBucketWebsite" && $0.failed }),
          flociAWS.contains(where: { $0.service == "SQS" && $0.operation == "SendMessage" }) else { return false }
    return true
}
