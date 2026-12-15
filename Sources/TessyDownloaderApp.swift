import SwiftUI

@main
struct TessyDownloaderApp: App {
    @StateObject private var manager = DownloadManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(manager)
                .preferredColorScheme(.dark)
                .tint(Theme.amber)
        }
    }
}

/// Stessa palette di TessyTV: sfondo blu notte, accento ambra, superfici "Liquid Glass".
enum Theme {
    static let amber = Color(red: 0.96, green: 0.65, blue: 0.25)
    static let cyan = Color(red: 0.22, green: 0.74, blue: 0.97)
    static let accent = amber
    static let gradient = LinearGradient(colors: [amber, .orange], startPoint: .leading, endPoint: .trailing)
    static let background = LinearGradient(
        colors: [
            Color(red: 0.05, green: 0.06, blue: 0.10),
            Color(red: 0.08, green: 0.09, blue: 0.13),
            Color(red: 0.04, green: 0.05, blue: 0.08),
        ],
        startPoint: .top,
        endPoint: .bottom
    )
    static let glassStroke = LinearGradient(
        colors: [Color.white.opacity(0.40), Color.white.opacity(0.08), Color.white.opacity(0.24)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct GlassCard: ViewModifier {
    var radius: CGFloat = 22

    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white.opacity(0.05)))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(Theme.glassStroke, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 16, x: 0, y: 8)
        }
    }
}

extension View {
    func glassCard(_ radius: CGFloat = 22) -> some View { modifier(GlassCard(radius: radius)) }
}

/// Pulsante principale ambra con testo nero, come in TessyTV.
struct AmberButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.bold))
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Theme.gradient, in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
