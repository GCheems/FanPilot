import AppKit
import FanPilotCore
import SwiftUI

enum PilotTheme {
    static let warningAmber = Color(nsColor: .systemOrange)
    static let alertRed = Color(nsColor: .systemRed)
    static let nominalGreen = Color(nsColor: .systemGreen)

    static func temperatureColor(_ value: Double) -> Color {
        if value >= 88 { return alertRed }
        if value >= 80 { return warningAmber }
        return .primary
    }

    static func cpuTemperatureColor(_ band: TemperatureBand) -> Color {
        cpuTemperatureAccent(band).map { Color(nsColor: $0) } ?? .primary
    }

    static func cpuTemperatureAccent(_ band: TemperatureBand) -> NSColor? {
        switch band {
        case .normal: nil
        case .warm: adaptiveColor(light: 0x84520B, dark: 0xFFC575)
        case .elevated: adaptiveColor(light: 0xA33F0F, dark: 0xFF9B60)
        case .high: adaptiveColor(light: 0xB42323, dark: 0xFF7875)
        }
    }

    private static func adaptiveColor(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((rgb >> 16) & 0xff) / 255,
                           green: Double((rgb >> 8) & 0xff) / 255,
                           blue: Double(rgb & 0xff) / 255, alpha: 1)
        }
    }

    static func statusTint(phase: ControlPhase, fanMode: UInt8?) -> Color {
        switch phase {
        case .probing: warningAmber
        case .armed, .controlling: .accentColor
        case .recovery: alertRed
        case .automatic, .blocked:
            fanMode == 1 ? warningAmber : .secondary
        }
    }
}

struct PilotCardSurface: ViewModifier {
    var cornerRadius: CGFloat = 20
    var tint: Color? = nil

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(
                        colorScheme == .dark
                            ? Color.white.opacity(0.045)
                            : Color.black.opacity(0.032)
                    )
                    if let tint {
                        shape.fill(tint.opacity(colorScheme == .dark ? 0.11 : 0.07))
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(0.14), Color.white.opacity(0.04), Color.white.opacity(0.08)]
                            : [Color.white.opacity(0.75), Color.black.opacity(0.06), Color.white.opacity(0.45)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.65
                )
            }
    }
}

extension View {
    func pilotCard(cornerRadius: CGFloat = 20, tint: Color? = nil) -> some View {
        modifier(PilotCardSurface(cornerRadius: cornerRadius, tint: tint))
    }
}

/// Ultra-transparent Liquid Glass button with hover lift and tactile spring press animation.
struct ClearGlassButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var tint: Color? = nil
    var isCircular: Bool = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let glass: Glass = {
            if let tint {
                return .clear.tint(tint.opacity(prominent ? 0.22 : 0.12))
            }
            if prominent {
                return .clear.tint(Color.accentColor.opacity(0.20))
            }
            return .clear
        }()

        let pressed = configuration.isPressed

        configuration.label
            .padding(.horizontal, isCircular ? 0 : 13)
            .padding(.vertical, isCircular ? 0 : 7)
            .contentShape(Capsule())
            .background {
                if isEnabled && (isHovering || (reduceMotion && pressed)) {
                    Capsule()
                        .fill(Color.primary.opacity(reduceMotion && pressed ? 0.12 : (colorScheme == .dark ? 0.06 : 0.04)))
                }
            }
            .glassEffect(reduceMotion ? glass : glass.interactive(), in: .capsule)
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(isHovering ? 0.34 : 0.22), Color.white.opacity(0.06)]
                                : [Color.white.opacity(isHovering ? 0.92 : 0.72), Color.black.opacity(0.08)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.7
                    )
                    .allowsHitTesting(false)
            }
            .scaleEffect(reduceMotion ? 1 : (pressed ? 0.955 : (isHovering && isEnabled ? 1.015 : 1.0)))
            .opacity(isEnabled ? 1.0 : 0.45)
            .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72), value: pressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovering)
            .onHover { hovering in
                isHovering = hovering
            }
    }
}

/// Apple iOS 27 / macOS 27 style draggable, ultra-transparent Liquid Glass segmented slider.
/// Supports both click-to-select and press-and-drag with liquid lens magnification, rubber-band
/// edge resistance, spring settle, and trackpad haptic detents.
struct LiquidGlassSlider<Option: Hashable, LabelContent: View>: View {
    let title: LocalizedStringKey
    let options: [Option]
    let selection: Option?
    var height: CGFloat = 34
    var inset: CGFloat = 3
    var isOptionDisabled: (Option) -> Bool = { _ in false }
    var allowsReselect: (Option) -> Bool = { _ in false }
    let onSelect: (Option) -> Void
    @ViewBuilder let label: (Option, Bool) -> LabelContent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(KeyboardFocusVisibility.self) private var keyboardFocus: KeyboardFocusVisibility?

    @GestureState private var dragLocation: CGFloat?
    @State private var isHovering = false
    @FocusState private var focusedOption: Option?

