import SwiftUI
import AppKit
import Combine

enum CloudFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case gcp = "GCP"
    case aws = "AWS"

    var id: String { rawValue }
}

enum SheetKeyOutcome: Equatable {
    case handled
    case close
    case pass
}

final class ResourceSheetState: ObservableObject {
    @Published var draft: ResourcePlan = .defaults()
    @Published var query: String = ""
    @Published var filter: CloudFilter = .all
    @Published var warning: String?
    @Published var selectedID: String?
    @Published var searchActive = false
    var loaded = false
    private var lastGTime: Date?

    func prepareForOpen(search: Bool) {
        draft = ResourcePlan.load()
        query = ""
        filter = .all
        warning = nil
        selectedID = nil
        searchActive = search
        lastGTime = nil
        loaded = true
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        prepareForOpen(search: false)
    }

    func visibleSpecs() -> [ResourceSpec] {
        ResourceCatalog.specs.filter { spec in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .gcp: matchesFilter = spec.cloud == .gcp
            case .aws: matchesFilter = spec.cloud == .aws
            }
            return matchesFilter && draft.matchesSearch(spec, query: query)
        }
    }

    func updateQuery(_ value: String) {
        query = value
        selectedID = visibleSpecs().first?.id
    }

    func setFilter(_ value: CloudFilter) {
        filter = value
        selectedID = visibleSpecs().first?.id
    }

    func setSearchActive(_ active: Bool) {
        searchActive = active
        if active && selectedID == nil {
            selectedID = visibleSpecs().first?.id
        }
    }

    func setMib(_ mib: Int, for spec: ResourceSpec, budgetMiB: Int) {
        warning = nil
        draft.setMib(mib, for: spec, budgetMiB: budgetMiB)
    }

    func setEnabled(_ on: Bool, for spec: ResourceSpec, budgetMiB: Int) {
        warning = draft.setEnabled(on, for: spec, budgetMiB: budgetMiB)
    }

    func resetToDefault(_ spec: ResourceSpec, budgetMiB: Int) {
        warning = nil
        draft.resetToDefault(spec, budgetMiB: budgetMiB)
    }

    func resetAllToDefaults() {
        draft = ResourcePlan.defaults()
        warning = "Reset all services to recommended defaults (not applied yet)."
        let specs = visibleSpecs()
        if let sel = selectedID, !specs.contains(where: { $0.id == sel }) {
            selectedID = specs.first?.id
        }
    }

    func applyMode(_ mode: ResourceMode, budgetMiB: Int) {
        warning = nil
        draft.applyMode(mode, budgetMiB: budgetMiB)
        let specs = visibleSpecs()
        if let sel = selectedID, !specs.contains(where: { $0.id == sel }) {
            selectedID = specs.first?.id
        }
    }

    func cycleMode(budgetMiB: Int) {
        let current = draft.detectedMode(budgetMiB: budgetMiB) ?? .maximize
        applyMode(current.next, budgetMiB: budgetMiB)
    }

    private func move(_ delta: Int) {
        let specs = visibleSpecs()
        guard !specs.isEmpty else {
            selectedID = nil
            return
        }
        if let sel = selectedID, let index = specs.firstIndex(where: { $0.id == sel }) {
            selectedID = specs[min(max(0, index + delta), specs.count - 1)].id
        } else {
            selectedID = delta >= 0 ? specs.first?.id : specs.last?.id
        }
    }

    private func jump(first: Bool) {
        let specs = visibleSpecs()
        selectedID = first ? specs.first?.id : specs.last?.id
    }

    private func adjust(_ delta: Int, budgetMiB: Int) {
        guard let sel = selectedID, let spec = ResourceCatalog.spec(id: sel) else { return }
        let current = draft.allocation(spec)
        warning = nil
        draft.setMib(current.mib + delta, for: spec, budgetMiB: budgetMiB)
    }

    private func toggleSelected(budgetMiB: Int) {
        guard let sel = selectedID, let spec = ResourceCatalog.spec(id: sel) else { return }
        warning = draft.setEnabled(!draft.allocation(spec).enabled, for: spec, budgetMiB: budgetMiB)
    }

    private func resetSelected(budgetMiB: Int) {
        guard let sel = selectedID, let spec = ResourceCatalog.spec(id: sel) else { return }
        warning = nil
        draft.resetToDefault(spec, budgetMiB: budgetMiB)
    }

    func handleKey(_ event: NSEvent, budgetMiB: Int) -> SheetKeyOutcome {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        let chars = event.characters ?? ""
        let keyCode = event.keyCode
        let shift = event.modifierFlags.contains(.shift)

        if searchActive && mods == .command && (event.charactersIgnoringModifiers ?? "").lowercased() == "v" {
            if let pasted = NSPasteboard.general.string(forType: .string) {
                let cleaned = pasted.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty { updateQuery(query + cleaned) }
            }
            return .handled
        }
        if !mods.isEmpty { return .pass }

        if searchActive {
            if keyCode == 53 {
                if query.isEmpty { searchActive = false } else { updateQuery("") }
                return .handled
            }
            if keyCode == 51 || keyCode == 117 {
                if !query.isEmpty { updateQuery(String(query.dropLast())) }
                return .handled
            }
            if keyCode == 36 || keyCode == 76 {
                searchActive = false
                return .handled
            }
            if keyCode == 125 {
                searchActive = false
                move(1)
                return .handled
            }
            if keyCode == 126 {
                searchActive = false
                move(-1)
                return .handled
            }
            if keyCode == 48 {
                searchActive = false
                move(shift ? -1 : 1)
                return .handled
            }
            if !chars.isEmpty && chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                updateQuery(query + chars)
            }
            return .handled
        }

        if keyCode == 53 { return .close }
        if keyCode == 48 {
            lastGTime = nil
            move(shift ? -1 : 1)
            return .handled
        }
        if keyCode == 125 {
            lastGTime = nil
            move(1)
            return .handled
        }
        if keyCode == 126 {
            lastGTime = nil
            move(-1)
            return .handled
        }
        if keyCode == 123 {
            lastGTime = nil
            adjust(-(shift ? 64 : 8), budgetMiB: budgetMiB)
            return .handled
        }
        if keyCode == 124 {
            lastGTime = nil
            adjust(shift ? 64 : 8, budgetMiB: budgetMiB)
            return .handled
        }
        if keyCode == 36 || keyCode == 76 || keyCode == 49 || chars == " " || chars == "\r" {
            lastGTime = nil
            toggleSelected(budgetMiB: budgetMiB)
            return .handled
        }

        switch chars {
        case "/":
            lastGTime = nil
            setSearchActive(true)
        case "G":
            lastGTime = nil
            jump(first: false)
        case "g":
            let now = Date()
            if let t = lastGTime, now.timeIntervalSince(t) < 1.0 {
                lastGTime = nil
                jump(first: true)
            } else {
                lastGTime = now
            }
        case "j":
            lastGTime = nil
            move(1)
        case "k":
            lastGTime = nil
            move(-1)
        case "h":
            lastGTime = nil
            adjust(-8, budgetMiB: budgetMiB)
        case "H":
            lastGTime = nil
            adjust(-64, budgetMiB: budgetMiB)
        case "l":
            lastGTime = nil
            adjust(8, budgetMiB: budgetMiB)
        case "L":
            lastGTime = nil
            adjust(64, budgetMiB: budgetMiB)
        case "d":
            lastGTime = nil
            resetSelected(budgetMiB: budgetMiB)
        case "m":
            lastGTime = nil
            cycleMode(budgetMiB: budgetMiB)
        case "R":
            lastGTime = nil
            resetAllToDefaults()
        case "f":
            lastGTime = nil
            switch filter {
            case .all: setFilter(.gcp)
            case .gcp: setFilter(.aws)
            case .aws: setFilter(.all)
            }
        case "1":
            lastGTime = nil
            setFilter(.all)
        case "2":
            lastGTime = nil
            setFilter(.gcp)
        case "3":
            lastGTime = nil
            setFilter(.aws)
        default:
            if !chars.isEmpty { lastGTime = nil }
        }
        return .handled
    }
}

