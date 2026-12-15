import Foundation
import WebKit

/// Esporta i cookie dei login fatti dentro l'app in formato Netscape (cookies.txt),
/// così yt-dlp e gallery-dl possono scaricare contenuti che richiedono l'accesso.
enum CookieExporter {
    @MainActor
    static func export(to file: URL) async {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        if cookies.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        var lines = ["# Netscape HTTP Cookie File", ""]
        for c in cookies {
            let domain = c.domain
            let includeSub = domain.hasPrefix(".") ? "TRUE" : "FALSE"
            let expires = c.expiresDate.map { String(Int($0.timeIntervalSince1970)) } ?? "0"
            let value = c.value.replacingOccurrences(of: "\n", with: "")
            lines.append([domain, includeSub, c.path, c.isSecure ? "TRUE" : "FALSE", expires, c.name, value]
                .joined(separator: "\t"))
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    @MainActor
    static func logoutAll(cookiesFile: URL) async {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await store.removeData(ofTypes: types, modifiedSince: .distantPast)
        try? FileManager.default.removeItem(at: cookiesFile)
    }
}
