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

/// Riconosce a quali social sei collegato guardando i cookie di sessione salvati dalla WebView.
enum LoginStatus {
    /// Cookie che esiste solo quando l'accesso è completato.
    static let markers: [String: (domains: [String], names: [String])] = [
        "instagram": (["instagram.com"], ["sessionid"]),
        "tiktok": (["tiktok.com"], ["sessionid", "sessionid_ss", "sid_tt"]),
        "x": (["x.com", "twitter.com"], ["auth_token"]),
        "facebook": (["facebook.com"], ["c_user"]),
        "pinterest": (["pinterest.com", "pinterest.it"], ["_auth"]),
    ]

    static func matches(_ cookie: HTTPCookie, site: String) -> Bool {
        guard let m = markers[site] else { return false }
        let domain = cookie.domain.lowercased()
        guard m.domains.contains(where: { domain == $0 || domain.hasSuffix("." + $0) }) else { return false }
        guard m.names.contains(cookie.name), !cookie.value.isEmpty, cookie.value != "0", cookie.value != "\"\"" else {
            return false
        }
        if let exp = cookie.expiresDate, exp < Date() { return false }
        return true
    }

    @MainActor
    static func connectedSites() async -> Set<String> {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        var result = Set<String>()
        for site in markers.keys where cookies.contains(where: { matches($0, site: site) }) {
            result.insert(site)
        }
        return result
    }

    /// Esce da un solo social cancellando cookie e dati dei suoi domini.
    @MainActor
    static func logout(site: String, cookiesFile: URL) async {
        guard let m = markers[site] else { return }
        let store = WKWebsiteDataStore.default()
        for c in await store.httpCookieStore.allCookies() {
            let d = c.domain.lowercased()
            if m.domains.contains(where: { d == $0 || d.hasSuffix("." + $0) }) {
                await store.httpCookieStore.deleteCookie(c)
            }
        }
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        let mine = records.filter { r in
            let name = r.displayName.lowercased()
            return m.domains.contains(where: { name == $0 || name.hasSuffix("." + $0) })
        }
        await store.removeData(ofTypes: types, for: mine)
        await CookieExporter.export(to: cookiesFile)
    }
}
