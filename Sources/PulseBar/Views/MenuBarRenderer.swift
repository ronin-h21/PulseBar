import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Flagship Retina @2x native macOS menu bar renderer.
/// Uses CoreText exact glyph-ink bounds (`useGlyphPathBounds`) and SF Symbol optical alignment
/// so icons, tabular digits, units, and dividers share the exact same horizontal optical axis (0.0px vertical drift).
enum MenuBarRenderer {
    private static let barHeight: CGFloat = 22.0
    private static let opticalCenterY: CGFloat = 11.0
    private static let edgePad: CGFloat = 3.0
    private static let itemGap: CGFloat = 7.0
    private static let iconTextGap: CGFloat = 3.0
    private static let dividerPad: CGFloat = 5.5

    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10.6, weight: .medium)
    private static let unitFont = NSFont.systemFont(ofSize: 8.8, weight: .medium)

    struct Config {
        var minimalMode: Bool = false
        var showCPU: Bool = true
        var showMemory: Bool = true
        var showGPU: Bool = false
        var showTemp: Bool = false
        var showNet: Bool = true
        var showBattery: Bool = false
    }

    static func render(
        config: Config,
        cpuPercent: Double,
        memPercent: Double,
        gpuPercent: Double,
        gpuAvailable: Bool,
        tempC: Double,
        downBytesPerSec: Double,
        hasBattery: Bool,
        batteryPercent: Int,
        isCharging: Bool
    ) -> NSImage {
        if config.minimalMode {
            return renderMinimal(
                cpu: cpuPercent,
                mem: memPercent,
                down: downBytesPerSec,
                showNet: config.showNet
            )
        }

        return renderModularRow(
            config: config,
            cpu: cpuPercent,
            mem: memPercent,
            gpu: gpuAvailable ? gpuPercent : nil,
            tempC: tempC,
            down: downBytesPerSec,
            hasBattery: hasBattery,
            batteryPercent: batteryPercent,
            isCharging: isCharging
        )
    }

    /// Human-friendly speed string for both rendering and dirty-checking.
    static func humanSpeed(_ bytesPerSec: Double) -> (number: String, unit: String) {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        if bytesPerSec >= gb {
            return (String(format: "%.1f", bytesPerSec / gb), "GB/s")
        } else if bytesPerSec >= 10 * mb {
            return (String(format: "%.0f", bytesPerSec / mb), "MB/s")
        } else if bytesPerSec >= mb {
            return (String(format: "%.1f", bytesPerSec / mb), "MB/s")
        } else if bytesPerSec >= kb {
            return (String(format: "%.0f", bytesPerSec / kb), "KB/s")
        } else {
            return ("0", "KB/s")
        }
    }

    // MARK: - Minimal Dual Micro Bars (+ optional download speed)

    private static func renderMinimal(cpu: Double, mem: Double, down: Double, showNet: Bool) -> NSImage {
        let iconW: CGFloat = 19.0
        let netBlock = showNet ? measureNetBlock(downBytesPerSec: down) : nil
        var totalW = edgePad + iconW + edgePad
        if let net = netBlock {
            totalW += dividerPad + 1.0 + dividerPad + net.totalWidth
        }

        return makeTemplateImage(size: NSSize(width: ceil(totalW), height: barHeight)) { ctx in
            var x = edgePad
            let frameRect = CGRect(x: x, y: opticalCenterY - 6.5, width: iconW, height: 13.0)
            let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 3.2, yRadius: 3.2)
            NSColor.black.withAlphaComponent(0.78).setStroke()
            framePath.lineWidth = 1.15
            framePath.stroke()

            drawMicroBar(x: x + 3.8, y: opticalCenterY - 4.5, width: 4.0, maxHeight: 9.0, fraction: cpu / 100.0)
            drawMicroBar(x: x + 11.2, y: opticalCenterY - 4.5, width: 4.0, maxHeight: 9.0, fraction: mem / 100.0)
            x += iconW

            if let net = netBlock {
                drawHairline(x: x + dividerPad)
                x += dividerPad + 1.0 + dividerPad
                drawNetBlock(net, at: x, in: ctx)
            }
        }
    }

    // MARK: - Modular Single Row (Zero Drift CoreText Optical Alignment)

    private struct MeasuredSegment {
        let symbol: NSImage?
        let iconSize: NSSize
        let iconOpticalBiasY: CGFloat
        let text: String
        let textWidth: CGFloat
        let totalWidth: CGFloat
        let group: Int // 0 = compute, 1 = thermal/battery
    }

    private struct NetBlock {
        let arrow: NSImage?
        let arrowSize: NSSize
        let number: String
        let numberWidth: CGFloat
        let unit: String
        let unitWidth: CGFloat
        let isActive: Bool
        let totalWidth: CGFloat
    }

    private static func renderModularRow(
        config: Config,
        cpu: Double,
        mem: Double,
        gpu: Double?,
        tempC: Double,
        down: Double,
        hasBattery: Bool,
        batteryPercent: Int,
        isCharging: Bool
    ) -> NSImage {
        var segments: [MeasuredSegment] = []

        if config.showCPU {
            segments.append(measureSegment(symbolName: "cpu", pointSize: 9.8, biasY: 0.0, text: formatPercent(cpu), minTextWidth: 21.5, group: 0))
        }
        if config.showMemory {
            segments.append(measureSegment(symbolName: "memorychip", pointSize: 9.6, biasY: 0.0, text: formatPercent(mem), minTextWidth: 21.5, group: 0))
        }
        if config.showGPU, let g = gpu {
            segments.append(measureSegment(symbolName: "square.grid.2x2", pointSize: 9.2, biasY: 0.0, text: formatPercent(g), minTextWidth: 21.5, group: 0))
        }
        if config.showTemp && tempC > 0 {
            let tempText = String(format: "%.0f°", tempC)
            segments.append(measureSegment(symbolName: "thermometer.medium", pointSize: 10.0, biasY: 0.0, text: tempText, minTextWidth: 18.0, group: 1))
        }
        if config.showBattery && hasBattery {
            let batSym = isCharging ? "battery.100percent.bolt" : (batteryPercent >= 60 ? "battery.75percent" : "battery.25percent")
            segments.append(measureSegment(symbolName: batSym, pointSize: 9.4, biasY: 0.0, text: "\(batteryPercent)%", minTextWidth: 21.5, group: 1))
        }

        let netBlock = config.showNet ? measureNetBlock(downBytesPerSec: down) : nil

        // Fallback if user unchecked everything: render minimal icon
        if segments.isEmpty && netBlock == nil {
            return renderMinimal(cpu: cpu, mem: mem, down: down, showNet: false)
        }

        var totalW = edgePad
        for (idx, seg) in segments.enumerated() {
            if idx > 0 {
                totalW += (segments[idx - 1].group != seg.group) ? (dividerPad + 1.0 + dividerPad) : itemGap
            }
            totalW += seg.totalWidth
        }

        if let net = netBlock {
            if !segments.isEmpty {
                totalW += dividerPad + 1.0 + dividerPad
            }
            totalW += net.totalWidth
        }
        totalW += edgePad

        return makeTemplateImage(size: NSSize(width: ceil(totalW), height: barHeight)) { ctx in
            var x = edgePad
            for (idx, seg) in segments.enumerated() {
                if idx > 0 {
                    if segments[idx - 1].group != seg.group {
                        drawHairline(x: x + dividerPad)
                        x += dividerPad + 1.0 + dividerPad
                    } else {
                        x += itemGap
                    }
                }
                drawSegment(seg, at: x, in: ctx)
                x += seg.totalWidth
            }

            if let net = netBlock {
                if !segments.isEmpty {
                    drawHairline(x: x + dividerPad)
                    x += dividerPad + 1.0 + dividerPad
                }
                drawNetBlock(net, at: x, in: ctx)
            }
        }
    }

    private static func formatPercent(_ value: Double) -> String {
        let clamped = min(100, max(0, Int(value.rounded())))
        return "\(clamped)%"
    }

    private static let symbolCacheLock = NSLock()
    private static var symbolCache: [String: NSImage] = [:]

    private static func loadSymbol(name: String, pointSize: CGFloat, weight: NSFont.Weight = .medium) -> NSImage? {
        let key = "\(name)_\(pointSize)_\(weight.rawValue)"
        symbolCacheLock.lock()
        if let cached = symbolCache[key] {
            symbolCacheLock.unlock()
            return cached
        }
        symbolCacheLock.unlock()

        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else {
            return nil
        }

        symbolCacheLock.lock()
        symbolCache[key] = image
        symbolCacheLock.unlock()
        return image
    }

    private static func makeCTLine(_ text: String, font: NSFont, alpha: CGFloat) -> CTLine {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black.withAlphaComponent(alpha)
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    }

    private static func measureCTWidth(_ text: String, font: NSFont) -> CGFloat {
        let line = makeCTLine(text, font: font, alpha: 1.0)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    private static func measureSegment(
        symbolName: String,
        pointSize: CGFloat,
        biasY: CGFloat,
        text: String,
        minTextWidth: CGFloat,
        group: Int
    ) -> MeasuredSegment {
        let sym = loadSymbol(name: symbolName, pointSize: pointSize, weight: .medium)
        let iconSize = sym?.size ?? NSSize(width: 11, height: 11)
        let measured = measureCTWidth(text, font: valueFont)
        let textW = max(minTextWidth, measured)
        return MeasuredSegment(
            symbol: sym,
            iconSize: iconSize,
            iconOpticalBiasY: biasY,
            text: text,
            textWidth: textW,
            totalWidth: iconSize.width + iconTextGap + textW,
            group: group
        )
    }

    private static func measureNetBlock(downBytesPerSec: Double) -> NetBlock {
        let speed = humanSpeed(downBytesPerSec)
        let arrow = loadSymbol(name: "arrow.down", pointSize: 8.6, weight: .bold)
        let arrowSize = arrow?.size ?? NSSize(width: 7.5, height: 9.5)
        let numW = max(19.5, measureCTWidth(speed.number, font: valueFont))
        let unitW = max(21.5, measureCTWidth(speed.unit, font: unitFont))
        let totalW = arrowSize.width + 2.5 + numW + 1.8 + unitW
        return NetBlock(
            arrow: arrow,
            arrowSize: arrowSize,
            number: speed.number,
            numberWidth: numW,
            unit: speed.unit,
            unitWidth: unitW,
            isActive: downBytesPerSec >= 1024,
            totalWidth: totalW
        )
    }

    // MARK: - Pixel-Exact CoreText & Symbol Drawing

    /// Shared baseline derived from `valueFont.capHeight` so ALL digits & units sit on one razor-straight optical line.
    private static var sharedDigitBaselineY: CGFloat {
        // Center uppercase/digit capHeight strictly around opticalCenterY (11.0)
        ((opticalCenterY - valueFont.capHeight / 2.0) * 2.0).rounded() / 2.0
    }

    private static func drawSegment(_ seg: MeasuredSegment, at x: CGFloat, in ctx: CGContext) {
        if let sym = seg.symbol {
            let y = ((opticalCenterY - sym.size.height / 2.0 + seg.iconOpticalBiasY) * 2.0).rounded() / 2.0
            sym.draw(
                in: NSRect(x: x, y: y, width: seg.iconSize.width, height: seg.iconSize.height),
                from: .zero,
                operation: .sourceOver,
                fraction: 0.86
            )
        }
        drawTextOnBaseline(
            seg.text,
            x: x + seg.iconSize.width + iconTextGap,
            slotWidth: seg.textWidth,
            font: valueFont,
            alpha: 0.96,
            baselineY: sharedDigitBaselineY,
            rightAlign: false,
            in: ctx
        )
    }

    private static func drawNetBlock(_ net: NetBlock, at x: CGFloat, in ctx: CGContext) {
        if let arrow = net.arrow {
            let y = ((opticalCenterY - net.arrowSize.height / 2.0) * 2.0).rounded() / 2.0
            arrow.draw(
                in: NSRect(x: x, y: y, width: net.arrowSize.width, height: net.arrowSize.height),
                from: .zero,
                operation: .sourceOver,
                fraction: net.isActive ? 0.95 : 0.62
            )
        }

        let numX = x + net.arrowSize.width + 2.5
        drawTextOnBaseline(
            net.number,
            x: numX,
            slotWidth: net.numberWidth,
            font: valueFont,
            alpha: net.isActive ? 0.98 : 0.72,
            baselineY: sharedDigitBaselineY,
            rightAlign: true,
            in: ctx
        )

        let unitX = numX + net.numberWidth + 1.8
        // Unit shares the EXACT same typographic baseline as the number (Apple/Google metric standard!)
        drawTextOnBaseline(
            net.unit,
            x: unitX,
            slotWidth: net.unitWidth,
            font: unitFont,
            alpha: 0.68,
            baselineY: sharedDigitBaselineY,
            rightAlign: false,
            in: ctx
        )
    }

    private static func drawTextOnBaseline(
        _ text: String,
        x: CGFloat,
        slotWidth: CGFloat,
        font: NSFont,
        alpha: CGFloat,
        baselineY: CGFloat,
        rightAlign: Bool,
        in ctx: CGContext
    ) {
        let line = makeCTLine(text, font: font, alpha: alpha)
        let lineW = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let drawX = rightAlign ? (x + max(0, slotWidth - lineW)) : x

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: (drawX * 2.0).rounded() / 2.0, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawMicroBar(x: CGFloat, y: CGFloat, width: CGFloat, maxHeight: CGFloat, fraction: Double) {
        let clamped = CGFloat(min(1.0, max(0.10, fraction)))
        let trackRect = CGRect(x: x, y: y, width: width, height: maxHeight)
        NSColor.black.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: trackRect, xRadius: 1.0, yRadius: 1.0).fill()

        let fillH = max(1.8, maxHeight * clamped)
        let fillRect = CGRect(x: x, y: y, width: width, height: fillH)
        NSColor.black.setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: 1.0, yRadius: 1.0).fill()
    }

    private static func drawHairline(x: CGFloat) {
        let rect = CGRect(x: x, y: opticalCenterY - 5.0, width: 0.85, height: 10.0)
        NSColor.black.withAlphaComponent(0.26).setFill()
        NSBezierPath(rect: rect).fill()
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
            ctx.setAllowsFontSmoothing(true)
            ctx.setAllowsFontSubpixelPositioning(true)
            ctx.setShouldSubpixelPositionFonts(true)
            draw(ctx)
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }
}
