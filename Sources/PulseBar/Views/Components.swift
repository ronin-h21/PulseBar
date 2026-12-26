import SwiftUI
import AppKit

// MARK: - Tactile Card Press Button Style (Restrained Physical Feedback)

struct TactileCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

// MARK: - Apple Glass Bento Card (High-Contrast Smoked Dark + Luminous Light)

struct GlassCard<Content: View>: View {
    var padding: CGFloat = 12
    var interactive: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @ViewBuilder let content: Content

    var body: some View {
        let isDark = (colorScheme == .dark)
        let activeHover = interactive && isHovered

        // Smoked obsidian glass in Dark Mode prevents light wallpapers/windows bleeding through and washing out text
        let topFill: Color = isDark
            ? Color(red: 0.19, green: 0.20, blue: 0.24).opacity(activeHover ? 0.96 : 0.90)
            : Color.white.opacity(activeHover ? 0.96 : 0.86)
        let bottomFill: Color = isDark
            ? Color(red: 0.14, green: 0.15, blue: 0.18).opacity(activeHover ? 0.94 : 0.86)
            : Color.white.opacity(activeHover ? 0.86 : 0.72)

        let topRim: Color = isDark
            ? Color.white.opacity(activeHover ? 0.34 : 0.22)
            : Color.white.opacity(activeHover ? 0.98 : 0.92)
        let bottomRim: Color = isDark
            ? Color.white.opacity(activeHover ? 0.12 : 0.07)
            : Color.black.opacity(activeHover ? 0.14 : 0.08)

        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [topFill, bottomFill],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [topRim, bottomRim],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.85
                    )
            )
            .animation(.easeOut(duration: 0.15), value: isHovered)
            .onHover { hovering in
                if interactive { isHovered = hovering }
            }
    }
}

// MARK: - Pure SwiftUI Apple-Grade Switch (1-click reliable inside MenuBarExtra)

struct PulseSwitch: View {
    @Binding var isOn: Bool
    var tint: Color = .accentColor

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? tint : Color.primary.opacity(0.18))
                    .frame(width: 30, height: 17)

                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.22), radius: 1.5, y: 0.8)
                    .frame(width: 13, height: 13)
                    .padding(2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Ultra-Light Pure Canvas Sparkline (Zero Charts.framework / Zero Per-Tick Animation Churn)

struct SparklineChart: View {
    let points: RingBuffer<Double>
    let tint: Color
    var maxValue: Double = 100
    var maxPoints: Int = 36
    var height: CGFloat = 34

    var body: some View {
        var observedMax: Double = 1.0
        for value in points where value > observedMax {
            observedMax = value
        }
        let ceiling = max(maxValue, observedMax * 1.15, 1.0)

        return Canvas { context, size in
            let w = size.width
            let h = size.height
            let count = points.count
            guard count > 0, w > 0, h > 0 else { return }

            if count >= 2 {
                let fillPath = smoothPath(width: w, height: h, ceiling: ceiling, closedAtBottom: h)
                context.fill(
                    fillPath,
                    with: .linearGradient(
                        Gradient(colors: [tint.opacity(0.32), tint.opacity(0.02)]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: h)
                    )
                )

                let strokePath = smoothPath(width: w, height: h, ceiling: ceiling, closedAtBottom: nil)
                context.stroke(
                    strokePath,
                    with: .color(tint),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
                )
            } else {
                let only = pointAt(0, width: w, height: h, ceiling: ceiling)
                var line = Path()
                line.move(to: CGPoint(x: 0, y: only.y))
                line.addLine(to: CGPoint(x: w, y: only.y))
                context.stroke(line, with: .color(tint.opacity(0.6)), lineWidth: 1.5)
            }
        }
        .frame(height: height)
    }

    private func pointAt(_ idx: Int, width: CGFloat, height: CGFloat, ceiling: Double) -> CGPoint {
        let count = points.count
        let denom = CGFloat(max(1, maxPoints - 1))
        let startIdx = max(0, maxPoints - count)
        let topPad: CGFloat = 2.0
        let usableH = max(1, height - topPad * 2)
        let x = (CGFloat(startIdx + idx) / denom) * width
        let norm = CGFloat(min(1.0, max(0.0, points[idx] / ceiling)))
        let y = topPad + (1.0 - norm) * usableH
        return CGPoint(x: x, y: y)
    }

    private func smoothPath(width: CGFloat, height: CGFloat, ceiling: Double, closedAtBottom bottomY: CGFloat?) -> Path {
        Path { path in
            let count = points.count
            guard count > 0 else { return }
            let first = pointAt(0, width: width, height: height, ceiling: ceiling)
            if let bottomY {
                path.move(to: CGPoint(x: first.x, y: bottomY))
                path.addLine(to: first)
            } else {
                path.move(to: first)
            }

            var prev = first
            for i in 1..<count {
                let curr = pointAt(i, width: width, height: height, ceiling: ceiling)
                let midX = (prev.x + curr.x) * 0.5
                path.addCurve(
                    to: curr,
                    control1: CGPoint(x: midX, y: prev.y),
                    control2: CGPoint(x: midX, y: curr.y)
                )
                prev = curr
            }

            if let bottomY {
                path.addLine(to: CGPoint(x: prev.x, y: bottomY))
                path.closeSubpath()
            }
        }
    }
}

// MARK: - Per-Core Live Equalizer (Single Zero-Allocation Canvas)

struct PerCoreBars: View {
    let coreUsages: [Double]
    let fallbackCount: Int
    let tint: Color
    var height: CGFloat = 13

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let values = coreUsages.isEmpty
            ? Array(repeating: 4.0, count: max(4, min(16, fallbackCount)))
            : coreUsages
        let trackColor: Color = colorScheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.065)

        Canvas { context, size in
            let count = values.count
            guard count > 0, size.width > 0, size.height > 0 else { return }

            let spacing: CGFloat = 2.5
            let totalSpacing = spacing * CGFloat(max(0, count - 1))
            let barWidth = max(1.5, (size.width - totalSpacing) / CGFloat(count))
            let radius: CGFloat = 1.5

            for (idx, usage) in values.enumerated() {
                let x = CGFloat(idx) * (barWidth + spacing)

                let trackRect = CGRect(x: x, y: 0, width: barWidth, height: size.height)
                context.fill(
                    Path(roundedRect: trackRect, cornerRadius: radius, style: .continuous),
                    with: .color(trackColor)
                )

                let clamped = min(100.0, max(4.0, usage))
                let barHeight = max(2.5, size.height * CGFloat(clamped / 100.0))
                let barRect = CGRect(x: x, y: size.height - barHeight, width: barWidth, height: barHeight)
                context.fill(
                    Path(roundedRect: barRect, cornerRadius: radius, style: .continuous),
                    with: .color(barColor(for: usage))
                )
            }
        }
        .frame(height: height)
    }

    private func barColor(for usage: Double) -> Color {
        if usage >= 80 { return Color(red: 1.0, green: 0.27, blue: 0.23) }
        if usage >= 50 { return Color(red: 1.0, green: 0.62, blue: 0.04) }
        return tint
    }
}

