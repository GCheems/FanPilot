import AppKit
import SwiftUI

struct FanRotorIcon: NSViewRepresentable {
    let tier: FanSpeedTier?
    let emphasized: Bool

    func makeNSView(context: Context) -> RotorView {
        RotorView(frame: .zero)
    }

    func updateNSView(_ view: RotorView, context: Context) {
        view.update(tier: tier, emphasized: emphasized)
    }

    static func dismantleNSView(_ view: RotorView, coordinator: ()) {
        view.stopRotation()
    }

    final class RotorView: NSView {
        private static let rotationKey = "fanRotation"
        private static let configuration = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
        private let blades = CALayer()
        private var currentTier: FanSpeedTier?
        private var currentEmphasis: Bool?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            blades.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
            blades.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            blades.contentsGravity = .resizeAspect
            layer?.addSublayer(blades)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            // AppKit positions the backing layer. Only the centered symbol rotates.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            blades.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateSymbol()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateBackingScale()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            updateBackingScale()
        }

        private func updateBackingScale() {
            let scale = window?.backingScaleFactor ?? 1
            guard blades.contentsScale != scale else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            blades.contentsScale = scale
            updateSymbol()
            CATransaction.commit()
        }

        func update(tier: FanSpeedTier?, emphasized: Bool) {
            if currentEmphasis != emphasized {
                currentEmphasis = emphasized
                updateSymbol()
            }

            guard tier != currentTier else { return }
            currentTier = tier
            let transform = blades.presentation()?.transform ?? blades.transform
            let angle = atan2(transform.m12, transform.m11)
            guard let tier else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                blades.transform = transform
                blades.removeAnimation(forKey: Self.rotationKey)
                CATransaction.commit()
                return
            }
            blades.removeAnimation(forKey: Self.rotationKey)

            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = angle
            rotation.toValue = angle + 2 * .pi
            rotation.duration = tier.secondsPerTurn
            rotation.repeatCount = .infinity
            rotation.timingFunction = CAMediaTimingFunction(name: .linear)
            blades.add(rotation, forKey: Self.rotationKey)
        }

        func stopRotation() {
            blades.removeAnimation(forKey: Self.rotationKey)
        }

        private func updateSymbol() {
            guard let emphasized = currentEmphasis else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let symbol = emphasized ? "fan.fill" : "fan"
                let tint = emphasized ? NSColor.labelColor : .secondaryLabelColor
                let configuration = Self.configuration.applying(.init(paletteColors: [tint]))
                blades.contents = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(configuration)
            }
        }
    }
}
