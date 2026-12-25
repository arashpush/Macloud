import AppKit
import CoreGraphics

enum AppIconRenderer {
    static func renderDockIcon(isOnAir: Bool) -> NSImage {
        let s: CGFloat = 512
        let image = NSImage(size: NSSize(width: s, height: s))
        image.lockFocus()
        
        guard let ctx = NSGraphicsContext.current?.cgContext else {
            image.unlockFocus()
            return image
        }
        
        let inset = s * 0.09
        let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        let cornerRadius = rect.width * 0.225
        let squircle = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        
        // Soft drop shadow
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.02),
            blur: s * 0.04,
            color: (isOnAir ? NSColor.systemGreen : NSColor.black).withAlphaComponent(isOnAir ? 0.45 : 0.32).cgColor
        )
        ctx.addPath(squircle)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
        
        // Clip to squircle
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()
        
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let colors: [CGColor]
        if isOnAir {
            colors = [
                NSColor(calibratedRed: 0.03, green: 0.28, blue: 0.14, alpha: 1.0).cgColor,
                NSColor(calibratedRed: 0.08, green: 0.62, blue: 0.30, alpha: 1.0).cgColor,
                NSColor(calibratedRed: 0.22, green: 0.85, blue: 0.48, alpha: 1.0).cgColor
            ]
        } else {
            colors = [
                NSColor(calibratedRed: 0.07, green: 0.14, blue: 0.36, alpha: 1.0).cgColor,
                NSColor(calibratedRed: 0.09, green: 0.36, blue: 0.72, alpha: 1.0).cgColor,
                NSColor(calibratedRed: 0.15, green: 0.66, blue: 0.88, alpha: 1.0).cgColor
            ]
        }
        
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: [0.0, 0.55, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: rect.minX, y: rect.minY),
                end: CGPoint(x: rect.maxX, y: rect.maxY),
                options: []
            )
        }
        
        // Specular highlight
        let glowColors = [
            NSColor.white.withAlphaComponent(0.40).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ] as CFArray
        if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                glow,
                startCenter: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.maxY - rect.height * 0.15),
                startRadius: 0,
                endCenter: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.maxY - rect.height * 0.15),
                endRadius: rect.width * 0.85,
                options: []
            )
        }
        
        // Inner glass rim
        ctx.addPath(squircle)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.38).cgColor)
        ctx.setLineWidth(s * 0.015)
        ctx.strokePath()
        
        // Center SF Symbol
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: rect.width * 0.44, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        if let symbol = NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig) {
            let symSize = symbol.size
            let drawRect = CGRect(
                x: rect.midX - symSize.width / 2,
                y: rect.midY - symSize.height / 2,
                width: symSize.width,
                height: symSize.height
            )
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.025, color: NSColor.black.withAlphaComponent(0.28).cgColor)
            symbol.draw(in: drawRect)
            ctx.restoreGState()
        }
        
        ctx.restoreGState()
        image.unlockFocus()
        return image
    }
}
