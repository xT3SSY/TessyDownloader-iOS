import Foundation

/// Ponte verso l'interprete Python incorporato (vedi Bridge/PyBridge.m e python/tessy_engine.py).
final class PythonEngine {
    static let shared = PythonEngine()

    /// Coda seriale per avvio, download e aggiornamenti.
    private let workQueue = DispatchQueue(label: "tessy.python.work", qos: .userInitiated)
    /// Coda separata per leggere l'avanzamento mentre un download è in corso.
    private let pollQueue = DispatchQueue(label: "tessy.python.poll", qos: .utility)

    private var started = false
    private var initError: String?

    var isRunning: Bool { started && initError == nil }

    /// Avvia Python (una volta sola). Ritorna un messaggio d'errore o nil.
    func start() async -> String? {
        await withCheckedContinuation { cont in
            workQueue.async {
                if !self.started {
                    if let err = tessy_py_init() {
                        self.initError = String(cString: err)
                        tessy_py_free(err)
                    }
                    self.started = true
                }
                cont.resume(returning: self.initError)
            }
        }
    }

    func call(_ function: String, _ args: [String: Any] = [:]) async -> [String: Any] {
        let json = Self.encode(args)
        return await withCheckedContinuation { cont in
            workQueue.async { cont.resume(returning: Self.invoke(function, json)) }
        }
    }

    /// Chiamata leggera che non aspetta la fine del download in corso.
    func poll(_ function: String) async -> [String: Any] {
        guard isRunning else { return [:] }
        return await withCheckedContinuation { cont in
            pollQueue.async { cont.resume(returning: Self.invoke(function, "{}")) }
        }
    }

    private static func encode(_ args: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: args),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    private static func invoke(_ function: String, _ json: String) -> [String: Any] {
        guard let ptr = tessy_py_call(function, json) else {
            return ["ok": false, "error": "Nessuna risposta dal motore"]
        }
        defer { tessy_py_free(ptr) }
        let text = String(cString: ptr)
        if let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
            return obj
        }
        return ["ok": false, "error": text]
    }
}
