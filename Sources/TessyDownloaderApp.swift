import SwiftUI

@main
struct TessyDownloaderApp: App {
    @StateObject private var manager = DownloadManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(manager)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

enum Theme {
    static let accent = Color(red: 0.55, green: 0.36, blue: 0.96)
    static let accent2 = Color(red: 0.93, green: 0.28, blue: 0.60)
    static let gradient = LinearGradient(colors: [accent, accent2], startPoint: .leading, endPoint: .trailing)
    static let card = Color(white: 0.11)
}
