import SwiftUI
import AppKit
import Darwin

// MARK: - Floating Smoked-Glass Panel Controller (Zero Idle RAM)

@MainActor
final class ClipboardGuardPanelController {
    private static let panelSize = NSSize(width: 360, height: 410)

    private var panel: FloatingGuardPanel?
    private var resignObserver: NSObjectProtocol?
    private var globalMouseMonitor: Any?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    func toggle(guardModel: ClipboardPrivacyGuard, appearance: AppAppearanceMode) {
        if isVisible {
            close()
        } else {
            show(guardModel: guardModel, appearance: appearance)
        }
    }

    func show(guardModel: ClipboardPrivacyGuard, appearance: AppAppearanceMode) {
        // Ensure latest clipboard snapshot & expiration before presenting
        guardModel.pollIfNeeded()

        if panel != nil {
            close()
        }

        let targetFrame = computeInitialFrame()
        let created = FloatingGuardPanel(
            contentRect: targetFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.isMovableByWindowBackground = true
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.appearance = appearance.nsAppearance
        created.onEscape = { [weak self] in
            self?.close()
        }

        let rootView = ClipboardGuardPanelView(
            guardModel: guardModel,
            appearance: appearance,
            onDismiss: { [weak self] in
                self?.close()
            }
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: Self.panelSize)
        hostingView.autoresizingMask = [.width, .height]
        created.contentView = hostingView

        self.panel = created

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: created,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.close()
            }
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.close()
            }
        }

        created.makeKeyAndOrderFront(nil)
    }

    func close() {
        if let obs = resignObserver {
            NotificationCenter.default.removeObserver(obs)
            resignObserver = nil
        }
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }

        if let existing = panel {
            existing.onEscape = nil
            existing.orderOut(nil)
            // Release NSHostingView & SwiftUI tree immediately -> 0 idle RAM
            existing.contentView = nil
            existing.close()
            self.panel = nil
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            CATransaction.flush()
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func computeInitialFrame() -> NSRect {
        let mouseLocation = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        guard let visible = activeScreen?.visibleFrame else {
            return NSRect(origin: CGPoint(x: 400, y: 300), size: Self.panelSize)
        }

        let x = visible.midX - Self.panelSize.width * 0.5
        let preferredY = visible.minY + visible.height * 0.60 - Self.panelSize.height * 0.5
        let clampedX = max(visible.minX + 16, min(x, visible.maxX - Self.panelSize.width - 16))
        let clampedY = max(visible.minY + 16, min(preferredY, visible.maxY - Self.panelSize.height - 16))

        return NSRect(origin: CGPoint(x: clampedX, y: clampedY), size: Self.panelSize)
    }
}

// MARK: - Key-Capable Borderless Floating Panel

private final class FloatingGuardPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Immersive Restrained SwiftUI Panel View

struct ClipboardGuardPanelView: View {
    @Bindable var guardModel: ClipboardPrivacyGuard
    var appearance: AppAppearanceMode = .system
    var useScrollView: Bool = true
    var onDismiss: () -> Void = {}

    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedItemID: UUID? = nil

