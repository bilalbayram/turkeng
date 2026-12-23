import AppKit
import SwiftUI

extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

extension NSColor {
    static func srgbInk(_ white: CGFloat, alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: white, green: white, blue: white, alpha: alpha)
    }
}

/// Central design tokens modeled on a borderless translucent palette:
/// scrim over behind-window Liquid Glass, single inverted alpha ramp, floating glass controls.
enum Theme {
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 10
        static let xl: CGFloat = 12
        static let xxl: CGFloat = 20
        static let sectionHeaderBottom: CGFloat = 4
        static let sectionSpacing: CGFloat = 12
    }

    enum Radius {
        static let panel: CGFloat = 26
        static let row: CGFloat = 10
        static let barControl: CGFloat = 8
        static let keyCap: CGFloat = 6
    }

    enum Size {
        static let panelWidth: CGFloat = 720
        static let headerHeight: CGFloat = 36
        static let headerPadding: CGFloat = 10
        static let headerIconSlot: CGFloat = 22
        static let compactHeight: CGFloat = headerHeight + headerPadding * 2
        static let bottomBarHeight: CGFloat = 52
        static let barButtonHeight: CGFloat = 28
        static let menuButton: CGFloat = 36
        static let keyCap: CGFloat = 18
        static let paletteTopMarginFraction: CGFloat = 0.18
        static let shortResultsMaxHeight: CGFloat = 340
        static let expandedResultsMaxHeight: CGFloat = 440
        static let expandedEditorMinHeight: CGFloat = 64
        static let expandedEditorMaxHeight: CGFloat = 200
    }

    enum Duration {
        static let hover: TimeInterval = 0.12
        static let copyFeedback: TimeInterval = 0.9
    }

    enum Typography {
        static let searchFieldSize: CGFloat = 20
        static let expandedFieldSize: CGFloat = 17
        static let headerIconSize: CGFloat = 18
        static let headerIcon = Font.system(size: headerIconSize, weight: .medium)
        static let searchField = Font.system(size: searchFieldSize, weight: .regular)
        static let expandedField = Font.system(size: expandedFieldSize, weight: .regular)
        static let rowTitle = Font.system(size: 15, weight: .regular)
        static let sectionHeader = Font.subheadline.weight(.medium)
        static let bar = Font.callout.weight(.medium)
        static let badge = Font.caption.weight(.medium)
        static let score = Font.system(.caption, design: .monospaced)
        static let keyCap = Font.caption
    }

    enum Colors {
        static func adaptive(dark: NSColor, light: NSColor) -> Color {
            Color(nsColor: NSColor(name: nil) { $0.isDark ? dark : light })
        }

        /// Inverted alpha ramp: white ink over the dark surface, black ink over the light surface.
        static func ramp(dark: Double, light: Double) -> Color {
            adaptive(dark: .srgbInk(1, alpha: dark), light: .srgbInk(0, alpha: light))
        }

        static let panelScrim = adaptive(dark: .srgbInk(0, alpha: 0.40), light: .srgbInk(1, alpha: 0.55))
        static let selection = ramp(dark: 0.10, light: 0.09)
        static let rowHover = ramp(dark: 0.05, light: 0.045)
        static let controlSurface = ramp(dark: 0.10, light: 0.08)
        static let border = ramp(dark: 0.20, light: 0.18)
        static let textPrimary = ramp(dark: 1.00, light: 1.00)
        static let textSecondary = ramp(dark: 0.60, light: 0.60)
        static let textTertiary = ramp(dark: 0.40, light: 0.42)
        static let success = Color.green
        static let warning = Color.orange
    }
}

extension View {
    /// Floating control glass: interactive Liquid Glass on macOS 26+, frosted material fallback on macOS 15.
    @ViewBuilder
    func frosted<S: InsettableShape>(in shape: S) -> some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(Theme.Colors.border, lineWidth: 0.5)
                }
        }
#else
        self
            .background(.ultraThinMaterial, in: shape)
            .overlay {
                shape.strokeBorder(Theme.Colors.border, lineWidth: 0.5)
            }
#endif
    }

    /// Root palette surface: scrim over square behind-window Liquid Glass, clipped last so corners
    /// stay crisp (never double-feathered) and macOS traces the exact panel shape for its shadow.
    @ViewBuilder
    func paletteSurface(cornerRadius: CGFloat = Theme.Radius.panel) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .background(Theme.Colors.panelScrim)
                .background {
                    Color.clear.glassEffect(.regular, in: Rectangle())
                }
                .clipShape(shape)
        } else {
            self
                .background(Theme.Colors.panelScrim)
                .background(.ultraThinMaterial)
                .clipShape(shape)
        }
#else
        self
            .background(Theme.Colors.panelScrim)
            .background(.ultraThinMaterial)
            .clipShape(shape)
#endif
    }
}
