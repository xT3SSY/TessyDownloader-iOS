import Foundation
import UIKit
import WebKit

/// Converte in H.264 i video VP9/AV1 (es. alcune storie di Instagram) che iOS non sa aprire.
/// La decodifica la fa WebKit (WebCodecs) in una WebView nascosta: vedi Resources/transcoder.js.
@MainActor
final class VideoTranscoder: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    struct TranscodeError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Oltre questa dimensione la conversione in memoria rischia di far chiudere l'app.
    private static let maxBytes = 120_000_000
    private static let chunk = 786_432  // multiplo di 3: ogni blocco base64 è indipendente

    private let webView: WKWebView
    private let onProgress: (Double) -> Void
    private var loading: CheckedContinuation<Void, Error>?

    private init(onProgress: @escaping (Double) -> Void) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()  // separata dai login
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 2, height: 2), configuration: config)
        self.onProgress = onProgress
        super.init()
    }

    /// Scrive in `output` il video convertito (solo la traccia video, senza audio).
    static func transcode(_ input: URL, to output: URL, onProgress: @escaping (Double) -> Void) async throws {
        let worker = VideoTranscoder(onProgress: onProgress)
        worker.attach()
        defer { worker.detach() }
        try await worker.run(input, output)
    }

    private func attach() {
        webView.navigationDelegate = self
        webView.configuration.userContentController.add(self, name: "progress")
        // Una WebView fuori dallo schermo viene rallentata da iOS: la tengo nella finestra, invisibile.
        webView.alpha = 0.02
        webView.isUserInteractionEnabled = false
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        window?.addSubview(webView)
    }

    private func detach() {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "progress")
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    private func run(_ input: URL, _ output: URL) async throws {
        guard let script = Bundle.main.url(forResource: "transcoder", withExtension: "js") else {
            throw TranscodeError(message: "convertitore mancante")
        }
        let js = try String(contentsOf: script, encoding: .utf8)
        let data = try Data(contentsOf: input, options: .mappedIfSafe)
        guard data.count <= Self.maxBytes else { throw TranscodeError(message: "video troppo grande da convertire") }

        // WebCodecs esiste solo nelle pagine sicure: serve un indirizzo https (non viene contattato).
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            loading = cont
            webView.loadHTMLString("<!doctype html><html><body></body></html>",
                                   baseURL: URL(string: "https://tessydl.invalid/"))
        }
        _ = try await call(js + "\nreturn true;")

        var offset = 0
        while offset < data.count {
            let end = min(offset + Self.chunk, data.count)
            _ = try await call("return tessy.push(b);", ["b": data.subdata(in: offset..<end).base64EncodedString()])
            offset = end
        }

        let result = try await call("""
            try {
              return await tessy.convert(p => window.webkit.messageHandlers.progress.postMessage(p));
            } catch (e) { return "errore: " + ((e && e.message) || e); }
            """)
        guard let size = (result as? NSNumber)?.intValue, size > 0 else {
            throw TranscodeError(message: (result as? String) ?? "conversione non riuscita")
        }

        try? FileManager.default.removeItem(at: output)
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
            throw TranscodeError(message: "impossibile scrivere il video convertito")
        }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        offset = 0
        while offset < size {
            let part = try await call("return tessy.read(o, n);", ["o": offset, "n": Self.chunk])
            guard let text = part as? String, let bytes = Data(base64Encoded: text), !bytes.isEmpty else {
                throw TranscodeError(message: "lettura del video convertito non riuscita")
            }
            try handle.write(contentsOf: bytes)
            offset += bytes.count
        }
    }

    private func call(_ body: String, _ args: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: args, in: nil, contentWorld: .page)
    }

    // MARK: - WebKit

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let p = (message.body as? NSNumber)?.doubleValue { onProgress(p) }
    }

    private func finishLoading(_ error: Error?) {
        if let error { loading?.resume(throwing: error) } else { loading?.resume() }
        loading = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishLoading(nil) }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoading(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishLoading(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finishLoading(TranscodeError(message: "memoria insufficiente"))
    }
}
