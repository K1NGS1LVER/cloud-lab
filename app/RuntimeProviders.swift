import Foundation
import SwiftUI

enum GCPRuntime: String, Codable, CaseIterable, Identifiable {
    case floci = "floci-gcp"
    case localCloud = "localcloud"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .floci: return "Floci GCP"
        case .localCloud: return "LocalCloud"
        }
    }

    var containerName: String {
        switch self {
        case .floci: return "floci-gcp"
        case .localCloud: return "localcloud"
        }
    }

    var port: Int {
        switch self {
        case .floci: return 4588
        case .localCloud: return 5380
        }
    }

    var defaultImage: String {
        switch self {
        case .floci: return "floci/floci-gcp:0.16.0"
        case .localCloud: return "agentcloud/localcloud:lite"
        }
    }

    var dockerRepo: String {
        switch self {
        case .floci: return "floci/floci-gcp"
        case .localCloud: return "agentcloud/localcloud"
        }
    }

    var isFloci: Bool { self == .floci }

    var roleLabel: String { self == .floci ? "Primary" : "Fallback" }

    var summary: String {
        switch self {
        case .floci: return "MIT, no account or auth token · 28 services on :4588"
        case .localCloud: return "LocalCloud CLI + lite image · 23 services on :5380"
        }
    }
}

enum AWSRuntime: String, Codable, CaseIterable, Identifiable {
    case floci = "floci"
    case localStack = "localstack"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .floci: return "Floci"
        case .localStack: return "LocalStack"
        }
    }

    var containerName: String {
        switch self {
        case .floci: return "floci-aws"
        case .localStack: return "localstack"
        }
    }

    var port: Int { 4566 }

    var defaultImage: String {
        switch self {
        case .floci: return "floci/floci:2.7.0"
        case .localStack: return "localstack/localstack:4.14.0"
        }
    }

    var dockerRepo: String {
        switch self {
        case .floci: return "floci/floci"
        case .localStack: return "localstack/localstack"
        }
    }

    var isFloci: Bool { self == .floci }

    var roleLabel: String { self == .floci ? "Primary" : "Fallback" }

    var summary: String {
        switch self {
        case .floci: return "MIT, no account or auth token · 139 services on :4566"
        case .localStack: return "LocalStack Community 4.14.0 · 35 services on :4566"
        }
    }
}

struct ProviderConfig: Codable, Equatable {
    var gcp: GCPRuntime = .floci
    var aws: AWSRuntime = .floci
    var flociGcpImage: String = GCPRuntime.floci.defaultImage
    var flociAwsImage: String = AWSRuntime.floci.defaultImage

    init() {}

    private enum CodingKeys: String, CodingKey {
        case gcp, aws, flociGcpImage, flociAwsImage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        gcp = try container.decodeIfPresent(GCPRuntime.self, forKey: .gcp) ?? .floci
        aws = try container.decodeIfPresent(AWSRuntime.self, forKey: .aws) ?? .floci
        flociGcpImage = try container.decodeIfPresent(String.self, forKey: .flociGcpImage) ?? GCPRuntime.floci.defaultImage
        flociAwsImage = try container.decodeIfPresent(String.self, forKey: .flociAwsImage) ?? AWSRuntime.floci.defaultImage
    }

    func image(for cloud: CloudKind) -> String {
        switch cloud {
        case .gcp: return gcp == .floci ? flociGcpImage : GCPRuntime.localCloud.defaultImage
        case .aws: return aws == .floci ? flociAwsImage : AWSRuntime.localStack.defaultImage
        }
    }
}

enum ProviderStore {
    static var fileURL: URL {
        URL(fileURLWithPath: "\(Shell.projectRoot)/providers.json")
    }

    static func load(from url: URL = fileURL) -> ProviderConfig {
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(ProviderConfig.self, from: data) else {
            return ProviderConfig()
        }
        return config
    }

    static func save(_ config: ProviderConfig, to url: URL = fileURL) -> String? {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

extension ProviderConfig {
    func runtimeName(for cloud: CloudKind) -> String {
        switch cloud {
        case .gcp: return gcp.displayName
        case .aws: return aws.displayName
        }
    }

    func containerName(for cloud: CloudKind) -> String {
        switch cloud {
        case .gcp: return gcp.containerName
        case .aws: return aws.containerName
        }
    }

    func providerRole(for cloud: CloudKind) -> String {
        switch cloud {
        case .gcp: return gcp.roleLabel
        case .aws: return aws.roleLabel
        }
    }
}
