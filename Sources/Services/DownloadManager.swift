import Foundation
import SwiftUI
import UIKit

struct MediaFile: Identifiable, Hashable {
    enum Kind: String { case video, image, other }
    let id = UUID()
    let url: URL
    let kind: Kind
    var saved = false
}

@MainActor
final class DownloadManager: ObservableObject {
    @Published var engineReady = false
    @Published var engineError: String?
    @Published var versions: [String: String] = [:]

    @Published var isWorking = false
    @Published var statusText = ""
    @Published var progress: Double?
    @Published var files: [MediaFile] = []
    @Published var errorText: String?
    @Published var warningText: String?
    @Published var lastSaveMessage: String?

    let fm = FileManager.default

    var documentsDir: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    /// Cartella visibile anche dall'app File (Su iPhone › TessyDL › Download).
    var downloadsDir: URL { documentsDir.appendingPathComponent("Download", isDirectory: true) }
    /// Dati interni (cookie, aggiornamenti dei motori): non visibili in File.
    var supportDir: URL {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tessy", isDirectory: true)
    }
    var cachesDir: URL { fm.urls(for: .cachesDirectory, in: .userDomainMask)[0] }
    var cookiesFile: URL { supportDir.appendingPathComponent("cookies.txt") }

    private var autoSave: Bool { UserDefaults.standard.object(forKey: "autoSave") as? Bool ?? true }

    // MARK: - Avvio

    func boot() async {
        guard !engineReady else { return }
        try? fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        statusText = "Avvio del motore…"

        if let err = await PythonEngine.shared.start() {
            engineError = err
            statusText = ""
            return
        }
        let r = await PythonEngine.shared.call("setup", ["data": supportDir.path, "cache": cachesDir.path])
        if r["ok"] as? Bool == true {
            versions = r["versions"] as? [String: String] ?? [:]
            engineReady = true
            statusText = ""
        } else {
            engineError = r["error"] as? String ?? "Errore sconosciuto"
            statusText = ""
        }
        await CookieExporter.export(to: cookiesFile)
    }

    // MARK: - Download

    func download(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isWorking else { return }
        if !engineReady { await boot() }
        guard engineReady else { return }

        isWorking = true
        errorText = nil
        warningText = nil
        lastSaveMessage = nil
        files = []
        progress = nil
        statusText = "Analizzo il link…"

        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "download") {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
        }

        await CookieExporter.export(to: cookiesFile)

