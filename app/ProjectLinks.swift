import SwiftUI
import AppKit
import Combine
import Foundation

enum ProjectCloud: String, Codable, CaseIterable, Identifiable {
    case gcp, aws, both

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gcp: return "GCP"
        case .aws: return "AWS"
        case .both: return "GCP + AWS"
        }
    }

    var color: Color {
        switch self {
        case .gcp: return Palette.gcp
        case .aws: return Palette.aws
        case .both: return Palette.accent
        }
    }

    func next(_ delta: Int) -> ProjectCloud {
        let all = ProjectCloud.allCases
        guard let index = all.firstIndex(of: self), !all.isEmpty else { return self }
        let count = all.count
        return all[((index + delta) % count + count) % count]
    }
}

struct ProjectLink: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var url: String
    var cloud: ProjectCloud
    var createdAt: Date?

    init(id: UUID = UUID(), name: String, url: String, cloud: ProjectCloud = .gcp, createdAt: Date? = Date()) {
        self.id = id
        self.name = name
        self.url = url
        self.cloud = cloud
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, url, cloud, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        url = try container.decode(String.self, forKey: .url)
        cloud = try container.decodeIfPresent(ProjectCloud.self, forKey: .cloud) ?? .gcp
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(url, forKey: .url)
        try container.encode(cloud, forKey: .cloud)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
    }

    var parsedURL: URL? {
        URL(string: url)
    }

    var displayURL: String {
        guard let components = URLComponents(string: url) else { return url }
        let host = components.host ?? url
        let port = components.port.map { ":\($0)" } ?? ""
        let path = components.path == "/" ? "" : components.path
        let query = components.query.map { "?\($0)" } ?? ""
        return host + port + path + query
    }
}

enum ProjectLinkStore {
    static var fileURL: URL {
        URL(fileURLWithPath: "\(Shell.projectRoot)/projects.json")
    }

    static func load(from url: URL = fileURL) -> [ProjectLink] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ProjectLink].self, from: data)) ?? []
    }

    static func save(_ links: [ProjectLink], to url: URL = fileURL) -> String? {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(links)
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func normalizeURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }
        var candidate = trimmed
        if !candidate.contains("://") {
            let host = candidate.lowercased().split(separator: "/").first?.split(separator: ":").first.map(String.init) ?? ""
            let isLocal = host == "localhost" || host == "127.0.0.1" || host == "0.0.0.0" || host == "::1" || host.hasSuffix(".local")
            candidate = "\(isLocal ? "http" : "https")://\(candidate)"
        }
        guard let components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              URL(string: candidate) != nil else { return nil }
        return candidate
    }

    static func defaultName(for urlString: String) -> String {
        guard let components = URLComponents(string: urlString), let host = components.host else { return "Local app" }
        let lower = host.lowercased()
        if lower == "localhost" || lower == "127.0.0.1" || lower == "0.0.0.0" {
            let port = components.port.map { ":\($0)" } ?? ""
            return "Local app\(port)"
        }
        return host
    }
}

final class ProjectLinksState: ObservableObject {
    enum Focus {
        case list, editor
    }

    static let baseControls = ["name", "url", "cloud", "save"]
    static let editControls = ["name", "url", "cloud", "save", "delete"]

    @Published var focus: Focus = .list
    @Published var selectedLinkID: UUID?
    @Published var selectedControl: String = "name"
    @Published var editingField: String?
    @Published var draftName: String = ""
    @Published var draftURL: String = ""
    @Published var draftCloud: ProjectCloud = .gcp
    @Published var editingID: UUID?
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    var controls: [String] {
        editingID == nil ? Self.baseControls : Self.editControls
    }

    func prepare(projects: [ProjectLink], startNew: Bool) {
        editingField = nil
        errorMessage = nil
        statusMessage = nil
        selectedControl = "name"
        selectedLinkID = projects.first?.id
        if startNew || projects.isEmpty {
            startNewLink(clearSelection: true)
        } else if let first = projects.first {
            selectedLinkID = first.id
            loadDraft(first)
            focus = .list
        }
    }

    func startNewLink(clearSelection: Bool = true) {
        if clearSelection { selectedLinkID = nil }
        editingID = nil
        draftName = ""
        draftURL = ""
        draftCloud = .gcp
        selectedControl = "name"
        editingField = nil
        errorMessage = nil
        statusMessage = nil
        focus = .editor
    }

    func loadDraft(_ link: ProjectLink) {
        editingID = link.id
        draftName = link.name
        draftURL = link.url
        draftCloud = link.cloud
    }

    func select(_ link: ProjectLink) {
        selectedLinkID = link.id
        loadDraft(link)
        focus = .list
        selectedControl = "name"
        editingField = nil
        errorMessage = nil
        statusMessage = nil
    }

