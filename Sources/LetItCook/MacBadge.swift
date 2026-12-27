import SwiftUI

/// A tiny landscape for the verified power state. Only the wallpaper animates.
struct MacBadge: View {
    let style: Status.Style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scene: Scene {
        switch style {
        case .normal: .night
        case .monitoring: .daylight
        case .awake: .sunset
        case .grace: .twilight
        case .checking, .warning: .cloudy
        }
    }

    var body: some View {
        VStack(spacing: -1) {
            landscape
                .frame(width: 72, height: 45)
                .animation(reduceMotion ? nil : .smooth(duration: 0.48), value: scene)
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(bottomLeadingRadius: 1, bottomTrailingRadius: 1)
                        .fill(.black).frame(width: 9, height: 2)
                }
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .padding(.bottom, 1)
                .padding(1.5)
                .background(.black, in: RoundedRectangle(cornerRadius: 3.5))
                .overlay(RoundedRectangle(cornerRadius: 3.5).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.2), radius: 1.3, y: 1)
            let base = UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3)
            base.fill(.linearGradient(colors: [.gray, .white, .gray, .init(white: 0.86), .gray, .white, .gray],
                                      startPoint: .leading, endPoint: .trailing))
                .overlay(base.fill(.linearGradient(colors: [.white.opacity(0.5), .black.opacity(0.5)],
                                                   startPoint: .top, endPoint: .bottom)))
                .overlay(alignment: .top) {
                    UnevenRoundedRectangle(bottomLeadingRadius: 2, bottomTrailingRadius: 2)
                        .fill(.black.opacity(0.27)).frame(width: 14, height: 1.5)
                }
                .frame(width: 89, height: 3.5)
                .shadow(color: .black.opacity(0.24), radius: 1.5, y: 1)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    // A fixed 72 × 45 canvas keeps the shoreline pixel-aligned with the screen.
    private var landscape: some View {
        let colors = scene.palette
        return ZStack {
            LinearGradient(colors: colors.sky, startPoint: .top, endPoint: .init(x: 0.5, y: 0.66))
            stars.opacity(scene == .night ? 1 : scene == .twilight ? 0.52 : 0)
            RadialGradient(colors: [colors.light.opacity(0.95), colors.light.opacity(0)],
                           center: .center, startRadius: 0, endRadius: 22)
                .offset(x: 3, y: scene == .night ? -10 : scene == .daylight ? -8 : 3)
                .opacity(scene == .night || scene == .cloudy ? 0.27 : 0.94)
            Circle().fill(Color(0xfffae2)).frame(width: 12, height: 12)
                .offset(x: scene == .daylight || scene == .sunset ? 3 : -10,
                        y: scene == .daylight ? -9 : scene == .sunset ? 0 : 14)
            Image(systemName: "moon.fill")
                .font(.system(size: 12)).foregroundStyle(.white)
                .offset(x: scene == .night ? 7 : 19, y: scene == .night ? -9 : 14)
            ridge.fill(colors.hills)
            LinearGradient(colors: [colors.water, colors.middle], startPoint: .top, endPoint: .bottom)
                .frame(height: 16).offset(y: 14.5)
            reflection.offset(x: scene == .night ? 4 : 0)
                .opacity(scene == .cloudy ? 0.16 : scene == .twilight ? 0.45 : 1)
            ridge.fill(colors.middle).scaleEffect(x: -1.25, y: 1.28).offset(x: 3, y: 3.5)
            ridge.fill(colors.shore).scaleEffect(x: 1.4, y: 1.55).offset(x: -3, y: 10)
        }
        .drawingGroup()
    }

    private var ridge: Path {
        Path { p in
            p.move(to: .init(x: 0, y: 13))
            p.addCurve(to: .init(x: 16, y: 21), control1: .init(x: 11, y: 13), control2: .init(x: 10, y: 19))
            p.addCurve(to: .init(x: 34, y: 29), control1: .init(x: 25, y: 21), control2: .init(x: 22, y: 27))
            p.addLine(to: .init(x: 19, y: 30))
            p.addLine(to: .init(x: 25, y: 32))
            p.addLine(to: .init(x: 0, y: 35))
            p.move(to: .init(x: 72, y: 19))
            p.addCurve(to: .init(x: 58, y: 25), control1: .init(x: 62, y: 19), control2: .init(x: 66, y: 24))
            p.addLine(to: .init(x: 44, y: 29))
            p.addLine(to: .init(x: 58, y: 29))
            p.addLine(to: .init(x: 50, y: 31))
            p.addLine(to: .init(x: 72, y: 34))
        }
    }

    private var stars: some View {
        Canvas { context, _ in
            for i in 0..<30 {
                let point = CGPoint(x: i * 43 % 72, y: (i * i * 79 + i * 5) % 23)
                let size: CGFloat = i.isMultiple(of: 5) ? 1 : 0.6
                let dot = CGRect(origin: point, size: CGSize(width: size, height: size))
                context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(i.isMultiple(of: 3) ? 0.8 : 0.5)))
            }
        }
    }

    private var reflection: some View {
        Canvas { context, _ in
            for i in 0..<13 {
                let width = CGFloat(i % 3 * 3 + 6)
                let line = CGRect(x: CGFloat(i * i % 5 + 37) - width / 2, y: CGFloat(i) * 1.1 + 30,
                                  width: width, height: 0.8)
                context.fill(Path(roundedRect: line, cornerRadius: 0.4), with: .color(.white.opacity(Double(13 - i) * 0.043)))
            }
        }
    }

    private enum Scene {
        case night, daylight, sunset, twilight, cloudy

        var palette: (sky: [Color], light: Color, hills: Color, water: Color, middle: Color, shore: Color) {
            switch self {
            case .night:
                ([Color(0x09122a), Color(0x394a92), Color(0x9699cc)], .white,
                 Color(0x555d91), Color(0x7884b0), Color(0x1e274d), Color(0x0c1229))
            case .daylight:
                ([Color(0x386dd3), Color(0x6ac2ff), Color(0xffdfb9)], .white,
                 Color(0x689dd0), Color(0xbbecfb), Color(0x264b87), Color(0x13234f))
            case .sunset:
                ([Color(0x501456), Color(0xff5340), Color(0xffce7b)], Color(0xffc140),
                 Color(0xe65b43), Color(0xffad63), Color(0x8d2741), Color(0x311839))
            case .twilight:
                ([Color(0x1c2051), Color(0x9956ae), Color(0xff926b)], Color(0xffb570),
                 Color(0xad5984), Color(0xff9882), Color(0x553367), Color(0x231c49))
            case .cloudy:
                ([Color(0x333849), Color(0x858da8), Color(0xffd6bd)], Color(0xffdeb5),
                 Color(0x9193a3), Color(0xc4bac5), Color(0x5c6178), Color(0x282b3b))
            }
        }
    }
}

private extension Color {
    init(_ hex: Int) {
        self.init(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