        let poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 350_000_000)
                let s = await PythonEngine.shared.poll("progress")
                guard let self, !Task.isCancelled else { return }
                if let t = s["text"] as? String, !t.isEmpty { self.statusText = t }
                self.progress = s["percent"] as? Double
            }
        }

        let cookies = fm.fileExists(atPath: cookiesFile.path) ? cookiesFile.path : ""
        let r = await PythonEngine.shared.call("download", [
            "url": trimmed,
            "out": downloadsDir.path,
            "cookies": cookies,
        ])
        poller.cancel()
        progress = nil
        defer { isWorking = false }

        if r["ok"] as? Bool == true, let list = r["files"] as? [[String: Any]] {
            var result: [MediaFile] = []
            for item in list {
                guard let path = item["path"] as? String else { continue }
                let kind = MediaFile.Kind(rawValue: item["kind"] as? String ?? "") ?? .other
                var url = URL(fileURLWithPath: path)
                if let audio = item["audio"] as? String, let merged = item["merged"] as? String {
                    statusText = "Unisco audio e video…"
                    let out = URL(fileURLWithPath: merged)
                    do {
                        try await VideoMerger.merge(video: url, audio: URL(fileURLWithPath: audio), output: out)
                        try? fm.removeItem(at: url)
                        try? fm.removeItem(atPath: audio)
                        url = out
                    } catch {
                        warningText = "Non sono riuscito a unire audio e video: \(error.localizedDescription)"
                    }
                }
                result.append(MediaFile(url: url, kind: kind))
            }
            files = result

            if let w = r["warning"] as? String, !w.isEmpty {
                warningText = w
            }
            // Video che iOS non sa aprire: lo dico subito invece di salvare un file inutilizzabile
            var unplayable: [MediaFile] = []
            for f in result where f.kind == .video {
                let ok = await VideoMerger.isPlayable(f.url)
                if !ok { unplayable.append(f) }
            }
            if !unplayable.isEmpty {
                let ext = unplayable[0].url.pathExtension
                warningText = "Il video scaricato è in un formato che iPhone non riesce ad aprire (\(ext)). "
                    + "Prova ad aggiornare i motori in Impostazioni o mandami il link per capire il problema."
                files = result.map { f in
                    var f = f
                    if unplayable.contains(where: { $0.id == f.id }) { f.saved = true }  // non provare a salvarlo
                    return f
                }
            } else if warningText == nil {
                for f in result where f.kind == .video {
                    let audioOK = await VideoMerger.hasAudio(f.url)
                    if !audioOK {
                        warningText = "Questo video è stato scaricato senza audio (il sito non l'ha fornito). "
                            + "Se è di Instagram/TikTok prova ad accedere in Impostazioni e riscaricare."
                        break
                    }
                }
            }
            statusText = files.count == 1 ? "Fatto! 1 file scaricato." : "Fatto! \(files.count) file scaricati."
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if autoSave { await saveAll() }
        } else {
            statusText = ""
            errorText = r["error"] as? String ?? "Errore sconosciuto"
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        }

        if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
    }

    // MARK: - Salvataggio in Foto

    func save(_ file: MediaFile) async {
        do {
            try await PhotoSaver.save(file)
            if let i = files.firstIndex(where: { $0.id == file.id }) { files[i].saved = true }
            lastSaveMessage = "Salvato in Foto ✅"
        } catch {
            lastSaveMessage = error.localizedDescription
        }
    }

    func saveAll() async {
        var ok = 0
        var failures: [String] = []
        for f in files where !f.saved && f.kind != .other {
            do {
                try await PhotoSaver.save(f)
                if let i = files.firstIndex(where: { $0.id == f.id }) { files[i].saved = true }
                ok += 1
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        if failures.isEmpty {
            lastSaveMessage = ok > 0 ? "Salvato in Foto ✅" : nil
        } else {
            lastSaveMessage = (ok > 0 ? "\(ok) salvati. " : "") + (failures.first ?? "")
        }
    }

    /// Elimina il file dall'app (non tocca le copie già salvate in Foto).
    func delete(_ file: MediaFile) {
        try? fm.removeItem(at: file.url)
        let folder = file.url.deletingLastPathComponent()
        if folder.deletingLastPathComponent().standardizedFileURL == downloadsDir.standardizedFileURL,
           (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty ?? false {
            try? fm.removeItem(at: folder)
        }
        withAnimation { files.removeAll { $0.id == file.id } }
        if files.isEmpty {
            statusText = ""
            warningText = nil
            lastSaveMessage = nil
        }
    }

    // MARK: - Manutenzione

    func updateEngines() async -> String {
        let r = await PythonEngine.shared.call("update")
        if r["ok"] as? Bool == true, let up = r["updated"] as? [String: String] {
            let list = up.map { "\($0.key) \($0.value)" }.sorted().joined(separator: ", ")
            return "Scaricati: \(list).\nChiudi e riapri l'app per usarli."
        }
        return r["error"] as? String ?? "Aggiornamento fallito"
    }

    func resetEngines() async -> String {
        _ = await PythonEngine.shared.call("reset_updates")
        return "Ripristinate le versioni incluse. Chiudi e riapri l'app."
    }

    func downloadsSize() -> Int64 {
        guard let en = fm.enumerator(at: downloadsDir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in en {
            total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    func clearDownloads() {
        try? fm.removeItem(at: downloadsDir)
        try? fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        files = []
        statusText = ""
    }
}