    func moveListSelection(delta: Int, projects: [ProjectLink]) -> UUID? {
        guard !projects.isEmpty else { selectedLinkID = nil; return nil }
        guard let current = selectedLinkID, let index = projects.firstIndex(where: { $0.id == current }) else {
            return delta >= 0 ? projects.first?.id : projects.last?.id
        }
        let next = min(max(0, index + delta), projects.count - 1)
        return projects[next].id
    }

    func moveEditorSelection(_ delta: Int) {
        let order = controls
        guard !order.isEmpty else { return }
        guard let index = order.firstIndex(of: selectedControl) else {
            selectedControl = delta >= 0 ? order[0] : order[order.count - 1]
            return
        }
        let next = min(max(0, index + delta), order.count - 1)
        selectedControl = order[next]
    }

    func moveEditorHorizontal(_ delta: Int) {
        switch selectedControl {
        case "cloud":
            draftCloud = draftCloud.next(delta)
            errorMessage = nil
            statusMessage = nil
        case "save", "delete":
            guard editingID != nil else { return }
            selectedControl = selectedControl == "save" ? "delete" : "save"
        case "name":
            if delta > 0 { selectedControl = "url" }
        case "url":
            if delta < 0 { selectedControl = "name" }
        default:
            break
        }
    }

    func cycleCloud() {
        draftCloud = draftCloud.next(1)
        errorMessage = nil
        statusMessage = nil
    }

    func appendText(_ text: String) {
        guard let field = editingField else { return }
        if field == "name" { draftName += text } else if field == "url" { draftURL += text }
        errorMessage = nil
        statusMessage = nil
    }

    func deleteLastCharacter() {
        guard let field = editingField else { return }
        if field == "name" {
            if !draftName.isEmpty { draftName.removeLast() }
        } else if field == "url" {
            if !draftURL.isEmpty { draftURL.removeLast() }
        }
        errorMessage = nil
        statusMessage = nil
    }

    func finishSave(_ link: ProjectLink, wasEditing: Bool) {
        selectedLinkID = link.id
        loadDraft(link)
        focus = .list
        selectedControl = "name"
        editingField = nil
        errorMessage = nil
        statusMessage = wasEditing ? "Changes saved" : "Link added"
    }

    func finishDelete(next: ProjectLink?) {
        if let next {
            selectedLinkID = next.id
            loadDraft(next)
            focus = .list
            selectedControl = "name"
            editingField = nil
            errorMessage = nil
            statusMessage = "Link removed"
        } else {
            startNewLink(clearSelection: true)
            statusMessage = "Link removed"
        }
    }

    var selectedLabel: String {
        if focus == .list {
            if selectedLinkID == nil { return "No links" }
            return draftName.isEmpty ? "Link row" : "Link: \(draftName)"
        }
        let base: String
        switch selectedControl {
        case "name": base = editingField == "name" ? "Name field · editing" : "Name field"
        case "url": base = editingField == "url" ? "URL field · editing" : "URL field"
        case "cloud": base = "Cloud: \(draftCloud.label)"
        case "save": base = editingID == nil ? "Add link" : "Save changes"
        case "delete": base = "Remove link"
        default: base = ""
        }
        return base
    }
}

// MARK: - Main-window strip

struct CloudTag: View {
    let cloud: ProjectCloud

    var body: some View {
        Text(cloud.label)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(cloud.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(cloud.color.opacity(0.16)))
            .fixedSize()
    }
}

struct ProjectsStrip: View {
    @EnvironmentObject var model: AppModel

    private var accent: Color { Palette.textSecondary }

    var body: some View {
        HStack(spacing: 14) {
            IconBadge(systemName: "link", color: accent, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text("Projects")
                    .font(.system(size: 14, weight: .semibold))
                Text(model.projects.isEmpty
                     ? "Add a local app URL like http://localhost:8501"
                     : "\(model.projects.count) linked project\(model.projects.count == 1 ? "" : "s")")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)

            if !model.projects.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.projects) { link in
                            Button {
                                model.openProjectLink(link)
                            } label: {
                                HStack(spacing: 7) {
                                    Circle().fill(link.cloud.color).frame(width: 7, height: 7)
                                    Text(link.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .lineLimit(1)
                                    Text(link.displayURL)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(Palette.textSecondary)
                                        .lineLimit(1)
                                    CloudTag(cloud: link.cloud)
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Palette.textSecondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.text.opacity(0.045)))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.text.opacity(0.08), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .help("Open \(link.url) · connected to \(link.cloud.label)")
                            .keyboardTarget("project.\(link.id.uuidString)")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 8)
            }

            Button {
                model.openProjectLinks(new: model.projects.isEmpty)
            } label: {
                Label(model.projects.isEmpty ? "Add link" : "Manage links", systemImage: model.projects.isEmpty ? "plus" : "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .tint(Palette.textSecondary)
            .help("Open the project links window (p)")
            .keyboardTarget("projects.manage")
        }
        .controlSize(.regular)
        .cardStyle(padding: 16)
    }
}

// MARK: - Project links sheet

struct ProjectLinksSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var state: ProjectLinksState

