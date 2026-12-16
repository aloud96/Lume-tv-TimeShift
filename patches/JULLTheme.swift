//
//  JULLTheme.swift
//  JULL
//
//  Native theme settings inspired by AIOStreams' web-app CSS themes, but as
//  curated, safe choices instead of raw CSS that could break the Apple-style
//  interface: a small set of accent colors (neutral Apple by default) and
//  dimming for watched artwork. Hiding/reordering Home rows and the watched
//  checkmark already exist in the app; this adds the missing pieces.
//

import SwiftUI

enum JULLAccentTheme: String, CaseIterable, Identifiable {
    case neutral
    case blue
    case teal
    case purple
    case orange
    case pink

    static let storageKey = "jull.accentTheme"
    static let dimWatchedKey = "jull.dimWatched"

    var id: String { rawValue }

    static func resolve(_ raw: String) -> JULLAccentTheme {
        JULLAccentTheme(rawValue: raw) ?? .neutral
    }

    var title: String {
        switch self {
        case .neutral: "محايد Apple"
        case .blue: "أزرق"
        case .teal: "فيروزي"
        case .purple: "بنفسجي"
        case .orange: "برتقالي"
        case .pink: "وردي"
        }
    }

    /// nil keeps the system/neutral accent exactly as before.
    var color: Color? {
        switch self {
        case .neutral: nil
        case .blue: .blue
        case .teal: .teal
        case .purple: .purple
        case .orange: .orange
        case .pink: .pink
        }
    }

    var swatch: Color {
        color ?? .primary
    }
}

/// Accent picker + watched-dimming toggle, shared by iOS Appearance and the
/// tvOS Home settings pane.
struct JULLThemeSettingsSection: View {
    @AppStorage(JULLAccentTheme.storageKey) private var accentRaw = JULLAccentTheme.neutral.rawValue
    @AppStorage(JULLAccentTheme.dimWatchedKey) private var dimWatched = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "لون التمييز")
                .font(.headline)
            HStack(spacing: 14) {
                ForEach(JULLAccentTheme.allCases) { theme in
                    Button {
                        accentRaw = theme.rawValue
                    } label: {
                        VStack(spacing: 6) {
                            Circle()
                                .fill(theme.swatch)
                                .frame(width: 34, height: 34)
                                .overlay {
                                    if accentRaw == theme.rawValue {
                                        Image(systemName: "checkmark")
                                            .font(.caption.bold())
                                            .foregroundStyle(theme == .neutral ? Color.primary : .white)
                                    }
                                }
                                .overlay {
                                    Circle().strokeBorder(.secondary.opacity(0.4), lineWidth: 1)
                                }
                            Text(verbatim: theme.title)
                                .font(.caption2)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: theme.title))
                }
            }
            Toggle(isOn: $dimWatched) {
                Text(verbatim: "تعتيم الأفلام والمسلسلات المشاهَدة")
            }
            Text(verbatim: "الثيم المحايد هو تصميم Apple الأصلي. تغيير اللون يمسّ عناصر التمييز فقط ولا يكسر الواجهة.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