struct ResourceAllocationSheet: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var state: ResourceSheetState
    @Environment(\.dismiss) private var dismiss

    private var budget: ResourceBudget {
        ResourceBudget.current(colimaBytes: UInt64(max(0, model.colima.memory)))
    }

    private var total: Int { state.draft.totalMiB }
    private var gcpTotal: Int { state.draft.totalMiB(for: .gcp) }
    private var awsTotal: Int { state.draft.totalMiB(for: .aws) }
    private var overBudget: Bool { total > budget.capMiB }
    private var validationIssue: String? { state.draft.validationIssue(budgetMiB: budget.capMiB) }
    private var visibleSpecs: [ResourceSpec] { state.visibleSpecs() }
    private var activeMode: ResourceMode? { state.draft.detectedMode(budgetMiB: budget.capMiB) }
    private var modeHint: String {
        if let mode = activeMode { return mode.summary }
        return "Adjusted manually"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            budgetSection
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            Divider()
            filterBar
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            Divider()
            serviceList
            Divider()
            keyboardHints
            Divider()
            footer
        }
        .frame(minWidth: 860, idealWidth: 920, minHeight: 600, idealHeight: 660)
        .foregroundStyle(Palette.text)
        .tint(Palette.textSecondary)
        .background(Palette.windowBackground)
        .preferredColorScheme(.dark)
        .onAppear { state.loadIfNeeded() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            IconBadge(systemName: "slider.horizontal.3", color: Palette.textSecondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Resource allocation")
                    .font(.system(size: 16, weight: .semibold))
                Text("Per-service RAM budgets for the GCP and AWS runtimes. Floci uses the totals for its containers and disables matching services; LocalCloud/LocalStack also use per-service switches and native caps. Applied values restart running clouds; data is kept.")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button("Close") { dismiss() }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
        }
        .padding(16)
    }

    private var barColor: Color {
        if overBudget || total > budget.softCapMiB { return Palette.alert }
        return Palette.accent
    }

    private var budgetExplanation: String {
        let hostPart = "Hard limit: 60% of \(formatMiB(budget.hostMiB)) host RAM = \(formatMiB(budget.hardCapMiB)) (soft target 50% = \(formatMiB(budget.softCapMiB)))."
        if budget.colimaMiB > 0 {
            return "Budget \(formatMiB(budget.capMiB)). \(hostPart) Colima VM \(formatMiB(budget.colimaMiB)) minus \(budget.reserveMiB) MB reserve = \(formatMiB(max(0, budget.colimaMiB - budget.reserveMiB)))."
        }
        return "Budget \(formatMiB(budget.capMiB)). \(hostPart) Colima VM memory not detected."
    }

    private var budgetSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Allocated")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                Text("\(formatMiB(total)) of \(formatMiB(budget.capMiB))")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(overBudget ? Palette.alert : Palette.text)
                Spacer()
                Text("GCP \(formatMiB(gcpTotal))  ·  AWS \(formatMiB(awsTotal))")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
                Text(String(format: "%.1f%% of host RAM", budget.percentOfHost(total)))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(barColor)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Palette.text.opacity(0.08))
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(barColor)
                        .frame(width: max(0, min(1, Double(total) / Double(max(1, budget.capMiB)))) * geo.size.width)
                }
            }
            .frame(height: 8)
            Text(budgetExplanation)
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            presetRow
                .padding(.top, 2)
            if overBudget {
                Label("Over budget. Lower allocations or disable a service before applying.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.alert)
            } else if let issue = validationIssue {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.alert)
            } else if let warning = state.warning {
                Label(warning, systemImage: "info.circle.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.alert)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var presetRow: some View {
        HStack(spacing: 8) {
            Text("Preset")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.textSecondary)
            HStack(spacing: 4) {
                ForEach(ResourceMode.allCases) { mode in
                    Button {
                        state.applyMode(mode, budgetMiB: budget.capMiB)
                    } label: {
                        Text(mode.label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(activeMode == mode ? Palette.accent : Palette.text)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(activeMode == mode ? Palette.accent.opacity(0.16) : Palette.text.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(activeMode == mode ? Palette.accent.opacity(0.55) : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(mode.summary)
                    .accessibilityLabel("Apply \(mode.label) preset")
                }
            }
            if activeMode == nil {
                Text("Custom")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Palette.text.opacity(0.06)))
            }
            Spacer(minLength: 8)
            Text(modeHint)
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(state.searchActive ? Palette.accent : Palette.textSecondary)
                HStack(spacing: 1) {
                    if state.query.isEmpty && !state.searchActive {
                        Text("Search services (press / to type)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Palette.textSecondary)
                    } else {
                        Text(state.query)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Palette.text)
                        if state.searchActive {
                            Text("▏")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Palette.accent)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if !state.query.isEmpty {
                    Button {
                        state.updateQuery("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.text.opacity(0.06)))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(state.searchActive ? Palette.accent : Palette.text.opacity(0.08), lineWidth: state.searchActive ? 1.5 : 1)
            )
            .frame(maxWidth: 360)
            .contentShape(Rectangle())
            .onTapGesture { state.setSearchActive(true) }

            Picker("Cloud", selection: Binding(get: { state.filter }, set: { state.setFilter($0) })) {
                ForEach(CloudFilter.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)

            Spacer()

            Text("\(visibleSpecs.count) of \(ResourceCatalog.specs.count) services")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.textSecondary)
        }
    }

    private var serviceList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if visibleSpecs.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 22))
                                .foregroundStyle(Palette.textSecondary)
                            Text("No services match “\(state.query)”")
                                .font(.system(size: 13, weight: .semibold))
                            Text("Try a name like BigQuery, Lambda or S3, or clear the search.")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    } else {
                        ForEach(CloudKind.allCases) { cloud in
                            cloudSection(cloud, specs: visibleSpecs.filter { $0.cloud == cloud })
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .onChange(of: state.selectedID) { _, newID in
                guard let newID else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func cloudSection(_ cloud: CloudKind, specs: [ResourceSpec]) -> some View {
        if !specs.isEmpty {
            HStack(spacing: 8) {
                Circle().fill(tint(cloud)).frame(width: 7, height: 7)
                Text(cloud.sectionTitle)
                    .font(.system(size: 12, weight: .bold))
                Text("\(state.draft.enabledCount(for: cloud)) of \(ResourceCatalog.specs.filter { $0.cloud == cloud }.count) enabled · \(formatMiB(state.draft.totalMiB(for: cloud)))")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.textSecondary)
                Spacer()
                Text("\(cloud.runtimeName) container limit \(formatMiB(state.draft.totalMiB(for: cloud)))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.top, 4)
            ForEach(specs) { spec in
                row(for: spec)
                    .id(spec.id)
            }
        }
    }

    private func row(for spec: ResourceSpec) -> some View {
        let allocation = state.draft.allocation(spec)
        let upper = state.draft.maxAllowedMiB(for: spec, budgetMiB: budget.capMiB)
        return ResourceRowView(
            spec: spec,
            cloudTint: tint(spec.cloud),
            allocation: allocation,
            sliderUpper: max(spec.minMiB, upper),
            selected: state.selectedID == spec.id,
            onChange: { newValue in state.setMib(newValue, for: spec, budgetMiB: budget.capMiB) },
            onToggle: { on in state.setEnabled(on, for: spec, budgetMiB: budget.capMiB) },
            onReset: { state.resetToDefault(spec, budgetMiB: budget.capMiB) },
            onSelect: { state.selectedID = spec.id }
        )
    }

    private var keyboardHints: some View {
        HStack(spacing: 6) {
            Image(systemName: "keyboard")
            Text("j/k select · h/l ±8 MB · H/L ±64 MB · Space toggle · d default · m preset · R reset · 1/2/3 filter · / search · ⌘↩ apply · Esc close")
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Spacer(minLength: 8)
            if let sel = state.selectedID, let spec = ResourceCatalog.spec(id: sel) {
                let a = state.draft.allocation(spec)
                Text("Selected: \(spec.name) · \(a.mib) MB\(a.enabled ? "" : " · off")")
                    .foregroundStyle(Palette.accent)
                    .lineLimit(1)
            }
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(Palette.textSecondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background(Palette.text.opacity(0.03))
    }

    private var footer: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Per-service values set the native limits where marked and the cloud container cap. Disabling a service removes it from that cloud's enabled set.")
                .font(.system(size: 10.5))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 10)
            Button("Reset to defaults") {
                state.resetAllToDefaults()
            }
            .buttonStyle(.bordered)
            .tint(Palette.textSecondary)
            .help("Set every service back to its recommended default (not applied until you click Apply & Restart)")
            Button("Cancel") { dismiss() }
                .buttonStyle(.bordered)
                .tint(Palette.textSecondary)
            Button {
                applyPlan()
            } label: {
                Label("Apply & Restart", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Palette.onAccent)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.accentFill)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(validationIssue != nil || model.busy)
            .help("Saves the allocation and restarts the active GCP and AWS runtimes if they are running. Data is preserved. Shortcut: ⌘↩")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func applyPlan() {
        state.warning = nil
        if let issue = validationIssue {
            state.warning = issue
            return
        }
        let plan = state.draft
        if let error = model.applyResources(plan) {
            state.warning = error
            return
        }
        dismiss()
    }

    private func tint(_ cloud: CloudKind) -> Color {
        Palette.cloud(cloud)
    }
}

private struct ResourceRowView: View {
    let spec: ResourceSpec
    let cloudTint: Color
    let allocation: ServiceAllocation
    let sliderUpper: Int
    let selected: Bool
    let onChange: (Int) -> Void
    let onToggle: (Bool) -> Void
    let onReset: () -> Void
    let onSelect: () -> Void

    var body: some View {
        let enabled = allocation.enabled
        let value = allocation.mib
        let upper = max(spec.minMiB, sliderUpper)
        let displayed = min(max(value, spec.minMiB), upper)
        HStack(alignment: .center, spacing: 12) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(cloudTint.opacity(enabled ? 0.9 : 0.35))
                .frame(width: 3, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(spec.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(spec.serviceID)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Palette.textTertiary)
                    if spec.nativeNote != nil {
                        Text("native")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Palette.accent.opacity(0.14)))
                            .foregroundStyle(Palette.accent)
                            .help(spec.nativeNote ?? "")
                    }
                }
                if let note = spec.nativeNote {
                    Text(note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                } else {
                    Text(enabled ? "Shares the \(spec.cloud.runtimeName) container limit" : "Off · not counted toward the budget")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: 255, alignment: .leading)

            Toggle("", isOn: Binding(get: { enabled }, set: { onToggle($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(enabled ? "Disable \(spec.name)" : "Enable \(spec.name)")

            VStack(alignment: .leading, spacing: 3) {
                Slider(
                    value: Binding(
                        get: { Double(displayed) },
                        set: { onChange(Int($0.rounded())) }
                    ),
                    in: Double(spec.minMiB)...Double(upper)
                )
                .disabled(!enabled)
                HStack(spacing: 0) {
                    Text("Min \(spec.minMiB) MB")
                    Spacer(minLength: 6)
                    Text("Default \(spec.defaultMiB) MB")
                        .foregroundStyle(cloudTint)
                    Spacer(minLength: 6)
                    Text("Max \(spec.maxMiB) MB")
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Palette.textSecondary)
            }

            VStack(alignment: .trailing, spacing: 1) {
                Text("\(value) MB")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                Text(enabled ? "allocated" : "off")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.textSecondary)
            }
            .frame(width: 82, alignment: .trailing)

            Button(action: onReset) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .disabled(!enabled || value == spec.defaultMiB)
            .help("Reset \(spec.name) to the recommended \(spec.defaultMiB) MB")
            .accessibilityLabel("Reset \(spec.name) to default")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Palette.accent.opacity(0.11) : Palette.card.opacity(enabled ? 1 : 0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Palette.accent : Palette.text.opacity(enabled ? 0.08 : 0.04), lineWidth: selected ? 2.5 : 1)
        )
        .opacity(enabled || selected ? 1 : 0.68)
        .tint(cloudTint)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}

func syntheticKeyEvent(_ chars: String, code: UInt16, shift: Bool = false, command: Bool = false) -> NSEvent {
    var flags: NSEvent.ModifierFlags = []
    if shift { flags.insert(.shift) }
    if command { flags.insert(.command) }
    return NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0,
        context: nil,
        characters: chars,
        charactersIgnoringModifiers: chars,
        isARepeat: false,
        keyCode: code
    )!
}

func resourceSheetKeyboardSelfTest() -> Bool {
    let budget = 7680
    let state = ResourceSheetState()
    state.prepareForOpen(search: false)
    guard state.selectedID == nil,
          let gcs = ResourceCatalog.spec(id: "gcp:gcs") else { return false }

    guard state.handleKey(syntheticKeyEvent("j", code: 38), budgetMiB: budget) == .handled,
          state.selectedID == "gcp:gcs" else { return false }
    guard state.handleKey(syntheticKeyEvent("j", code: 38), budgetMiB: budget) == .handled,
          state.selectedID == "gcp:pubsub" else { return false }
    guard state.handleKey(syntheticKeyEvent("k", code: 40), budgetMiB: budget) == .handled,
          state.selectedID == "gcp:gcs" else { return false }

    _ = state.handleKey(syntheticKeyEvent("l", code: 37), budgetMiB: budget)
    guard state.draft.allocation(gcs).mib == 264 else { return false }
    _ = state.handleKey(syntheticKeyEvent("h", code: 4), budgetMiB: budget)
    guard state.draft.allocation(gcs).mib == 256 else { return false }
    _ = state.handleKey(syntheticKeyEvent("L", code: 37, shift: true), budgetMiB: budget)
    guard state.draft.allocation(gcs).mib == 320 else { return false }
    _ = state.handleKey(syntheticKeyEvent("H", code: 4, shift: true), budgetMiB: budget)
    guard state.draft.allocation(gcs).mib == 256 else { return false }

    _ = state.handleKey(syntheticKeyEvent("G", code: 5, shift: true), budgetMiB: budget)
    guard state.selectedID == "aws:transcribe" else { return false }
    _ = state.handleKey(syntheticKeyEvent("g", code: 5), budgetMiB: budget)
    _ = state.handleKey(syntheticKeyEvent("g", code: 5), budgetMiB: budget)
    guard state.selectedID == "gcp:gcs" else { return false }

    _ = state.handleKey(syntheticKeyEvent(" ", code: 49), budgetMiB: budget)
    guard !state.draft.allocation(gcs).enabled else { return false }
    _ = state.handleKey(syntheticKeyEvent(" ", code: 49), budgetMiB: budget)
    guard state.draft.allocation(gcs).enabled else { return false }

    _ = state.handleKey(syntheticKeyEvent("/", code: 44, shift: true), budgetMiB: budget)
    guard state.searchActive else { return false }
    for ch in "bigquery" {
        _ = state.handleKey(syntheticKeyEvent(String(ch), code: 0), budgetMiB: budget)
    }
    guard state.query == "bigquery", state.visibleSpecs().count == 1, state.selectedID == "gcp:bigquery" else { return false }
    _ = state.handleKey(syntheticKeyEvent("", code: 51), budgetMiB: budget)
    guard state.query == "bigquer" else { return false }
    _ = state.handleKey(syntheticKeyEvent("\r", code: 36), budgetMiB: budget)
    guard !state.searchActive, state.query == "bigquer" else { return false }

    _ = state.handleKey(syntheticKeyEvent("/", code: 44, shift: true), budgetMiB: budget)
    guard state.searchActive else { return false }
    _ = state.handleKey(syntheticKeyEvent("", code: 53), budgetMiB: budget)
    guard state.searchActive, state.query.isEmpty else { return false }
    _ = state.handleKey(syntheticKeyEvent("", code: 53), budgetMiB: budget)
    guard !state.searchActive else { return false }
    guard state.handleKey(syntheticKeyEvent("", code: 53), budgetMiB: budget) == .close else { return false }

    state.prepareForOpen(search: false)
    _ = state.handleKey(syntheticKeyEvent("2", code: 19), budgetMiB: budget)
    guard state.filter == .gcp, state.selectedID == "gcp:gcs" else { return false }
    _ = state.handleKey(syntheticKeyEvent("3", code: 20), budgetMiB: budget)
    guard state.filter == .aws, state.selectedID == "aws:s3" else { return false }
    _ = state.handleKey(syntheticKeyEvent("f", code: 3), budgetMiB: budget)
    guard state.filter == .all else { return false }

    state.prepareForOpen(search: false)
    _ = state.handleKey(syntheticKeyEvent("j", code: 38), budgetMiB: budget)
    _ = state.handleKey(syntheticKeyEvent("l", code: 37), budgetMiB: budget)
    _ = state.handleKey(syntheticKeyEvent("d", code: 2), budgetMiB: budget)
    guard state.draft.allocation(gcs).mib == 256 else { return false }
    _ = state.handleKey(syntheticKeyEvent("l", code: 37), budgetMiB: budget)
    _ = state.handleKey(syntheticKeyEvent("R", code: 15, shift: true), budgetMiB: budget)
    guard state.draft == ResourcePlan.defaults() else { return false }

    // Preset cycling from Standard: Maximize -> Minimal -> Standard -> Maximize, never over budget.
    state.draft = .defaults()
    guard state.draft.detectedMode(budgetMiB: budget) == .standard else { return false }
    _ = state.handleKey(syntheticKeyEvent("m", code: 46), budgetMiB: budget)
    guard state.draft.detectedMode(budgetMiB: budget) == .maximize,
          state.draft.totalMiB == budget else { return false }
    _ = state.handleKey(syntheticKeyEvent("m", code: 46), budgetMiB: budget)
    guard state.draft.detectedMode(budgetMiB: budget) == .minimal,
          state.draft.totalMiB < 6144,
          state.draft.totalMiB <= budget else { return false }
    _ = state.handleKey(syntheticKeyEvent("m", code: 46), budgetMiB: budget)
    guard state.draft.detectedMode(budgetMiB: budget) == .standard,
          state.draft.totalMiB == 6144 else { return false }
    _ = state.handleKey(syntheticKeyEvent("m", code: 46), budgetMiB: budget)
    guard state.draft.detectedMode(budgetMiB: budget) == .maximize else { return false }

    guard state.handleKey(syntheticKeyEvent("\r", code: 36, command: true), budgetMiB: budget) == .pass else { return false }
    return true
}