    private var editorFocused: Bool { state.focus == .editor }
    private var fieldEditing: String? { state.editingField }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 16) {
                savedPane
                    .frame(width: 300, alignment: .leading)
                Divider()
                editorPane
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(18)
            Divider()
            footer
        }
        .frame(width: 840, height: 560)
        .foregroundStyle(Palette.text)
        .tint(Palette.textSecondary)
        .background(Palette.windowBackground)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 10) {
            IconBadge(systemName: "link", color: Palette.textSecondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Project links")
                    .font(.system(size: 16, weight: .semibold))
                Text("Save local app URLs and mark which cloud runtime they use.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button("Close") { model.closeProjects() }
                .buttonStyle(.bordered)
                .focusEffectDisabled()
                .keyboardShortcut(.cancelAction)
        }
        .padding(16)
    }

    private var savedPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Saved links")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                Spacer()
                Button {
                    model.beginNewProjectLink()
                } label: {
                    Label("New", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .focusEffectDisabled()
                .help("Start a new project link (n)")
            }
            if model.projects.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No saved links yet")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Press n or click New to add a local URL, such as http://localhost:8501.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.text.opacity(0.04)))
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.projects) { link in
                            ProjectLinkRow(
                                link: link,
                                selected: state.selectedLinkID == link.id,
                                keyboardSelected: state.focus == .list && state.selectedLinkID == link.id,
                                onSelect: { model.selectProjectLink(link.id) },
                                onOpen: { model.openProjectLink(link) }
                            )
                        }
                    }
                }
            }
            Text("j/k select · Enter open · e edit · n new · Tab form")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var editorPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.editingID == nil ? "New link" : "Edit link")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(state.editingID == nil ? "Give the app a name, URL, and connected cloud." : "Update the selected app link, or open it from the list.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.textSecondary)
            }

            fieldBox(
                label: "Name",
                field: "name",
                text: state.draftName,
                placeholder: "Optional — defaults to the host name",
                help: "Shown on the Projects strip in the main window."
            )
            fieldBox(
                label: "URL",
                field: "url",
                text: state.draftURL,
                placeholder: "http://localhost:8501",
                help: "Press Enter to edit, Esc to leave the field. ⌘V pastes."
            )
            cloudBox

            if let error = state.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.alert)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let status = state.statusMessage {
                Label(status, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.accent)
            }

            HStack(spacing: 10) {
                Button {
                    model.activateProjectControl("save")
                } label: {
                    Label(state.editingID == nil ? "Add link" : "Save changes", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Palette.onAccent)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accentFill)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(state.draftURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Save this project link (⌘↩)")
                .vimFocusRing(editorFocused && state.selectedControl == "save" && fieldEditing == nil)

                if state.editingID != nil {
                    Button(role: .destructive) {
                        model.activateProjectControl("delete")
                    } label: {
                        Label("Remove link", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .help("Remove the selected project link")
                    .vimFocusRing(editorFocused && state.selectedControl == "delete" && fieldEditing == nil)
                }
                Spacer()
            }
            Text("You can type localhost:8501 — Cloud Lab adds http:// for local addresses.")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func fieldBox(label: String, field: String, text: String, placeholder: String, help: String) -> some View {
        let selected = editorFocused && state.selectedControl == field
        let editing = fieldEditing == field
        return VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.textSecondary)
            HStack(spacing: 1) {
                if text.isEmpty && !editing {
                    Text(placeholder)
                        .font(.system(size: 12.5, design: field == "url" ? .monospaced : .default))
                        .foregroundStyle(Palette.textSecondary)
                } else {
                    Text(text)
                        .font(.system(size: 12.5, design: field == "url" ? .monospaced : .default))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    if editing {
                        Text("▏")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.text.opacity(0.05)))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(selected || editing ? Palette.accent : Palette.text.opacity(0.12), lineWidth: selected || editing ? 2 : 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                model.editProjectField(field)
            }
            Text(help)
                .font(.system(size: 10))
                .foregroundStyle(Palette.textTertiary)
        }
    }

    private var cloudBox: some View {
        let selected = editorFocused && state.selectedControl == "cloud" && fieldEditing == nil
        return VStack(alignment: .leading, spacing: 5) {
            Text("Connected cloud")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.textSecondary)
            HStack(spacing: 7) {
                ForEach(ProjectCloud.allCases) { cloud in
                    Button {
                        model.selectProjectCloud(cloud)
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(cloud.color).frame(width: 7, height: 7)
                            Text(cloud.label)
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(state.draftCloud == cloud ? cloud.color.opacity(0.16) : Palette.text.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(state.draftCloud == cloud ? cloud.color.opacity(0.65) : Palette.text.opacity(0.08), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.text.opacity(0.03)))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Palette.accent : Palette.text.opacity(0.07), lineWidth: selected ? 2 : 1)
        )
        .vimFocusRing(selected, radius: 10)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "keyboard")
            Text("j/k select or move · h/l cloud or actions · Enter edit/activate · n new · e edit · Esc back/close")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            Text("Selected: \(state.selectedLabel)")
                .foregroundStyle(Palette.accent)
                .lineLimit(1)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(Palette.textSecondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct ProjectLinkRow: View {
    let link: ProjectLink
    let selected: Bool
    let keyboardSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(link.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        CloudTag(cloud: link.cloud)
                    }
                    Text(link.displayURL)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onOpen) {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.accent)
            }
            .buttonStyle(.plain)
            .help("Open \(link.url)")
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Palette.accent.opacity(0.13) : Palette.text.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected ? Palette.accent.opacity(0.45) : Palette.text.opacity(0.07), lineWidth: 1)
        )
        .vimFocusRing(keyboardSelected)
    }
}

