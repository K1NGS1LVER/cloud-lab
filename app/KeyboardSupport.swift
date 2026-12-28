import SwiftUI
import AppKit

struct KeyboardTarget: Identifiable {
    let id: String
    let label: String
    let action: () -> Void
}

struct KeyboardFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

enum KeyboardNav {
    static func movedLinear(current: String?, delta: Int, ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        if let current, ids.contains(current) {
            return nil
        }
        return delta >= 0 ? ids.first : ids.last
    }

    static func movedSpatial(current: String, right: Bool, ids: [String], frames: [String: CGRect]) -> String? {
        guard let from = frames[current] else { return nil }
        let origin = CGPoint(x: from.midX, y: from.midY)
        var best: (id: String, score: CGFloat)?
        for id in ids where id != current {
            guard let rect = frames[id] else { continue }
            let point = CGPoint(x: rect.midX, y: rect.midY)
            let dx = point.x - origin.x
            let dy = point.y - origin.y
            if right {
                guard dx > 8 else { continue }
            } else {
                guard dx < -8 else { continue }
            }
            let rowTolerance = max(20, min(from.height, rect.height) * 0.6)
            guard abs(dy) <= rowTolerance else { continue }
            let score = abs(dx) + abs(dy) * 2.5
            if best == nil || score < best!.score {
                best = (id, score)
            }
        }
        return best?.id
    }
}

private struct KeyboardTargetModifier: ViewModifier {
    let id: String
    @EnvironmentObject var model: AppModel

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled()
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Palette.accent, lineWidth: 2.5)
                    .padding(-3)
                    .opacity(model.keyboardSelected == id ? 1 : 0)
                    .allowsHitTesting(false)
            )
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: KeyboardFrameKey.self, value: [id: geo.frame(in: .named("cloudlab-main"))])
                }
            )
            .id(id)
    }
}

extension View {
    func keyboardTarget(_ id: String) -> some View {
        modifier(KeyboardTargetModifier(id: id))
    }

    func vimFocusRing(_ selected: Bool, radius: CGFloat = 9) -> some View {
        focusEffectDisabled()
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Palette.accent, lineWidth: 2.5)
                    .padding(-3)
                    .opacity(selected ? 1 : 0)
                    .allowsHitTesting(false)
            )
    }
}

struct KeyboardHelpCard: View {
    let onClose: () -> Void

    private let sections: [(title: String, items: [(keys: String, label: String)])] = [
        ("Main window", [
            ("j / k", "Next / previous control"),
            ("h / l", "Move left / right"),
            ("←↑↓→", "Same as h j k l"),
            ("gg / G", "First / last control"),
            ("Tab / ⇧Tab", "Cycle controls"),
            ("Enter / Space", "Activate selected control"),
            ("Esc", "Clear selection"),
            ("/", "Search & configure services"),
            ("⌘F", "Find a service"),
            ("⌘,", "Resource allocation"),
            ("p", "Project links"),
            ("?", "Toggle this help")
        ]),
        ("Resource allocation", [
            ("j / k", "Select next / previous service"),
            ("h / l", "Decrease / increase by 8 MB"),
            ("H / L", "Decrease / increase by 64 MB"),
            ("← / →", "Decrease / increase by 8 MB"),
            ("Space / Enter", "Enable / disable service"),
            ("d", "Reset service to recommended default"),
            ("m", "Cycle Minimal / Standard / Maximize preset"),
            ("R", "Reset all services to defaults"),
            ("/", "Search services"),
            ("f or 1 / 2 / 3", "Cycle or pick All / GCP / AWS filter"),
            ("⌘↩", "Apply & Restart"),
            ("Esc", "Close search, then close sheet")
        ]),
        ("Other shortcuts", [
            ("⌘⇧H", "Run health check"),
            ("⌘,", "Open Resource allocation"),
            ("⌘⇧/", "Toggle keyboard shortcuts help"),
            ("⇧⌘C", "Copy logs in the logs sheet"),
            ("⌘⇧U", "Check runtime updates"),
            ("⌘U / ⇧⌘R", "Upgrade / reinstall runtime (manage sheet)"),
            ("j/k · h/l", "Navigate runtime / logs / project popups"),
            ("Enter / Space", "Activate selected popup control"),
            ("/", "Edit version / project field (popup)"),
            ("n / e / o", "New / edit / open project link (sheet)"),
            ("Esc", "Back, close logs, or cancel confirmation"),
            ("Tab", "Cycle controls in popups"),
            ("⌘Q", "Quit Cloud Lab")
        ])
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                IconBadge(systemName: "keyboard.fill", color: Palette.textSecondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Keyboard shortcuts")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.text)
                    Text("Navigate and operate Cloud Lab without a mouse. Press ? or Esc to close.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Button {
                    onClose()
                } label: {
                    Text("Close")
                        .foregroundStyle(Palette.onAccent)
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.accentFill)
                .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            HStack(alignment: .top, spacing: 16) {
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(section.title)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Palette.textSecondary)
                        VStack(spacing: 5) {
                            ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(item.keys)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .frame(minWidth: 92, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Palette.text.opacity(0.07)))
                                    Text(item.label)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Palette.text)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                    .frame(width: 268, alignment: .leading)
                }
            }
            .padding(16)
            Spacer(minLength: 0)
        }
        .frame(width: 880, height: 480)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Palette.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Palette.text.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.28), radius: 24, x: 0, y: 10)
    }
}

func keyboardNavigationSelfTest() -> Bool {
    let ids = ["a", "b", "c"]
    guard KeyboardNav.movedLinear(current: nil, delta: 1, ids: ids) == "a",
          KeyboardNav.movedLinear(current: nil, delta: -1, ids: ids) == "c",
          KeyboardNav.movedLinear(current: "missing", delta: 1, ids: ids) == "a" else { return false }

    let frames: [String: CGRect] = [
        "a": CGRect(x: 0, y: 0, width: 40, height: 20),
        "b": CGRect(x: 60, y: 0, width: 40, height: 20),
        "c": CGRect(x: 120, y: 0, width: 40, height: 20),
        "d": CGRect(x: 60, y: 70, width: 40, height: 20)
    ]
    let ids4 = ["a", "b", "c", "d"]
    guard KeyboardNav.movedSpatial(current: "a", right: true, ids: ids4, frames: frames) == "b",
          KeyboardNav.movedSpatial(current: "c", right: false, ids: ids4, frames: frames) == "b",
          KeyboardNav.movedSpatial(current: "a", right: false, ids: ids4, frames: frames) == nil,
          KeyboardNav.movedSpatial(current: "c", right: true, ids: ids4, frames: frames) == nil,
          KeyboardNav.movedSpatial(current: "d", right: true, ids: ids4, frames: frames) == nil else { return false }
    return true
}
