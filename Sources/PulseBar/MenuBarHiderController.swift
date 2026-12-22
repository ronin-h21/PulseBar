import AppKit
import CoreGraphics
import Foundation
import os.log

/// Ultra-lightweight native menu bar icon hider (Hidden Bar / Ice mechanism).
/// Zero polling, zero Screen Recording / Accessibility permissions, < 50 KB RAM, 0.0% idle CPU.
@MainActor
final class MenuBarHiderController: NSObject {
    private var toggleItem: NSStatusItem?
    private var spacerItem: NSStatusItem?
    private weak var mainStatusItem: NSStatusItem?
    private var autoCollapseWorkItem: DispatchWorkItem?
    private var collapseFitTask: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.pulsebar.app", category: "MenuBarHider")
    private static let toggleAutosave = "PulseBar.hider.toggle"

    /// Detects macOS 27+ built-in system menu bar overflow agent (`com.apple.MenuBarAgent` / `<< >>`).
    static func hasNativeSystemMenuBarAgent() -> Bool {
        if FileManager.default.fileExists(atPath: "/System/Library/CoreServices/MenuBarAgent.app") {
            return true
        }
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == "com.apple.MenuBarAgent"
        }
    }
    private static let spacerAutosave = "PulseBar.hider.spacer"
    private static let collapseLength: CGFloat = 10_000
    private static let expandedSpacerLength: CGFloat = 12
    private static let toggleLength: CGFloat = 16

    // Cached @2x Retina template icons (< 4 KB total)
    private lazy var collapsedChevronImage: NSImage = Self.makeChevronImage(pointingLeft: true)
    private lazy var expandedChevronImage: NSImage = Self.makeChevronImage(pointingLeft: false)
    private lazy var dividerImage: NSImage = Self.makeDividerImage()
    private lazy var emptySpacerImage: NSImage = Self.makeEmptySpacerImage()

    var isEnabled: Bool = false
    private(set) var isCollapsed: Bool = false
    var autoCollapseSeconds: Int = 10 {
        didSet {
            if isEnabled && !isCollapsed {
                scheduleAutoCollapseIfNeeded()
            }
        }
    }

    var onStateChanged: ((_ collapsed: Bool) -> Void)?
    var onAutoCollapseChanged: ((_ seconds: Int) -> Void)?
    var onDisableRequested: (() -> Void)?
    var onOpenSettingsRequested: (() -> Void)?
    var onNotice: ((_ message: String, _ icon: String, _ isError: Bool) -> Void)?

    // MARK: - Enable / Disable

    func configure(enabled: Bool, startCollapsed: Bool, autoCollapseSeconds: Int, mainStatusItem: NSStatusItem? = nil) {
        self.mainStatusItem = mainStatusItem
        self.autoCollapseSeconds = autoCollapseSeconds
        if enabled {
            enable(startCollapsed: startCollapsed)
        } else {
            disable()
        }
    }

    func enable(startCollapsed: Bool) {
        guard !isEnabled else { return }
        isEnabled = true
        createStatusItems()
        // Always start expanded on the creation tick so macOS WindowServer assigns real frames
        // to PulseBar.main, toggle, and spacer before any 10,000pt spacer is applied.
        setCollapsed(false, notify: true, userInitiated: false)
        if startCollapsed {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
                guard let self, self.isEnabled, !self.isCollapsed else { return }
                self.setCollapsed(true, notify: true, userInitiated: false)
            }
        }
    }

    /// Safely yields spacer width while PulseBar's main status item changes width (e.g. style switch),
    /// preventing macOS WindowServer from evicting the main status item behind the notch.
    func performWhileYieldingSpacer(_ work: () -> Void) {
        guard isEnabled, isCollapsed, let spacerItem else {
            work()
            return
        }
        let osMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let savedLength = spacerItem.length
        spacerItem.length = Self.expandedSpacerLength
        work()
        DispatchQueue.main.asyncAfter(deadline: .now() + (osMajor >= 27 ? 0.14 : 0.02)) { [weak self] in
            guard let self, self.isEnabled, self.isCollapsed,
                  let toggleItem = self.toggleItem, let spacerItem = self.spacerItem else { return }
            if osMajor >= 27 {
                // Re-fit spacer to the new toggle.minX so macOS 27 MenuBarAgent never evicts it
                self.applyCollapsedVisuals(toggleItem: toggleItem, spacerItem: spacerItem)
            } else {
                spacerItem.length = savedLength
            }
        }
    }

    /// Compact geometry telemetry for copyDiagnosticsReport().
    var diagnosticSummary: String {
        func fmt(_ item: NSStatusItem?) -> String {
            guard let f = item?.button?.window?.frame else { return "nil" }
            return String(format: "(%.0f,%.0f %.0fx%.0f)", f.origin.x, f.origin.y, f.width, f.height)
        }
        let lenStr = spacerItem.map { String(format: "%.0f", $0.length) } ?? "nil"
        return "spacerLen=\(lenStr) spacer=\(fmt(spacerItem)) toggle=\(fmt(toggleItem)) main=\(fmt(mainStatusItem))"
    }

    func disable() {
        cancelAutoCollapse()
        collapseFitTask?.cancel()
        collapseFitTask = nil
        if let spacer = spacerItem {
            NSStatusBar.system.removeStatusItem(spacer)
            spacerItem = nil
        }
        if let toggle = toggleItem {
            NSStatusBar.system.removeStatusItem(toggle)
            toggleItem = nil
        }
        isEnabled = false
        isCollapsed = false
        onStateChanged?(false)
    }

    // MARK: - Toggle & Collapse Logic

    func toggle() {
        guard isEnabled else { return }
        setCollapsed(!isCollapsed, notify: true, userInitiated: true)
    }

    func setCollapsed(_ collapsed: Bool, notify: Bool = true, userInitiated: Bool = true) {
        guard isEnabled, let toggleItem, let spacerItem else { return }
        cancelAutoCollapse()

        if collapsed {
            // Safety guard 1 (same-screen only, prevents dual-monitor false positives!)
            if let spacerWin = spacerItem.button?.window,
               let toggleWin = toggleItem.button?.window,
               spacerWin.screen != nil,
               spacerWin.screen == toggleWin.screen,
               spacerWin.frame.origin.y >= 0,
               toggleWin.frame.origin.y >= 0,
               spacerWin.frame.origin.x > toggleWin.frame.origin.x + 1 {
                Self.logger.warning("Blocked collapse: spacer(\(spacerWin.frame.origin.x)) > toggle(\(toggleWin.frame.origin.x)) on same screen")
                if userInitiated {
                    onNotice?("检测到分隔线「│」位于展开按钮右侧，请先重置分隔线位置", "exclamationmark.triangle.fill", true)
                }
                applyExpandedVisuals(toggleItem: toggleItem, spacerItem: spacerItem)
                isCollapsed = false
                if notify { onStateChanged?(false) }
                return
            }

            // Safety guard 2 (same-screen only, prevents dual-monitor false positives!)
            if let spacerWin = spacerItem.button?.window,
               let mainWin = mainStatusItem?.button?.window,
               spacerWin.screen != nil,
               spacerWin.screen == mainWin.screen,
               spacerWin.frame.origin.y >= 0,
               mainWin.frame.origin.y >= 0,
               mainWin.frame.origin.x < spacerWin.frame.origin.x - 1 {
                Self.logger.warning("Blocked collapse: main(\(mainWin.frame.origin.x)) < spacer(\(spacerWin.frame.origin.x)) on same screen")
                if userInitiated {
                    onNotice?("PulseBar 主图标位于分隔线左侧，已自动阻止隐藏（请按住 ⌘ 拖回右侧）", "exclamationmark.triangle.fill", true)
                }
                applyExpandedVisuals(toggleItem: toggleItem, spacerItem: spacerItem)
                isCollapsed = false
                if notify { onStateChanged?(false) }
                return
            }

            Self.logger.info("Collapsing menu bar icons (spacer length = \(Self.collapseLength))")
            applyCollapsedVisuals(toggleItem: toggleItem, spacerItem: spacerItem)
            isCollapsed = true
        } else {
            Self.logger.info("Expanding menu bar icons")
            applyExpandedVisuals(toggleItem: toggleItem, spacerItem: spacerItem)
            isCollapsed = false
            scheduleAutoCollapseIfNeeded()
        }

        if notify {
            onStateChanged?(isCollapsed)
        }
    }

    /// Resets saved macOS menu bar positions so toggle (`‹`) and divider (`│`) snap cleanly back in order.
    func resetPositions() {
        let wasEnabled = isEnabled
        cancelAutoCollapse()

        if let spacer = spacerItem {
            NSStatusBar.system.removeStatusItem(spacer)
            spacerItem = nil
        }
        if let toggle = toggleItem {
            NSStatusBar.system.removeStatusItem(toggle)
            toggleItem = nil
        }

        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.toggleAutosave)")
        defaults.removeObject(forKey: "NSStatusItem Preferred Position \(Self.spacerAutosave)")
        defaults.removeObject(forKey: "NSStatusItem Visible \(Self.toggleAutosave)")
        defaults.removeObject(forKey: "NSStatusItem Visible \(Self.spacerAutosave)")

        if wasEnabled {
            createStatusItems()
            // Start expanded after reset so the user can immediately see both │ and ›
            setCollapsed(false, notify: true, userInitiated: false)
            onNotice?("已重置分隔线位置：按住 ⌘ 将图标拖到「│」左侧即可收纳", "arrow.counterclockwise", false)
        }
    }

    // MARK: - Private Setup & Visuals

    private func createStatusItems() {
        // Order matters in NSStatusBar: items created earlier appear further RIGHT.
        // 1) Toggle chevron (right side of hidden boundary)
        let toggle = NSStatusBar.system.statusItem(withLength: Self.toggleLength)
        toggle.autosaveName = Self.toggleAutosave
        if let btn = toggle.button {
            btn.target = self
            btn.action = #selector(handleToggleClick(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
            btn.imagePosition = .imageOnly
            btn.toolTip = "PulseBar 状态栏收纳：左键展开/收起，右键选项"
        }
        self.toggleItem = toggle

        // 2) Spacer / divider (immediately to the LEFT of toggle chevron)
        let spacer = NSStatusBar.system.statusItem(withLength: Self.expandedSpacerLength)
        spacer.autosaveName = Self.spacerAutosave
        if let btn = spacer.button {
            btn.target = self
            btn.action = #selector(handleSpacerClick(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
            btn.imagePosition = .imageOnly
            btn.toolTip = "PulseBar 收纳分隔线：按住 ⌘ 将要隐藏的图标拖到此线左侧"
        }
        self.spacerItem = spacer
    }

    private func applyCollapsedVisuals(toggleItem: NSStatusItem, spacerItem: NSStatusItem) {
        collapseFitTask?.cancel()
        collapseFitTask = nil

        toggleItem.button?.image = collapsedChevronImage
        toggleItem.button?.toolTip = "点击展开已隐藏的状态栏图标（右键更多选项）"

        // Keep button enabled with a 1x22 transparent template image so macOS 27+ never drops it as empty
        spacerItem.button?.image = emptySpacerImage
        spacerItem.button?.toolTip = nil
        spacerItem.button?.isEnabled = true

        let osMajor = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        if osMajor < 27 {
            spacerItem.length = Self.collapseLength
            return
        }

        // macOS 27+ MenuBarAgent-aware adaptive fit:
        // Never overshoot past the notch (auxRight.minX), because MenuBarAgent evicts oversized spacers
        // into `<<` and lets hidden icons pop back out. Instead, anchor safely inside right-of-notch
        // space, back off if a system pill (e.g. screen capture badge) steals width, then grow upward
        // in fine steps until flush against `<<`.
        let toggleWin = toggleItem.button?.window
        let screen = toggleWin?.screen ?? NSScreen.main
        let anchorX = toggleWin?.frame.minX ?? (screen?.frame.maxX ?? 1512) - 400
        let auxRight = screen?.auxiliaryTopRightArea
        let rightZoneLeft: CGFloat = auxRight?.minX ?? ((screen?.frame.minX ?? 0) + 260)
        let availableGap = max(0, anchorX - rightZoneLeft)

        if availableGap < 44 {
            // Toggle is already right next to the notch / `<<`; keep a minimal spacer so it isn't evicted.
            spacerItem.length = 8
            Self.logger.info("macOS 27+ gap too narrow (\(availableGap)pt); keeping minimal spacer=8pt")
            return
        }

        // Account for macOS 27 `<<` button (~32pt) + NSStatusItem horizontal padding (~16pt) + safety margin
        let safeStart = max(16, min(1400, floor(availableGap - 56)))
        spacerItem.length = safeStart
        Self.logger.info("macOS 27+ collapse safeStart=\(safeStart) gap=\(availableGap) anchorX=\(anchorX) zoneLeft=\(rightZoneLeft)")

        collapseFitTask = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, self.isEnabled, self.isCollapsed else { return }

            @MainActor
            func isSpacerFitted() -> Bool {
                guard let sw = spacerItem.button?.window,
                      let tw = toggleItem.button?.window else { return false }
                let sf = sw.frame
                let tf = tw.frame
                // Fitted means: visible on-screen, stays right of the notch/zone floor, and sits flush against toggle
                return sf.origin.y >= 0 &&
                    sf.width >= 20 &&
                    sf.minX >= rightZoneLeft - 6 &&
                    abs(sf.maxX - tf.minX) <= 24
            }

            var currentLen = safeStart
            var fitted = isSpacerFitted()

            // Phase A: Gentle backoff if an extra system indicator (e.g. screen recording pill) reduced free width
            if !fitted {
                for _ in 0..<8 {
                    guard !Task.isCancelled, self.isEnabled, self.isCollapsed else { return }
                    currentLen = max(12, currentLen - 28)
                    spacerItem.length = currentLen
                    try? await Task.sleep(for: .milliseconds(120))
                    if isSpacerFitted() {
                        fitted = true
                        break
                    }
                    if currentLen <= 12 { break }
                }
            }

            // Phase B: Fine upward fill until flush against `<<` so zero 3rd-party icons can sneak in
            var lastGoodLen = fitted ? currentLen : 12
            if fitted {
                for _ in 0..<8 {
                    guard !Task.isCancelled, self.isEnabled, self.isCollapsed else { return }
                    guard let sf = spacerItem.button?.window?.frame else { break }
                    let remainingToLeftEdge = sf.minX - rightZoneLeft
                    // Stop once remaining space left of spacer is <= 38pt (just enough for `<<`, < any icon + `<<`)
                    if remainingToLeftEdge <= 38 { break }

                    let step = min(24, max(8, floor(remainingToLeftEdge - 34)))
                    let candidate = lastGoodLen + step
                    spacerItem.length = candidate
                    try? await Task.sleep(for: .milliseconds(120))
                    if isSpacerFitted() {
                        lastGoodLen = candidate
                    } else {
                        spacerItem.length = lastGoodLen
                        break
                    }
                }
            } else {
                spacerItem.length = lastGoodLen
            }

            guard !Task.isCancelled, self.isEnabled, self.isCollapsed else { return }
            let sf = spacerItem.button?.window?.frame ?? .zero
            let tf = toggleItem.button?.window?.frame ?? .zero
            Self.logger.info("macOS 27+ settled len=\(lastGoodLen) fitted=\(fitted) spacer=(\(sf.origin.x),\(sf.width)) toggleX=\(tf.minX) zoneLeft=\(rightZoneLeft)")
        }
    }

    private func applyExpandedVisuals(toggleItem: NSStatusItem, spacerItem: NSStatusItem) {
        collapseFitTask?.cancel()
        collapseFitTask = nil

        toggleItem.button?.image = expandedChevronImage
        toggleItem.button?.toolTip = "点击收起「│」左侧的状态栏图标（右键更多选项）"

        spacerItem.length = Self.expandedSpacerLength
        spacerItem.button?.isEnabled = true
        spacerItem.button?.image = dividerImage
        spacerItem.button?.toolTip = "按住 ⌘ 将要隐藏的图标拖到此线左侧，点击「›」收起"
    }

    // MARK: - Auto-Collapse (Zero Idle Timers + ⌘-Drag Protection)

    private func scheduleAutoCollapseIfNeeded() {
        cancelAutoCollapse()
        guard isEnabled, !isCollapsed, autoCollapseSeconds > 0 else { return }

        let delay = TimeInterval(autoCollapseSeconds)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled, !self.isCollapsed else { return }
                // Protect user while holding Command or dragging icons in the menu bar
                if NSEvent.modifierFlags.contains(.command) || NSEvent.pressedMouseButtons != 0 {
                    self.postponeAutoCollapse(by: 4)
                    return
                }
                self.setCollapsed(true, notify: true, userInitiated: false)
            }
        }
        autoCollapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func postponeAutoCollapse(by seconds: Int) {
        cancelAutoCollapse()
        guard isEnabled, !isCollapsed else { return }
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled, !self.isCollapsed else { return }
                if NSEvent.modifierFlags.contains(.command) || NSEvent.pressedMouseButtons != 0 {
                    self.postponeAutoCollapse(by: 4)
                    return
                }
                self.setCollapsed(true, notify: true, userInitiated: false)
            }
        }
        autoCollapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + TimeInterval(seconds), execute: work)
    }

    private func cancelAutoCollapse() {
        autoCollapseWorkItem?.cancel()
        autoCollapseWorkItem = nil
    }

    // MARK: - Actions & Context Menu

    @objc private func handleToggleClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu(on: toggleItem, button: sender)
        } else {
            toggle()
        }
    }

    @objc private func handleSpacerClick(_ sender: NSStatusBarButton) {
        guard !isCollapsed else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            showContextMenu(on: spacerItem, button: sender)
        } else if !NSEvent.modifierFlags.contains(.command) {
            setCollapsed(true, notify: true, userInitiated: true)
        }
    }

    private func showContextMenu(on item: NSStatusItem?, button: NSStatusBarButton) {
        guard let item else { return }
        let menu = NSMenu()

        let toggleTitle = isCollapsed ? "展开隐藏图标" : "收起隐藏图标"
        let toggleMenuItem = NSMenuItem(title: toggleTitle, action: #selector(menuToggle), keyEquivalent: "")
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        menu.addItem(.separator())

        let autoHeader = NSMenuItem(title: "展开后自动收起", action: nil, keyEquivalent: "")
        autoHeader.isEnabled = false
        menu.addItem(autoHeader)

        for sec in [0, 5, 10, 15] {
            let label = sec == 0 ? "  不自动收起" : "  \(sec) 秒后自动收起"
            let opt = NSMenuItem(title: label, action: #selector(menuSelectAutoCollapse(_:)), keyEquivalent: "")
            opt.target = self
            opt.tag = sec
            opt.state = (autoCollapseSeconds == sec) ? .on : .off
            menu.addItem(opt)
        }

        menu.addItem(.separator())

        let resetItem = NSMenuItem(title: "重置分隔线位置", action: #selector(menuResetPositions), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        let settingsItem = NSMenuItem(title: "打开 PulseBar 设置…", action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let disableItem = NSMenuItem(title: "关闭状态栏收纳", action: #selector(menuDisable), keyEquivalent: "")
        disableItem.target = self
        menu.addItem(disableItem)

        item.menu = menu
        button.performClick(nil)
        item.menu = nil
    }

    @objc private func menuToggle() { toggle() }
    @objc private func menuResetPositions() { resetPositions() }
    @objc private func menuOpenSettings() { onOpenSettingsRequested?() }
    @objc private func menuDisable() { onDisableRequested?() }
    @objc private func menuSelectAutoCollapse(_ sender: NSMenuItem) {
        autoCollapseSeconds = sender.tag
        onAutoCollapseChanged?(sender.tag)
    }

    // MARK: - Crisp Retina @2x Template Icon Drawing

    private static func makeChevronImage(pointingLeft: Bool) -> NSImage {
        let size = NSSize(width: 14, height: 22)
        return makeTemplateImage(size: size) { ctx in
            let path = CGMutablePath()
            let midY: CGFloat = 11.0
            let halfH: CGFloat = 4.0
            if pointingLeft {
                // ‹
                path.move(to: CGPoint(x: 9.0, y: midY + halfH))
                path.addLine(to: CGPoint(x: 5.0, y: midY))
                path.addLine(to: CGPoint(x: 9.0, y: midY - halfH))
            } else {
                // ›
                path.move(to: CGPoint(x: 5.0, y: midY + halfH))
                path.addLine(to: CGPoint(x: 9.0, y: midY))
                path.addLine(to: CGPoint(x: 5.0, y: midY - halfH))
            }
            ctx.addPath(path)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
    }

    private static func makeDividerImage() -> NSImage {
        let size = NSSize(width: 10, height: 22)
        return makeTemplateImage(size: size) { ctx in
            let barRect = CGRect(x: 4.2, y: 5.0, width: 1.6, height: 12.0)
            let path = CGPath(roundedRect: barRect, cornerWidth: 0.8, cornerHeight: 0.8, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.70).cgColor)
            ctx.fillPath()
        }
    }

    private static func makeEmptySpacerImage() -> NSImage {
        let img = NSImage(size: NSSize(width: 1, height: 22))
        img.isTemplate = true
        return img
    }

    private static func makeTemplateImage(size: NSSize, draw: (CGContext) -> Void) -> NSImage {
        let scale: CGFloat = 2.0
        let pxW = max(1, Int((size.width * scale).rounded(.up)))
        let pxH = max(1, Int((size.height * scale).rounded(.up)))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return NSImage(size: size)
        }
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        if let nsCtx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = nsCtx
            let ctx = nsCtx.cgContext
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            draw(ctx)
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }
}
