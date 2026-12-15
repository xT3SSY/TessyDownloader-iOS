import SwiftUI
import WebKit

struct LoginSite: Identifiable {
    let id: String
    let name: String
    let url: URL
}

private let loginSites: [LoginSite] = [
    LoginSite(id: "instagram", name: "Instagram", url: URL(string: "https://www.instagram.com/accounts/login/")!),
    LoginSite(id: "tiktok", name: "TikTok", url: URL(string: "https://www.tiktok.com/login")!),
    LoginSite(id: "x", name: "X / Twitter", url: URL(string: "https://x.com/i/flow/login")!),
    LoginSite(id: "facebook", name: "Facebook", url: URL(string: "https://m.facebook.com/login")!),
    LoginSite(id: "pinterest", name: "Pinterest", url: URL(string: "https://www.pinterest.com/login/")!),
]

struct SettingsView: View {
    @EnvironmentObject var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @AppStorage("autoSave") private var autoSave = true

    @State private var loginSite: LoginSite?
    @State private var busy = false
    @State private var message: String?
    @State private var confirmLogout = false
    @State private var sizeText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Salva subito in Foto", isOn: $autoSave)
                } footer: {
                    Text("Appena finito il download, foto e video finiscono nel rullino.")
                }

                Section {
                    ForEach(loginSites) { site in
                        Button("Accedi a \(site.name)") { loginSite = site }
                    }
                    Button("Esci da tutti gli account", role: .destructive) { confirmLogout = true }
                } header: {
                    Text("Account")
                } footer: {
                    Text("Serve solo per i contenuti che richiedono il login (es. alcune foto e storie di Instagram). Il login resta solo su questo iPhone.")
                }

                Section {
                    ForEach(manager.versions.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                        LabeledContent(k, value: v)
                    }
                    Button {
                        run { await manager.updateEngines() }
                    } label: {
                        HStack {
                            Text("Aggiorna yt-dlp e gallery-dl")
                            if busy { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(busy || !manager.engineReady)
                    Button("Torna alle versioni incluse") {
                        run { await manager.resetEngines() }
                    }
                    .disabled(busy || !manager.engineReady)
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Motori di download")
                } footer: {
                    Text("Se un sito smette di funzionare, di solito basta aggiornare.")
                }

                Section {
                    LabeledContent("Spazio usato", value: sizeText)
                    Button("Cancella file scaricati", role: .destructive) {
                        manager.clearDownloads()
                        refreshSize()
                    }
                } header: {
                    Text("File")
                } footer: {
                    Text("Trovi i file anche nell'app File › Su iPhone › TessyDL › Download.")
                }

                Section("Dal tasto Condividi") {
                    Text("""
                    Crea un Comando rapido con queste azioni:
                    1. Nelle impostazioni del comando attiva “Mostra nel foglio di condivisione” (input: URL e testo).
                    2. “Codifica URL” → Input comando.
                    3. “Apri URL” → tessydl://download?url=[URL codificato].
                    Poi da Instagram o TikTok: Condividi › il tuo comando.
                    """)
                    .font(.footnote)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Impostazioni")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } }
            }
            .sheet(item: $loginSite) { site in
                LoginSheet(site: site) {
                    Task { await CookieExporter.export(to: manager.cookiesFile) }
                }
            }
            .confirmationDialog("Uscire da tutti gli account?", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("Esci", role: .destructive) {
                    Task {
                        await CookieExporter.logoutAll(cookiesFile: manager.cookiesFile)
                        message = "Disconnesso da tutti gli account."
                    }
                }
            }
            .onAppear(perform: refreshSize)
        }
    }

    private func run(_ work: @escaping () async -> String) {
        busy = true
        message = nil
        Task {
            message = await work()
            busy = false
        }
    }

    private func refreshSize() {
        sizeText = ByteCountFormatter.string(fromByteCount: manager.downloadsSize(), countStyle: .file)
    }
}

struct LoginSheet: View {
    let site: LoginSite
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WebView(url: site.url)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(site.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Fatto") {
                            onDone()
                            dismiss()
                        }
                    }
                }
        }
    }
}

struct WebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = true
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
