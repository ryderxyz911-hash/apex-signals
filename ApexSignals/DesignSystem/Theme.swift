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

    static let background = Color.dynamic(light: Color(hex: 0xF2F3F7), dark: .black)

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

/// True-black OLED base with soft neon glows so Liquid Glass has something to refract.
struct AppBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Theme.background
            if scheme == .dark {
                RadialGradient(colors: [Theme.violet.opacity(0.28), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 460)
                RadialGradient(colors: [Theme.up.opacity(0.14), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: 520)
                RadialGradient(colors: [Theme.cyan.opacity(0.08), .clear],
                               center: .center, startRadius: 0, endRadius: 380)
            } else {
                RadialGradient(colors: [Theme.violet.opacity(0.12), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 460)
                RadialGradient(colors: [Theme.up.opacity(0.10), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: 520)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Glass building blocks

struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 24
    var tint: Color? = nil
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
    }

    private var glass: Glass {
        if let tint { return Glass.regular.tint(tint.opacity(0.18)) }
        return Glass.regular
    }
}

struct ChangePill: View {
    let percent: Double
    var compact = false

    var body: some View {
        Text(Format.percent(percent))
            .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 4 : 6)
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
    }
}

/// Separate view so the pulse restarts whenever the dot turns live.
private struct PulseRing: View {
    @State private var pulse = false

    var body: some View {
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
    }
}

struct SectionHeader: View {
    let title: String
    var icon: String? = nil
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 8) {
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
            .tracking(1)
            .foregroundStyle(Theme.violet)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .glassEffect(.regular.tint(Theme.violet.opacity(0.25)), in: .capsule)
    }
}

/// Shows a soft error banner with a retry action.
struct ErrorBanner: View {
    let message: String
    var retry: (() -> Void)? = nil

    var body: some View {
        GlassCard(cornerRadius: 18, tint: Theme.down, padding: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.down)
                Text(message).font(.footnote).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let retry {
                    Button("Retry", action: retry).buttonStyle(.glass).controlSize(.small)
                }
            }
        }
    }
}
