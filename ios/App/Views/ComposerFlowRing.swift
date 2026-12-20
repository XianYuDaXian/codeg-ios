import SwiftUI

/// Rotate a square under a stationary mask so the rounded corners never move.
struct ComposerFlowRing: View {
    let radius: CGFloat
    @State private var rotating = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let side = hypot(size.width, size.height) + 4
            let red = Color(red: 1, green: 69.0 / 255, blue: 58.0 / 255)
            AngularGradient(colors: [red, Color(red: 50.0 / 255, green: 215.0 / 255, blue: 75.0 / 255),
                                     Color(red: 10.0 / 255, green: 132.0 / 255, blue: 1), red], center: .center)
                .frame(width: side, height: side)
                .rotationEffect(.degrees(rotating ? 360 : 0))
                .animation(rotating ? .linear(duration: 2.5).repeatForever(autoreverses: false) : nil, value: rotating)
                .position(x: size.width / 2, y: size.height / 2)
        }
        .mask(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(lineWidth: 1))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: scenePhase, initial: true) { _, phase in rotating = phase == .active }
    }
}
