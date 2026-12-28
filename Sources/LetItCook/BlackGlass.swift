import SwiftUI

struct BlackGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            Color.black
        } else {
            LinearGradient(stops: [
                .init(color: .black, location: 0.26),
                .init(color: .black.opacity(0.97), location: 0.58),
                .init(color: .black.opacity(0.81), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .background(.ultraThinMaterial)
        }
    }
}

struct GlassSelection<S: InsettableShape>: View {
    let shape: S
    let interactive: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), !reduceTransparency {
            shape.fill(.white.opacity(scheme == .dark ? 0.10 : 0.28))
                .glassEffect(.regular.interactive(interactive && enabled && !reduceMotion), in: shape)
                .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0)))
        } else {
            opaqueSelection
        }
        #else
        opaqueSelection
        #endif
    }

    private var opaqueSelection: some View {
        shape.fill(scheme == .dark ? Color(white: 0.35) : .white)
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0.1)))
            .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
    }
}
