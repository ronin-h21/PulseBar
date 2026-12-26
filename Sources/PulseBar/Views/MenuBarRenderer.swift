import AppKit
import CoreGraphics
import CoreText
import Foundation

/// Flagship Retina @2x native macOS menu bar renderer.
/// Uses CoreText exact typographic baselines and pre-rasterized @2x CGImage SF Symbols
/// inside a pure CoreGraphics context — zero CoreSVG churn and zero redundant redraws per tick.
enum MenuBarRenderer {
    private static let barHeight: CGFloat = 22.0
    private static let opticalCenterY: CGFloat = 11.0
    private static let edgePad: CGFloat = 3.0
    private static let itemGap: CGFloat = 7.0
    private static let iconTextGap: CGFloat = 3.0
    private static let dividerPad: CGFloat = 5.5
    private static let maxSymbolCacheEntries = 32

    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10.6, weight: .medium)
    private static let unitFont = NSFont.systemFont(ofSize: 8.8, weight: .medium)
    private static let deviceRGB = CGColorSpaceCreateDeviceRGB()

    // Cached CoreText attribute dictionaries (zero per-tick dictionary/NSColor allocation)
    private static let valueAttrs96: CFDictionary = makeTextAttrs(font: valueFont, alpha: 0.96)
    private static let valueAttrs98: CFDictionary = makeTextAttrs(font: valueFont, alpha: 0.98)
    private static let valueAttrs72: CFDictionary = makeTextAttrs(font: valueFont, alpha: 0.72)
    private static let unitAttrs68: CFDictionary = makeTextAttrs(font: unitFont, alpha: 0.68)

    struct Config: Equatable, Sendable {
        var minimalMode: Bool = false
        var showCPU: Bool = true
        var showMemory: Bool = true
        var showGPU: Bool = false
        var showTemp: Bool = false
        var showNet: Bool = true
        var showBattery: Bool = false
    }

    /// Zero-allocation value-type render key for skipping identical menu bar ticks.
    struct RenderSignature: Equatable, Sendable {
        let config: Config
        let cpuInt: Int
        let memInt: Int
        let gpuInt: Int
        let gpuAvailable: Bool
        let tempInt: Int
        let hasBattery: Bool
        let batteryPercent: Int
        let isCharging: Bool
        let speedMagnitude: Int
        let speedUnitCode: UInt8
        let isNetActive: Bool
        let scaleTenths: Int
        let isDarkAppearance: Bool

        init(
            config: Config,
            cpuPercent: Double,
            memPercent: Double,
            gpuPercent: Double,
            gpuAvailable: Bool,
            tempC: Double,
            downBytesPerSec: Double,
            hasBattery: Bool,
            batteryPercent: Int,
            isCharging: Bool,
            scale: CGFloat = 2.0,
            isDarkAppearance: Bool = false
        ) {
            self.config = config
            self.cpuInt = (config.minimalMode || config.showCPU) ? Int(min(100, max(0, cpuPercent)).rounded()) : -1
            self.memInt = (config.minimalMode || config.showMemory) ? Int(min(100, max(0, memPercent)).rounded()) : -1
            self.gpuAvailable = (!config.minimalMode && config.showGPU) ? gpuAvailable : false
            self.gpuInt = self.gpuAvailable ? Int(min(100, max(0, gpuPercent)).rounded()) : -1
            self.tempInt = (!config.minimalMode && config.showTemp && tempC > 0) ? Int(tempC.rounded()) : -1
            self.hasBattery = (!config.minimalMode && config.showBattery) ? hasBattery : false
            self.batteryPercent = self.hasBattery ? batteryPercent : -1
            self.isCharging = self.hasBattery ? isCharging : false
            if config.showNet {
                let q = MenuBarRenderer.quantizedSpeed(downBytesPerSec)
                self.speedMagnitude = q.magnitude
                self.speedUnitCode = q.unitCode
                self.isNetActive = downBytesPerSec >= 1024
            } else {
                self.speedMagnitude = -1
                self.speedUnitCode = 0
                self.isNetActive = false
            }
            self.scaleTenths = Int((max(1.0, min(3.0, scale)) * 10.0).rounded())
            self.isDarkAppearance = isDarkAppearance
        }
    }

    private struct CachedSymbol {
        let cgImage: CGImage
        let size: NSSize
    }

    private static let cacheLock = NSLock()
    private static var symbolCache: [String: CachedSymbol] = [:]
    private static var symbolCacheOrder: [String] = []
    private static var lastSignature: RenderSignature?
    private static var lastRenderedImage: NSImage?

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
        isCharging: Bool,
        scale: CGFloat = 2.0,
        isDarkAppearance: Bool = false
    ) -> NSImage {
        let signature = RenderSignature(
            config: config,
            cpuPercent: cpuPercent,
            memPercent: memPercent,
            gpuPercent: gpuPercent,
            gpuAvailable: gpuAvailable,
            tempC: tempC,
            downBytesPerSec: downBytesPerSec,
            hasBattery: hasBattery,
            batteryPercent: batteryPercent,
            isCharging: isCharging,
            scale: scale,
            isDarkAppearance: isDarkAppearance
        )

        cacheLock.lock()
        if let cachedSig = lastSignature, cachedSig == signature, let cachedImg = lastRenderedImage {
            cacheLock.unlock()
            return cachedImg
        }
        cacheLock.unlock()

        let effectiveScale = max(1.0, min(3.0, scale))
        let image: NSImage = autoreleasepool {
            if config.minimalMode {
                return renderMinimal(
                    cpu: cpuPercent,
                    mem: memPercent,
                    down: downBytesPerSec,
                    showNet: config.showNet,
                    scale: effectiveScale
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
                isCharging: isCharging,
                scale: effectiveScale
            )
        }

        cacheLock.lock()
        lastSignature = signature
        lastRenderedImage = image
        cacheLock.unlock()
        return image
    }

    /// Quantized speed key matching `humanSpeed` display buckets with zero String allocations.
    static func quantizedSpeed(_ bytesPerSec: Double) -> (magnitude: Int, unitCode: UInt8) {
        let kb = 1024.0
        let mb = kb * 1024.0
        let gb = mb * 1024.0
        if bytesPerSec >= gb {
            return (Int(((bytesPerSec / gb) * 10.0).rounded()), 3)
        } else if bytesPerSec >= 10 * mb {
            return (Int((bytesPerSec / mb).rounded()), 2)
        } else if bytesPerSec >= mb {
            return (Int(((bytesPerSec / mb) * 10.0).rounded()), 1)
        } else if bytesPerSec >= kb {
            return (Int((bytesPerSec / kb).rounded()), 0)
        } else {
            return (0, 0)
        }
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

    private static func renderMinimal(cpu: Double, mem: Double, down: Double, showNet: Bool, scale: CGFloat) -> NSImage {
        let iconW: CGFloat = 19.0
        let netBlock = showNet ? measureNetBlock(downBytesPerSec: down, scale: scale) : nil
        var totalW = edgePad + iconW + edgePad
        if let net = netBlock {
            totalW += dividerPad + 1.0 + dividerPad + net.totalWidth
        }

        return makeTemplateImage(size: NSSize(width: ceil(totalW), height: barHeight), scale: scale) { ctx in
            var x = edgePad
            let frameRect = CGRect(x: x, y: opticalCenterY - 6.5, width: iconW, height: 13.0)
            let framePath = CGPath(roundedRect: frameRect, cornerWidth: 3.2, cornerHeight: 3.2, transform: nil)
            ctx.setStrokeColor(gray: 0.0, alpha: 0.78)
            ctx.setLineWidth(1.15)
            ctx.addPath(framePath)
            ctx.strokePath()

            drawMicroBar(x: x + 3.8, y: opticalCenterY - 4.5, width: 4.0, maxHeight: 9.0, fraction: cpu / 100.0, in: ctx)
            drawMicroBar(x: x + 11.2, y: opticalCenterY - 4.5, width: 4.0, maxHeight: 9.0, fraction: mem / 100.0, in: ctx)
            x += iconW

            if let net = netBlock {
                drawHairline(x: x + dividerPad, in: ctx)
                x += dividerPad + 1.0 + dividerPad
                drawNetBlock(net, at: x, in: ctx)
            }
        }
    }

    // MARK: - Modular Single Row (Zero Drift CoreText Optical Alignment)

    private struct MeasuredSegment {
        let symbol: CachedSymbol?
        let iconSize: NSSize
        let iconOpticalBiasY: CGFloat
        let text: String
        let textWidth: CGFloat
        let totalWidth: CGFloat
        let group: Int // 0 = compute, 1 = thermal/battery
    }

    private struct NetBlock {
        let arrow: CachedSymbol?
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
        isCharging: Bool,
        scale: CGFloat
    ) -> NSImage {
        var segments: [MeasuredSegment] = []
        segments.reserveCapacity(5)

        if config.showCPU {
            segments.append(measureSegment(symbolName: "cpu", pointSize: 9.8, biasY: 0.0, text: formatPercent(cpu), minTextWidth: 21.5, group: 0, scale: scale))
        }
        if config.showMemory {
            segments.append(measureSegment(symbolName: "memorychip", pointSize: 9.6, biasY: 0.0, text: formatPercent(mem), minTextWidth: 21.5, group: 0, scale: scale))
        }
        if config.showGPU, let g = gpu {
            segments.append(measureSegment(symbolName: "square.grid.2x2", pointSize: 9.2, biasY: 0.0, text: formatPercent(g), minTextWidth: 21.5, group: 0, scale: scale))
        }
        if config.showTemp && tempC > 0 {
            let tempText = "\(Int(tempC.rounded()))°"
            segments.append(measureSegment(symbolName: "thermometer.medium", pointSize: 10.0, biasY: 0.0, text: tempText, minTextWidth: 18.0, group: 1, scale: scale))
        }
        if config.showBattery && hasBattery {
            let batSym = isCharging ? "battery.100percent.bolt" : (batteryPercent >= 60 ? "battery.75percent" : "battery.25percent")
            segments.append(measureSegment(symbolName: batSym, pointSize: 9.4, biasY: 0.0, text: "\(batteryPercent)%", minTextWidth: 21.5, group: 1, scale: scale))
        }

        let netBlock = config.showNet ? measureNetBlock(downBytesPerSec: down, scale: scale) : nil

        // Fallback if user unchecked everything: render minimal icon
        if segments.isEmpty && netBlock == nil {
            return renderMinimal(cpu: cpu, mem: mem, down: down, showNet: false, scale: scale)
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

        return makeTemplateImage(size: NSSize(width: ceil(totalW), height: barHeight), scale: scale) { ctx in
            var x = edgePad
            for (idx, seg) in segments.enumerated() {
                if idx > 0 {
                    if segments[idx - 1].group != seg.group {
                        drawHairline(x: x + dividerPad, in: ctx)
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
                    drawHairline(x: x + dividerPad, in: ctx)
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

    private static func makeTextAttrs(font: NSFont, alpha: CGFloat) -> CFDictionary {
        let color = CGColor(gray: 0.0, alpha: alpha)
        let dict: [CFString: Any] = [
            kCTFontAttributeName: font as CTFont,
            kCTForegroundColorAttributeName: color
        ]
        return dict as CFDictionary
    }

    /// Pre-rasterizes each SF Symbol once to a tiny @2x CGImage (~1-2 KB) and caps the cache at 32 entries.
    /// Avoids retaining CoreSVG document trees or traversing CoreSVG on every 3-second tick.
    private static func loadSymbol(name: String, pointSize: CGFloat, weight: NSFont.Weight = .medium, scale: CGFloat) -> CachedSymbol? {
        let scaleKey = Int((scale * 10.0).rounded())
        let key = "\(name)_\(pointSize)_\(weight.rawValue)_\(scaleKey)"

        cacheLock.lock()
        if let cached = symbolCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let rasterized: CachedSymbol? = autoreleasepool {
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            guard let nsImg = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else {
                return nil
            }
            let size = nsImg.size
            let pxW = max(1, Int((size.width * scale).rounded(.up)))
            let pxH = max(1, Int((size.height * scale).rounded(.up)))
            guard let ctx = CGContext(
                data: nil,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: deviceRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            ctx.scaleBy(x: scale, y: scale)
            ctx.interpolationQuality = .high

            NSGraphicsContext.saveGraphicsState()
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.current = nsCtx
            nsImg.draw(
                in: NSRect(origin: .zero, size: size),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
            NSGraphicsContext.restoreGraphicsState()

            guard let cgImg = ctx.makeImage() else { return nil }
            return CachedSymbol(cgImage: cgImg, size: size)
        }

        guard let rasterized else { return nil }

        cacheLock.lock()
        if symbolCache[key] == nil {
            if symbolCache.count >= maxSymbolCacheEntries, !symbolCacheOrder.isEmpty {
                let oldest = symbolCacheOrder.removeFirst()
                symbolCache.removeValue(forKey: oldest)
            }
            symbolCache[key] = rasterized
            symbolCacheOrder.append(key)
        }
        cacheLock.unlock()
        return rasterized
    }

    private static func makeCTLine(_ text: String, attrs: CFDictionary) -> CTLine {
        let cfAttr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs)!
        return CTLineCreateWithAttributedString(cfAttr)
    }

    private static func measureCTWidth(_ text: String, attrs: CFDictionary) -> CGFloat {
        let line = makeCTLine(text, attrs: attrs)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    private static func measureSegment(
        symbolName: String,
        pointSize: CGFloat,
        biasY: CGFloat,
        text: String,
        minTextWidth: CGFloat,
        group: Int,
        scale: CGFloat
    ) -> MeasuredSegment {
        let sym = loadSymbol(name: symbolName, pointSize: pointSize, weight: .medium, scale: scale)
        let iconSize = sym?.size ?? NSSize(width: 11, height: 11)
        let measured = measureCTWidth(text, attrs: valueAttrs96)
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

    private static func measureNetBlock(downBytesPerSec: Double, scale: CGFloat) -> NetBlock {
        let speed = humanSpeed(downBytesPerSec)
        let arrow = loadSymbol(name: "arrow.down", pointSize: 8.6, weight: .bold, scale: scale)
        let arrowSize = arrow?.size ?? NSSize(width: 7.5, height: 9.5)
        let numW = max(19.5, measureCTWidth(speed.number, attrs: valueAttrs98))
        let unitW = max(21.5, measureCTWidth(speed.unit, attrs: unitAttrs68))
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
    private static let sharedDigitBaselineY: CGFloat = ((opticalCenterY - valueFont.capHeight / 2.0) * 2.0).rounded() / 2.0

    private static func drawSymbol(_ sym: CachedSymbol, at x: CGFloat, biasY: CGFloat, alpha: CGFloat, in ctx: CGContext) {
        let y = ((opticalCenterY - sym.size.height / 2.0 + biasY) * 2.0).rounded() / 2.0
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.draw(sym.cgImage, in: CGRect(x: x, y: y, width: sym.size.width, height: sym.size.height))
        ctx.restoreGState()
    }

    private static func drawSegment(_ seg: MeasuredSegment, at x: CGFloat, in ctx: CGContext) {
        if let sym = seg.symbol {
            drawSymbol(sym, at: x, biasY: seg.iconOpticalBiasY, alpha: 0.86, in: ctx)
        }
        drawTextOnBaseline(
            seg.text,
            x: x + seg.iconSize.width + iconTextGap,
            slotWidth: seg.textWidth,
            attrs: valueAttrs96,
            baselineY: sharedDigitBaselineY,
            rightAlign: false,
            in: ctx
        )
    }

    private static func drawNetBlock(_ net: NetBlock, at x: CGFloat, in ctx: CGContext) {
        if let arrow = net.arrow {
            drawSymbol(arrow, at: x, biasY: 0.0, alpha: net.isActive ? 0.95 : 0.62, in: ctx)
        }

        let numX = x + net.arrowSize.width + 2.5
        drawTextOnBaseline(
            net.number,
            x: numX,
            slotWidth: net.numberWidth,
            attrs: net.isActive ? valueAttrs98 : valueAttrs72,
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
            attrs: unitAttrs68,
            baselineY: sharedDigitBaselineY,
            rightAlign: false,
            in: ctx
        )
    }

    private static func drawTextOnBaseline(
        _ text: String,
        x: CGFloat,
        slotWidth: CGFloat,
        attrs: CFDictionary,
        baselineY: CGFloat,
        rightAlign: Bool,
        in ctx: CGContext
    ) {
        let line = makeCTLine(text, attrs: attrs)
        let lineW = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let drawX = rightAlign ? (x + max(0, slotWidth - lineW)) : x

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: (drawX * 2.0).rounded() / 2.0, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawMicroBar(x: CGFloat, y: CGFloat, width: CGFloat, maxHeight: CGFloat, fraction: Double, in ctx: CGContext) {
        let clamped = CGFloat(min(1.0, max(0.10, fraction)))
        let trackRect = CGRect(x: x, y: y, width: width, height: maxHeight)
        ctx.setFillColor(gray: 0.0, alpha: 0.22)
        ctx.addPath(CGPath(roundedRect: trackRect, cornerWidth: 1.0, cornerHeight: 1.0, transform: nil))
        ctx.fillPath()

        let fillH = max(1.8, maxHeight * clamped)
        let fillRect = CGRect(x: x, y: y, width: width, height: fillH)
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: 1.0, cornerHeight: 1.0, transform: nil))
        ctx.fillPath()
    }

    private static func drawHairline(x: CGFloat, in ctx: CGContext) {
        let rect = CGRect(x: x, y: opticalCenterY - 5.0, width: 0.85, height: 10.0)
        ctx.setFillColor(gray: 0.0, alpha: 0.26)
        ctx.fill(rect)
    }

    private static func makeTemplateImage(size: NSSize, scale: CGFloat, draw: (CGContext) -> Void) -> NSImage {
        let pxW = max(1, Int((size.width * scale).rounded(.up)))
        let pxH = max(1, Int((size.height * scale).rounded(.up)))

        guard let ctx = CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: deviceRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(size: size)
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        draw(ctx)

        guard let cgImage = ctx.makeImage() else {
            return NSImage(size: size)
        }

        let image = NSImage(cgImage: cgImage, size: size)
        image.isTemplate = true
        return image
    }
}
