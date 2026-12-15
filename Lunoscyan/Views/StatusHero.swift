// SPDX-License-Identifier: Apache-2.0
import SwiftUI

/// Big status card at the top of the glasses tab: link illustration, state, protocol, battery and media counts.
struct StatusHero: View {
    @EnvironmentObject var glasses: GlassesManager
    let linkText: String

    private var busy: Bool {
        switch glasses.link { case .scanning, .connecting, .discovering: return true; default: return false }
    }
    private var failed: Bool { if case .failed = glasses.link { return true }; return glasses.status.lastError != nil && !glasses.isReady }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LinkIllustration(connected: glasses.isReady, busy: busy)
                .frame(height: 110)
                .frame(maxWidth: .infinity)

            Text("眼镜状态").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(glasses.isReady ? (glasses.connectedName ?? "已连接") : linkText)
                        .font(.system(size: 30, weight: .bold))
                        .lineLimit(2).minimumScaleFactor(0.6)
                        .contentTransition(.opacity)
                    if glasses.isReady, glasses.connectedName != nil {
                        Text("已连接").font(.subheadline).foregroundStyle(Color.accentColor)
                    }
                    Text("类别：TuneBuds / AB Mate")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .glassCard(radius: 12)
                }
                Spacer(minLength: 0)
                statsBox
            }

            if let e = glasses.status.lastError, !glasses.isReady || failed {
                Label(e, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(20)
        .glassCard(radius: 28, tint: glasses.isReady ? Color.accentColor : .gray)
        .animation(.smooth(duration: 0.4), value: glasses.isReady)
        .animation(.smooth(duration: 0.4), value: linkText)
    }

    private var statsBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: batteryIcon).foregroundStyle(batteryColor)
                Text(glasses.status.battery.map { "电量：\($0)%" } ?? "电量：-")
                    .font(.headline.monospacedDigit())
                    .contentTransition(.numericText())
            }
            let c = glasses.status.counts
            stat("photo", c.map { "\($0.images) 张照片" } ?? "- 张照片")
            stat("play.rectangle", c.map { "\($0.videos) 个视频" } ?? "- 个视频")
            stat("music.note", c.map { "\($0.audio) 段音频" } ?? "- 段音频")
        }
        .padding(14)
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .foregroundStyle(.white)
    }

    private func stat(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 18).opacity(0.85)
            Text(text).font(.subheadline.monospacedDigit()).contentTransition(.numericText())
        }
    }

    private var batteryIcon: String {
        if glasses.status.charging { return "battery.100.bolt" }
        guard let b = glasses.status.battery else { return "battery.0" }
        return b > 75 ? "battery.100" : b > 50 ? "battery.75" : b > 25 ? "battery.50" : "battery.25"
    }
    private var batteryColor: Color {
        guard let b = glasses.status.battery else { return .gray }
        return glasses.status.charging ? .green : b <= 20 ? .red : Color.accentColor
    }
}

/// Glasses ⋯ phone, drawn as a dot matrix; dots flow while connected, pulse while connecting.
struct LinkIllustration: View {
    let connected: Bool
    let busy: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !(connected || busy))) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { g, size in
                let dot: CGFloat = 3.2
                let unit = min(size.width / 64, size.height / 26)
                let ox = (size.width - 64 * unit) / 2, oy = (size.height - 26 * unit) / 2
                func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * unit, y: oy + y * unit) }
                func plot(_ pt: CGPoint, _ alpha: Double) {
                    g.fill(Path(ellipseIn: CGRect(x: pt.x - dot / 2, y: pt.y - dot / 2, width: dot, height: dot)),
                           with: .color(.white.opacity(alpha)))
                }
                func rect(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, step: CGFloat = 1, alpha: Double = 0.95) {
                    var x = x0
                    while x <= x1 { plot(p(x, y0), alpha); plot(p(x, y1), alpha); x += step }
                    var y = y0
                    while y <= y1 { plot(p(x0, y), alpha); plot(p(x1, y), alpha); y += step }
                }
                // Glasses: two lenses + bridge + temple.
                rect(2, 9, 13, 16)
                rect(16, 9, 27, 16)
                for x in stride(from: CGFloat(13.0), through: CGFloat(16.0), by: CGFloat(1)) { plot(p(x, 10), 0.95) }
                for x in stride(from: CGFloat(0.0), through: CGFloat(2.0), by: CGFloat(1)) { plot(p(x, 9), 0.95) }
                // Lens fill (faint).
                for x in stride(from: CGFloat(4.0), through: CGFloat(25.0), by: CGFloat(2)) where x < 12 || x > 17 {
                    for y in stride(from: CGFloat(11.0), through: CGFloat(14.0), by: CGFloat(2)) { plot(p(x, y), 0.18) }
                }
                // Phone.
                rect(52, 1, 60, 25, step: 1)
                if connected {
                    for y in stride(from: CGFloat(15.0), through: CGFloat(22.0), by: CGFloat(1.5)) {
                        for x in stride(from: CGFloat(54.0), through: CGFloat(58.0), by: CGFloat(1.5)) where y > 22 - (x - 54) * 2 {
                            plot(p(x, y), 0.5)
                        }
                    }
                }
                // Link: flowing dots (connected), pulsing (busy), faint (off).
                let n = 14
                for i in 0..<n {
                    let x = 30 + CGFloat(i) * (20.0 / CGFloat(n))
                    var a = 0.15
                    if connected {
                        let phase = (t * 1.6 - Double(i) / Double(n)).truncatingRemainder(dividingBy: 1)
                        a = 0.25 + 0.75 * max(0, 1 - abs(phase - 0.5) * 3)
                    } else if busy {
                        a = 0.2 + 0.6 * (0.5 + 0.5 * sin(t * 5 + Double(i) * 0.5))
                    }
                    plot(p(x, 13), a)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
