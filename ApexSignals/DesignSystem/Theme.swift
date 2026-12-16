import SwiftUI
import UIKit

// MARK: - Colors

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    static func dynamic(light: Color, dark: Color) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }
}

enum Theme {
    // Brand & semantic signal accents
    static let up = Color(hex: 0x00E59B)
    static let down = Color(hex: 0xFF3B5C)
    static let accent = Color(hex: 0x00E59B)
    static let violet = Color(hex: 0x7C5CFF)
    static let cyan = Color(hex: 0x22D3EE)
    static let amber = Color(hex: 0xFFB020)

    static let upHex = "#00E59B"
    static let downHex = "#FF3B5C"
    static let upVolumeHex = "rgba(0,229,155,0.35)"
    static let downVolumeHex = "rgba(255,59,92,0.35)"

    // Content-layer semantic surfaces (solid/OLED-safe; Liquid Glass stays on the Control Layer)
    static let background = Color.dynamic(light: Color(.systemGroupedBackground), dark: .black)
    static let surface = Color.dynamic(light: Color(.secondarySystemGroupedBackground), dark: Color(hex: 0x121218))
    static let surfaceElevated = Color.dynamic(light: Color(.tertiarySystemGroupedBackground), dark: Color(hex: 0x1B1B24))
    static let hairline = Color.dynamic(light: Color.black.opacity(0.06), dark: Color.white.opacity(0.07))

    // Strict 4/8pt spacing grid
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
    }

    // Concentric corner radii (outer = inner + padding)
    enum Radius {
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let card: CGFloat = 24
    }

    static func change(_ value: Double) -> Color { value >= 0 ? up : down }

    /// Deterministic hue per coin for monogram avatars.
    static func coinColor(_ base: String) -> Color {
        let hash = base.unicodeScalars.reduce(5381) { ($0 << 5) &+ $0 &+ Int($1.value) }
        let hue = Double(abs(hash) % 360) / 360
        return Color(hue: hue, saturation: 0.65, brightness: 0.95)
    }
}

extension AppTheme {
    var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

// MARK: - Background

/// True-black OLED base with subtle ambient glows so Control-Layer Liquid Glass has depth to refract.
struct AppBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Theme.background
            if scheme == .dark {
                RadialGradient(colors: [Theme.violet.opacity(0.22), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 460)
                RadialGradient(colors: [Theme.up.opacity(0.11), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: 520)
            } else {
                RadialGradient(colors: [Theme.violet.opacity(0.08), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 460)
                RadialGradient(colors: [Theme.up.opacity(0.07), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: 520)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

// MARK: - Content-Layer Surface Card (iOS 27 Strict Layer Separation)

/// Solid, high-contrast Content-Layer card. Keeps Liquid Glass strictly for navigation, toolbars,
/// sheets, and floating controls — zero glass-on-glass and guaranteed readability on all iOS 27 glass settings.
struct SurfaceCard<Content: View>: View {
    var cornerRadius: CGFloat = Theme.Radius.card
    var tint: Color? = nil
    var padding: CGFloat = Theme.Spacing.lg
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Theme.surface)
                    .overlay {
                        if let tint {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .fill(tint.opacity(0.08))
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(tint?.opacity(0.22) ?? Theme.hairline, lineWidth: 1)
                    }
            }
    }
}

/// Control-Layer floating glass container for HUD/overlay controls (never used for scrolling data rows).
struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = Theme.Radius.card
    var tint: Color? = nil
    var padding: CGFloat = Theme.Spacing.lg
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
    }

    private var glass: Glass {
        if let tint { return Glass.regular.tint(tint.opacity(0.16)) }
        return Glass.regular
    }
}

struct ChangePill: View {
    let percent: Double
    var compact = false

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: percent >= 0 ? "arrow.up.right" : "arrow.down.right")
                .font(.system(size: compact ? 8 : 10, weight: .bold))
            Text(Format.percent(percent))
                .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                .monospacedDigit()
        }
        .foregroundStyle(percent >= 0 ? Color.black : Color.white)
        .padding(.horizontal, compact ? Theme.Spacing.sm : Theme.Spacing.md)
        .padding(.vertical, compact ? Theme.Spacing.xs : 6)
        .background(Theme.change(percent).gradient, in: .capsule)
        .contentTransition(.numericText(value: percent))
    }
}

struct LiveDot: View {
    let isLive: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(isLive ? Theme.up : Theme.amber)
                .frame(width: 8, height: 8)
            if isLive { PulseRing() }
        }
        .accessibilityHidden(true)
    }
}

/// Separate view so the pulse restarts whenever the dot turns live. Respects Reduce Motion.
private struct PulseRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        if !reduceMotion {
            Circle()
                .stroke(Theme.up.opacity(0.6), lineWidth: 2)
                .frame(width: 8, height: 8)
                .scaleEffect(pulse ? 2.4 : 1)
                .opacity(pulse ? 0 : 1)
                .onAppear {
                    withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
                }
        }
    }
}

struct CoinAvatar: View {
    let base: String
    var size: CGFloat = 40

    var body: some View {
        let color = Theme.coinColor(base)
        Text(String(base.prefix(base.count > 4 ? 3 : min(base.count, 4))))
            .font(.system(size: size * (base.count > 3 ? 0.26 : 0.32), weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .minimumScaleFactor(0.5)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: [color, color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: .circle
            )
            .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

struct SectionHeader: View {
    let title: String
    var icon: String? = nil
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            if let icon { Image(systemName: icon).foregroundStyle(Theme.accent) }
            Text(title).font(.headline)
            Spacer()
            if let trailing { Text(trailing).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct PhaseBadge: View {
    let phase: Int

    var body: some View {
        Text("PHASE \(phase)")
            .font(.caption2.weight(.heavy))
            .tracking(0.8)
            .foregroundStyle(Theme.violet)
            .padding(.horizontal, Theme.Spacing.sm)
            .padding(.vertical, Theme.Spacing.xs)
            .background(Theme.violet.opacity(0.16), in: .capsule)
    }
}

/// Shows an accessible error card with a retry button (solid surface, Control-Layer glass button).
struct ErrorBanner: View {
    let message: String
    var retry: (() -> Void)? = nil

    var body: some View {
        SurfaceCard(cornerRadius: Theme.Radius.lg, tint: Theme.down, padding: Theme.Spacing.md) {
            HStack(alignment: .center, spacing: Theme.Spacing.md) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.down)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let retry {
                    Button(action: retry) {
                        Text("Retry")
                            .font(.footnote.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }
}

// MARK: - Control-Layer Glass Chip Style (Shared)

/// Native iOS 27 Liquid Glass pill chip style. Always use inside `GlassEffectContainer`
/// (outside scrolling data rows/cells) for coherent blending and >= 44x44pt hit targets.
struct GlassChipStyle: ButtonStyle {
    let selected: Bool
    var tint: Color = Theme.accent
    var selectedForeground: Color = .black

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, Theme.Spacing.md)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(selected ? selectedForeground : Color.primary)
            .contentShape(.capsule)
            .glassEffect(
                selected ? .regular.tint(tint).interactive() : .regular.interactive(),
                in: .capsule
            )
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
    }
}