func projectLinksSelfTest() -> Bool {
    guard ProjectLinkStore.normalizeURL("localhost:8501") == "http://localhost:8501",
          ProjectLinkStore.normalizeURL("http://localhost:8501") == "http://localhost:8501",
          ProjectLinkStore.normalizeURL("127.0.0.1:8000/app") == "http://127.0.0.1:8000/app",
          ProjectLinkStore.normalizeURL("example.com/app") == "https://example.com/app",
          ProjectLinkStore.normalizeURL("https://example.com") == "https://example.com",
          ProjectLinkStore.normalizeURL("  ") == nil,
          ProjectLinkStore.normalizeURL("http://") == nil,
          ProjectLinkStore.normalizeURL("not a url") == nil else { return false }

    guard ProjectLinkStore.defaultName(for: "http://localhost:8501") == "Local app:8501",
          ProjectLinkStore.defaultName(for: "https://example.com/app") == "example.com" else { return false }

    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cloudlab-projects-test-\(UUID().uuidString).json")
    let a = ProjectLink(name: "Streamlit app", url: "http://localhost:8501", cloud: .gcp)
    let b = ProjectLink(name: "Worker", url: "https://worker.example.com", cloud: .aws)
    let saveError = ProjectLinkStore.save([a, b], to: tempURL)
    let loaded = ProjectLinkStore.load(from: tempURL)
    try? FileManager.default.removeItem(at: tempURL)
    guard saveError == nil, loaded.count == 2, loaded[0].id == a.id, loaded[1].cloud == .aws, loaded[0].displayURL == "localhost:8501" else { return false }

    let legacy = #"[{"name":"Legacy","url":"http://localhost:9000"}]"#.data(using: .utf8)!
    let legacyLinks = try? JSONDecoder().decode([ProjectLink].self, from: legacy)
    guard legacyLinks?.count == 1, legacyLinks?[0].cloud == .gcp else { return false }

    let state = ProjectLinksState()
    state.prepare(projects: [a, b], startNew: false)
    guard state.focus == .list, state.selectedLinkID == a.id, state.editingID == a.id, state.draftURL == a.url, state.controls.contains("delete") else { return false }
    guard state.moveListSelection(delta: 1, projects: [a, b]) == b.id else { return false }
    state.select(b)
    guard state.selectedLinkID == b.id, state.focus == .list, state.editingID == b.id else { return false }
    state.focus = .editor
    state.selectedControl = "name"
    state.moveEditorSelection(1)
    guard state.selectedControl == "url" else { return false }
    state.moveEditorSelection(1)
    guard state.selectedControl == "cloud" else { return false }
    state.moveEditorHorizontal(1)
    guard state.draftCloud == .both else { return false }
    state.moveEditorSelection(1)
    guard state.selectedControl == "save" else { return false }
    state.moveEditorHorizontal(1)
    guard state.selectedControl == "delete" else { return false }
    state.startNewLink()
    guard state.editingID == nil, state.focus == .editor, !state.controls.contains("delete") else { return false }
    state.selectedControl = "name"
    state.editingField = "name"
    state.appendText("My app")
    guard state.draftName == "My app", state.selectedLabel.contains("editing") else { return false }
    state.deleteLastCharacter()
    guard state.draftName == "My ap" else { return false }
    state.editingField = nil
    state.finishSave(ProjectLink(name: "Streamlit app", url: "http://localhost:8501"), wasEditing: false)
    guard state.focus == .list, state.statusMessage == "Link added" else { return false }
    state.finishDelete(next: nil)
    guard state.selectedLinkID == nil, state.editingID == nil, state.statusMessage == "Link removed" else { return false }
    return true
}