// MARK: - Segmented Progress Bar (Stable Segment IDs, Zero Per-Tick View Teardown)

struct SegmentedBar: View {
    struct Segment: Identifiable {
        let id: String
        let fraction: Double
        let color: Color
    }

    let segments: [Segment]
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                HStack(spacing: 1) {
                    ForEach(segments) { seg in
                        if seg.fraction > 0.002 {
                            Rectangle()
                                .fill(seg.color)
                                .frame(width: max(2, geo.size.width * min(1, seg.fraction)))
                        }
                    }
                    Spacer(minLength: 0)
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: height)
    }
}

// MARK: - Status Pill Badge

struct StatusPill: View {
    let text: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 3.5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 8.5, weight: .semibold))
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 5.5, height: 5.5)
            }
            Text(text)
                .font(.system(size: 9.5, weight: .semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(
            Capsule()
                .fill(color.opacity(0.14))
        )
    }
}

// MARK: - Toast Banner

struct ToastBanner: View {
    let notice: ToastNotice

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: notice.icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(notice.isError ? Color.orange : Color.green)
            Text(notice.message)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            Capsule()
                .fill(.ultraThickMaterial)
                .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
        )
    }
}

// MARK: - MenuBarExtra Window Lifecycle & First-Click Activation Helper

struct WindowLifecycleObserver: NSViewRepresentable {
    let onOpen: () -> Void
    let onClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpen: onOpen, onClose: onClose)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let win = view.window {
                context.coordinator.attach(to: win)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let win = nsView.window {
                context.coordinator.attach(to: win)
            }
        }
    }

    final class Coordinator {
        private let onOpen: () -> Void
        private let onClose: () -> Void
        private weak var attachedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(onOpen: @escaping () -> Void, onClose: @escaping () -> Void) {
            self.onOpen = onOpen
            self.onClose = onClose
        }

        deinit {
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func attach(to window: NSWindow) {
            guard attachedWindow !== window else { return }
            attachedWindow = window
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
            observers.removeAll()

            // Immediately activate so first click & hover work reliably inside MenuBarExtra
            NSApp.activate(ignoringOtherApps: true)
            window.makeKey()
            onOpen()

            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.onOpen()
            })
            observers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.onClose()
            })
            observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                self?.onClose()
            })
        }
    }
}
