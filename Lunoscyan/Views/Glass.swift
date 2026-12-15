// SPDX-License-Identifier: Apache-2.0
import SwiftUI

// Liquid Glass helpers. Built with the iOS 26 SDK, system bars, tab bar, sheets, lists and toolbars
// become Liquid Glass on their own; these add it to the app's own controls, with the system's
// morphing / interactive animations. On older iOS (or with glass off) they fall back to tinted tiles.

extension View {
    /// A rounded glass panel (tiles, input fields, banners).
    func glassCard(radius: CGFloat = 16, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(GlassCard(radius: radius, interactive: interactive, tint: tint))
    }

    /// A round glass button background.
    func glassCircle(prominent: Bool = false) -> some View {
        modifier(GlassCircle(prominent: prominent))
    }

    /// Groups nearby glass shapes so they blend and morph into each other.
    func glassContainer(spacing: CGFloat = 12, barFallback: Bool = false) -> some View {
        modifier(GlassContainerModifier(spacing: spacing, barFallback: barFallback))
    }

    /// Glass button style for ordinary text buttons.
    func glassButton(prominent: Bool = false) -> some View {
        modifier(GlassButtonModifier(prominent: prominent))
    }
}

struct GlassCard: ViewModifier {
    @ObservedObject private var remote = RemoteConfig.shared
    let radius: CGFloat
    let interactive: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), remote.effectiveGlass {
            let base = Glass.regular.tint((tint ?? Color.accentColor).opacity(0.14))
            content.glassEffect(interactive ? base.interactive() : base, in: shape)
        } else {
            content.background((tint ?? Color.accentColor).opacity(0.12), in: shape)
        }
        #else
        content.background((tint ?? Color.accentColor).opacity(0.12), in: shape)
        #endif
    }
}

struct GlassCircle: ViewModifier {
    @ObservedObject private var remote = RemoteConfig.shared
    let prominent: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), remote.effectiveGlass {
            content
                .foregroundStyle(prominent ? Color.white : Color.accentColor)
                .glassEffect(prominent ? Glass.regular.tint(Color.accentColor).interactive() : Glass.regular.interactive(), in: Circle())
                .buttonStyle(PressSpring())
        } else { fallback(content) }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .foregroundStyle(prominent ? Color.white : Color.accentColor)
            .background(prominent ? Color.accentColor : Color.accentColor.opacity(0.12), in: Circle())
            .buttonStyle(PressSpring())
    }
}

struct GlassContainerModifier: ViewModifier {
    @ObservedObject private var remote = RemoteConfig.shared
    let spacing: CGFloat
    let barFallback: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), remote.effectiveGlass {
            GlassEffectContainer(spacing: spacing) { content }
        } else { fallback(content) }
        #else
        fallback(content)
        #endif
    }

    @ViewBuilder private func fallback(_ content: Content) -> some View {
        if barFallback { content.background(.bar) } else { content }
    }
}

struct GlassButtonModifier: ViewModifier {
    @ObservedObject private var remote = RemoteConfig.shared
    let prominent: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), remote.effectiveGlass {
            if prominent { content.buttonStyle(.glassProminent) } else { content.buttonStyle(.glass) }
        } else if prominent { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
        #else
        if prominent { content.buttonStyle(.borderedProminent) } else { content.buttonStyle(.bordered) }
        #endif
    }
}

/// A row of glass tiles that merge and split with the system morph animation.
struct GlassRow<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: spacing) { content }
            .glassContainer(spacing: spacing)
            .buttonStyle(.plain)
    }
}

/// Springy press feedback (scale + brightness) used by every custom button.
struct PressSpring: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(.spring(response: 0.28, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

extension View {
    /// Tab bar shrinks while scrolling down (iOS 26).
    @ViewBuilder func glassTabBehavior() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { self.tabBarMinimizeBehavior(.onScrollDown) } else { self }
        #else
        self
        #endif
    }
}
