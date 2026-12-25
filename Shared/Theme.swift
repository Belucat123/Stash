import SwiftUI

/// Stash's look: a deep green tray, and a marigold arrow dropping into it. Same as the icon.
enum Theme {
    static let ground = Color("Ground")
    static let card = Color("Card")
    static let tray = Color("Tray")
    static let trayInset = Color("TrayInset")
    static let marigold = Color("Marigold")
    static let ink = Color("Ink")
    static let cream = Color(red: 1, green: 0.96, blue: 0.87)
}

/// The evening sky shown when there's no video to show.
struct Dusk: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: Color(red: 0.12, green: 0.23, blue: 0.43), location: 0), .init(color: Color(red: 0.42, green: 0.42, blue: 0.62), location: 0.35),
            .init(color: Color(red: 0.86, green: 0.51, blue: 0.40), location: 0.68), .init(color: Color(red: 0.45, green: 0.19, blue: 0.16), location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }
}

struct MarigoldButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.ink)
            .background(Theme.marigold, in: .rect(cornerRadius: 18, style: .continuous))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

/// The arrow from the app icon.
struct LogoArrow: View {
    var size: CGFloat = 72

    var body: some View {
        ArrowShape()
            .stroke(.white, style: StrokeStyle(lineWidth: size * 0.17, lineCap: .round, lineJoin: .round))
            .frame(width: size * 0.67, height: size * 0.83)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct ArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - rect.width / 2))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - rect.width / 2))
        return path
    }
}