    var body: some View {
        let count = max(1, options.count)
        let currentIndex = selection.flatMap { options.firstIndex(of: $0) }

        GeometryReader { proxy in
            let innerWidth = max(1, proxy.size.width - inset * 2)
            let segmentWidth = innerWidth / CGFloat(count)
            let restingX = inset + CGFloat(currentIndex ?? 0) * segmentWidth
            let isDragging = isEnabled && dragLocation != nil
            let proposedIndex = dragLocation.flatMap { index(at: $0, segmentWidth: segmentWidth) }
            let activeIndex = isDragging ? (proposedIndex ?? currentIndex) : currentIndex
            let thumbX = isDragging ? thumbPosition(at: dragLocation ?? restingX, segmentWidth: segmentWidth) : restingX

            ZStack(alignment: .leading) {
                // Subtle recessed neutral track
                Capsule()
                    .fill(
                        colorScheme == .dark
                            ? Color.white.opacity(0.065)
                            : Color.black.opacity(0.055)
                    )
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06),
                                lineWidth: 0.6
                            )
                    }

                // Ultra-transparent refractive Liquid Glass sliding lens
                Capsule()
                    .fill(
                        colorScheme == .dark
                            ? Color.white.opacity(isDragging ? 0.11 : 0.06)
                            : Color.white.opacity(isDragging ? 0.42 : 0.28)
                    )
                    .glassEffect(.clear.interactive(), in: .capsule)
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: colorScheme == .dark
                                        ? [Color.white.opacity(isDragging ? 0.55 : 0.34), Color.white.opacity(0.08), Color.white.opacity(0.22)]
                                        : [Color.white.opacity(0.95), Color.black.opacity(0.07), Color.white.opacity(0.65)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: isDragging ? 0.95 : 0.75
                            )
                    }
                    .shadow(
                        color: Color.black.opacity(isDragging ? (colorScheme == .dark ? 0.34 : 0.14) : (colorScheme == .dark ? 0.18 : 0.06)),
                        radius: isDragging ? 10 : 4,
                        x: 0,
                        y: isDragging ? 3 : 1
                    )
                    .frame(width: segmentWidth, height: max(1, height - inset * 2))
                    .scaleEffect(
                        x: isDragging ? 1.045 : (isHovering && isEnabled ? 1.01 : 1.0),
                        y: isDragging ? 1.13 : (isHovering && isEnabled ? 1.02 : 1.0)
                    )
                    .offset(x: thumbX)
                    .animation(
                        reduceMotion ? nil : (isDragging ? .interactiveSpring(response: 0.14, dampingFraction: 0.86)
                            : .spring(response: 0.34, dampingFraction: 0.76)),
                        value: thumbX
                    )
                    .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.72), value: isDragging)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovering)
                    .opacity(activeIndex == nil ? 0 : 1)
                    .allowsHitTesting(false)

                HStack(spacing: 0) {
                    ForEach(options.enumerated(), id: \.element) { index, option in
                        let highlighted = index == activeIndex
                        Button {
                            select(option)
                        } label: {
                            label(option, highlighted)
                                .frame(width: segmentWidth, height: height)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .focusable(isEnabled && !isOptionDisabled(option))
                        .focusEffectDisabled()
                        .disabled(isOptionDisabled(option))
                        .focused($focusedOption, equals: option)
                        .overlay {
                            if keyboardFocus?.isVisible == true && focusedOption == option {
                                Capsule()
                                    .strokeBorder(Color.accentColor, lineWidth: 2)
                                    .padding(1)
                                    .allowsHitTesting(false)
                            }
                        }
                        .opacity((!isEnabled || isOptionDisabled(option)) && !highlighted ? 0.42 : 1.0)
                        .accessibilityAddTraits(option == selection ? [.isSelected] : [])
                        .onKeyPress(keys: [.space, .return]) { _ in
                            select(option)
                            return .handled
                        }
                    }
                }
                .padding(.horizontal, inset)
            }
            .contentShape(Capsule())
            .highPriorityGesture(
                DragGesture(minimumDistance: 5)
                    .updating($dragLocation) { value, location, _ in
                        location = value.location.x
                    }
                    .onEnded { value in
                        guard let index = index(at: value.location.x, segmentWidth: segmentWidth) else { return }
                        select(options[index])
                    },
                including: isEnabled ? .all : .subviews
            )
            .onChange(of: proposedIndex) { _, next in
                if isDragging && next != nil {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
            }
            .onHover { hovering in
                isHovering = hovering
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
    }

    private func index(at location: CGFloat, segmentWidth: CGFloat) -> Int? {
        guard !options.isEmpty else { return nil }
        let index = min(options.count - 1, max(0, Int(floor((location - inset) / segmentWidth))))
        return isOptionDisabled(options[index]) ? nil : index
    }

    private func thumbPosition(at location: CGFloat, segmentWidth: CGFloat) -> CGFloat {
        let end = inset + CGFloat(max(0, options.count - 1)) * segmentWidth
        let raw = location - segmentWidth / 2
        let clamped = min(end, max(inset, raw))
        return clamped + (raw - clamped) * 0.22
    }

    private func select(_ option: Option) {
        guard isEnabled, !isOptionDisabled(option), option != selection || allowsReselect(option) else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        onSelect(option)
    }
}
