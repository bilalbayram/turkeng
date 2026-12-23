import SwiftUI

/// A single keycap chip: `.outline` for footer/row shortcut hints, `.filled` for solid badges.
struct KeyCapChip: View {
    enum Style {
        case outline
        case filled
    }

    let text: String
    var style: Style = .outline

    /// "↵" seats slightly high in the fallback glyph face; nudge render-only.
    private static let returnGlyphDrop: CGFloat = 1.1

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.keyCap, style: .continuous)
        Text(text)
            .font(Theme.Typography.keyCap)
            .foregroundStyle(Theme.Colors.textSecondary)
            .offset(y: text == "↵" ? Self.returnGlyphDrop : 0)
            .padding(.horizontal, Theme.Spacing.xs)
            .frame(minWidth: Theme.Size.keyCap, minHeight: Theme.Size.keyCap)
            .background {
                switch style {
                case .filled:
                    shape.fill(Theme.Colors.controlSurface)
                case .outline:
                    shape.strokeBorder(Theme.Colors.border, lineWidth: 1)
                }
            }
    }
}

/// Shared bar control: bare until hovered; hover state stays local so its owner never re-renders.
enum BarButtonChrome {
    case capsule
    case rounded

    var shape: AnyShape {
        switch self {
        case .capsule:
            AnyShape(Capsule())
        case .rounded:
            AnyShape(RoundedRectangle(cornerRadius: Theme.Radius.barControl, style: .continuous))
        }
    }
}

struct BarButton<Label: View>: View {
    var chrome: BarButtonChrome = .capsule
    var isSelected = false
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var hovered = false

    var body: some View {
        let shape = chrome.shape
        Button(action: action) {
            label
                .padding(.horizontal, Theme.Spacing.md)
                .frame(height: Theme.Size.barButtonHeight)
                .contentShape(shape)
                .background(shape.fill(fill))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: Theme.Duration.hover), value: hovered)
    }

    private var fill: Color {
        if isSelected { return Theme.Colors.selection }
        return hovered ? Theme.Colors.rowHover : Color.clear
    }
}

/// Floating circular Liquid Glass settings button. Hover state lives inside it.
struct SettingsCircleButton: View {
    @State private var hovered = false

    var body: some View {
        SettingsLink {
            Image(systemName: "gearshape")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(hovered ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .frame(width: Theme.Size.menuButton, height: Theme.Size.menuButton)
                .background(Circle().fill(hovered ? Theme.Colors.rowHover : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: Theme.Duration.hover), value: hovered)
        .frosted(in: Circle())
        .help("Settings  ⌘,")
    }
}

/// Non-selectable section header matching the palette's row alignment.
struct SectionHeader: View {
    let title: String
    var isFirst = false

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(Theme.Typography.sectionHeader)
        .foregroundStyle(Theme.Colors.textSecondary)
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.top, isFirst ? Theme.Spacing.xs : Theme.Spacing.sectionSpacing)
        .padding(.bottom, Theme.Spacing.sectionHeaderBottom)
    }
}