    var body: some View {
        let isDark = (appearance == .dark) || (appearance == .system && colorScheme == .dark)
        let topBackdrop: Color = isDark
            ? Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.96)
            : Color(red: 0.96, green: 0.97, blue: 0.98).opacity(0.96)
        let bottomBackdrop: Color = isDark
            ? Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.97)
            : Color(red: 0.92, green: 0.93, blue: 0.96).opacity(0.96)
        let topBorder: Color = isDark
            ? Color.white.opacity(0.20)
            : Color.white.opacity(0.95)
        let bottomBorder: Color = isDark
            ? Color.white.opacity(0.06)
            : Color.black.opacity(0.12)

        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 14)
                .padding(.top, 13)
                .padding(.bottom, 10)

            Divider()
                .opacity(0.45)

            bodyContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
                .opacity(0.45)

            footerBar
                .padding(.horizontal, 14)
                .padding(.vertical, 8.5)
        }
        .frame(width: 360, height: 410)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [topBackdrop, bottomBackdrop],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [topBorder, bottomBorder],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
        )
        .preferredColorScheme(appearance.swiftUIColorScheme)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.20, green: 0.58, blue: 0.96), Color(red: 0.36, green: 0.42, blue: 0.96)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 24, height: 24)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }

            Text("剪贴板隐私保护")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .lineLimit(1)

            StatusPill(
                text: guardModel.isEnabled ? guardModel.retention.badgeLabel : "未开启",
                color: guardModel.isEnabled ? Color(red: 0.19, green: 0.82, blue: 0.35) : .secondary,
                icon: guardModel.isEnabled ? "flame.fill" : nil
            )

            Spacer(minLength: 4)

            if guardModel.isEnabled {
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        guardModel.clearAll()
                    }
                } label: {
                    Text("清空")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("立即清空系统剪贴板与内存临时记录")
            }
        }
    }

    // MARK: - Body

    @ViewBuilder
    private var bodyContent: some View {
        if !guardModel.isEnabled {
            disabledStateView
        } else if guardModel.items.isEmpty {
            emptyStateView
        } else {
            itemsListView
        }
    }

    private var disabledStateView: some View {
        VStack {
            Spacer(minLength: 0)

            GlassCard(padding: 18) {
                VStack(spacing: 11) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 44, height: 44)
                        Image(systemName: "lock.shield")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(spacing: 4) {
                        Text("开启剪贴板隐私保护")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("自动清理复制留痕，息屏或超时自动销毁")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    Button {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                            guardModel.isEnabled = true
                        }
                    } label: {
                        Text("开启保护")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7.5)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.accentColor)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 18)

            Spacer(minLength: 0)
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 9) {
            Spacer(minLength: 0)

            Image(systemName: "checkmark.shield")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Color(red: 0.19, green: 0.82, blue: 0.35).opacity(0.85))

            Text("剪贴板很干净")
                .font(.system(size: 13.5, weight: .semibold))

            if let scrubbed = guardModel.lastScrubbedAt {
                Text("上次清理：\(Self.relativeAgeText(from: scrubbed))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text("复制文本后会临时暂存于内存，超时自动销毁")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var itemsListView: some View {
        if useScrollView {
            ScrollView(.vertical, showsIndicators: false) {
                itemsStack
            }
        } else {
            itemsStack
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        }
    }

    private var itemsStack: some View {
        VStack(spacing: 7) {
            ForEach(guardModel.items) { item in
                ClipboardTempItemRow(
                    item: item,
                    isRecentlyCopied: copiedItemID == item.id,
                    ageText: Self.relativeAgeText(from: item.copiedAt),
                    onCopy: {
                        handleCopy(item)
                    },
                    onDelete: {
                        withAnimation(.easeOut(duration: 0.16)) {
                            guardModel.removeItem(item)
                        }
                    }
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 5) {
            Image(systemName: "memorychip")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text("仅存内存不落盘 · 自动跳过密码管理器 · ESC 关闭")
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.88)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Helpers

    private func handleCopy(_ item: ClipboardTempItem) {
        guardModel.copyItem(item)
        copiedItemID = item.id
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            onDismiss()
        }
    }

    private static func relativeAgeText(from date: Date) -> String {
        let elapsed = max(0, Int(Date().timeIntervalSince(date)))
        if elapsed < 60 {
            return "刚刚"
        } else if elapsed < 3600 {
            return "\(elapsed / 60) 分钟前"
        } else {
            return "\(elapsed / 3600) 小时前"
        }
    }
}

// MARK: - Single Ephemeral Clipboard Row

private struct ClipboardTempItemRow: View {
    let item: ClipboardTempItem
    let isRecentlyCopied: Bool
    let ageText: String
    let onCopy: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        GlassCard(padding: 9.5, interactive: true) {
            HStack(alignment: .top, spacing: 8) {
                Button(action: onCopy) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.preview)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        HStack(spacing: 5) {
                            if let source = item.sourceAppName {
                                Text(source)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text("·")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(ageText)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 4) {
                    Button(action: onCopy) {
                        Image(systemName: isRecentlyCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isRecentlyCopied ? Color(red: 0.19, green: 0.82, blue: 0.35) : .secondary)
                            .frame(width: 24, height: 24)
                            .background(
                                Circle()
                                    .fill(isRecentlyCopied ? Color(red: 0.19, green: 0.82, blue: 0.35).opacity(0.16) : Color.primary.opacity(0.06))
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("重新复制")

                    Button(action: onDelete) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                Circle()
                                    .fill(Color.primary.opacity(isHovering ? 0.08 : 0.04))
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("删除此条临时记录")
                }
                .padding(.top, 1)
            }
        }
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
