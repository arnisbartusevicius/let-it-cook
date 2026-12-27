import LetItCookCore
import SwiftUI

struct ModePicker: View {
    let selection: Mode
    let select: (Mode) -> Void

    @Environment(\.layoutDirection) private var direction
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @GestureState private var drag: DragGesture.Value?
    @FocusState private var focus: Mode?

    static let order: [Mode] = [.off, .auto, .on]
    static let height: CGFloat = 42
    fileprivate static let inset: CGFloat = 3

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width / CGFloat(Self.order.count)
            let preview = drag.flatMap { target($0, width: geometry.size.width) }
            let active = preview ?? selection
            let offset = position(width: width, preview: preview)
            HStack(spacing: 0) {
                ForEach(Self.order, id: \.self) { mode in
                    Button {
                        if mode != selection { select(mode) }
                    } label: {
                        Text(mode.title)
                    }
                    .buttonStyle(ModeButtonStyle(mode: mode, active: mode == active))
                    .focused($focus, equals: mode)
                    .accessibilityAddTraits(mode == selection ? .isSelected : [])
                    .accessibilityHint(mode.hint)
                    .help(mode.hint)
                }
            }
            .background(alignment: .leading) {
                thumb
                    .padding(Self.inset)
                    .frame(width: width)
                    .offset(x: offset)
                    .animation(reduceMotion || preview != nil ? nil : .spring(duration: 0.30, bounce: 0.08), value: offset)
            }
            .background(.primary.opacity(0.067), in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular)
                .strokeBorder(.primary.opacity(contrast == .increased ? 0.45 : 0.045)))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: active)
            .contentShape(Rectangle())
            .simultaneousGesture(slide(width: geometry.size.width))
        }
        .frame(height: Self.height)
        .opacity(enabled ? 1 : 0.55)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sleep mode")
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard let focus, let current = Self.order.firstIndex(of: focus), enabled else { return .ignored }
            let forward = (press.key == .rightArrow) == (direction == .leftToRight)
            let index = current + (forward ? 1 : -1)
            guard Self.order.indices.contains(index) else { return .handled }
            let next = Self.order[index]
            self.focus = next
            if next != selection { select(next) }
            return .handled
        }
    }

    @ViewBuilder private var thumb: some View {
        let shape = Capsule(style: .circular)
        #if compiler(>=6.2)
        if #available(macOS 26, *), !reduceTransparency {
            // One continuous piece of glass travels under the three fixed labels.
            shape.fill(.white.opacity(scheme == .dark ? 0.10 : 0.28))
                .glassEffect(.regular.interactive(enabled && !reduceMotion), in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0)))
        } else {
            opaqueThumb
        }
        #else
        opaqueThumb
        #endif
    }

    private var opaqueThumb: some View {
        let shape = Capsule(style: .circular)
        return shape.fill(scheme == .dark ? Color(white: 0.35) : .white)
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0.1)))
            .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
    }

    private func position(width: CGFloat, preview: Mode?) -> CGFloat {
        guard preview != nil, let drag, !reduceMotion else {
            return CGFloat(Self.order.firstIndex(of: preview ?? selection) ?? 0) * width
        }
        let origin = CGFloat(Self.order.firstIndex(of: selection) ?? 0) * width
        let delta = direction == .leftToRight ? drag.translation.width : -drag.translation.width
        return min(CGFloat(Self.order.count - 1) * width, max(0, origin + delta))
    }

    // Preview while dragging from the selected mode. Only a release inside
    // the picker can change sleep, even when crossing another mode.
    private func target(_ value: DragGesture.Value, width: CGFloat) -> Mode? {
        guard enabled, width > 0, (0...Self.height).contains(value.location.y) else { return nil }
        func mode(at x: CGFloat) -> Mode? {
            guard x >= 0, x < width else { return nil }
            let column = Int(x / width * CGFloat(Self.order.count))
            return Self.order[direction == .leftToRight ? column : Self.order.count - 1 - column]
        }
        guard mode(at: value.startLocation.x) == selection else { return nil }
        return mode(at: value.location.x)
    }

    private func slide(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($drag) { value, drag, _ in drag = value }
            .onEnded { value in
                if let mode = target(value, width: width), mode != selection { select(mode) }
            }
    }
}

private struct ModeButtonStyle: ButtonStyle {
    let mode: Mode
    let active: Bool
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let accent = mode == .off && scheme == .dark ? Color(red: 0.73, green: 0.72, blue: 1) : mode.tint
        HStack(spacing: 6) {
            Image(systemName: mode.symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 17)
                .foregroundStyle(active ? accent : Color.primary.opacity(hovered ? 1 : 0.72))
                .accessibilityHidden(true)
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active || hovered ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .trailing) {
            if differentiate && active {
                Image(systemName: "checkmark").font(.caption.bold())
                    .padding(.trailing, 6).accessibilityHidden(true)
            }
        }
        .background(.primary.opacity(hovered && !active ? 0.055 : 0), in: Capsule(style: .circular))
        .padding(ModePicker.inset)
        .contentShape(Rectangle())
        .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
        .opacity(pressed && reduceMotion ? 0.72 : 1)
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: pressed)
    }
}

extension Mode {
    var title: String {
        switch self { case .off: "Off"; case .auto: "Auto"; case .on: "On" }
    }
    var symbol: String {
        switch self { case .off: "moon.fill"; case .auto: "sparkles"; case .on: "flame.fill" }
    }
    var tint: Color {
        switch self {
        case .off: .indigo
        case .auto, .on: .orange
        }
    }
    var hint: String {
        switch self {
        case .off: "Allow normal sleep"
        case .auto: "Stay awake during agent work"
        case .on: "Stay awake with the lid closed"
        }
    }
}
