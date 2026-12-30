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
    @State private var connected: Set<String> = []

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
                        accountRow(site)
                    }
                    Button("Esci da tutti gli account", role: .destructive) { confirmLogout = true }
                } header: {
                    Text("Account")
                } footer: {
                    Text("Serve solo per i contenuti che richiedono il login (es. le storie di Instagram). Instagram viene usato senza account: se serve il tuo, l'app te lo chiede ogni volta. Il login resta solo su questo iPhone. Scorri a sinistra su un account collegato per uscire.")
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
            .sheet(item: $loginSite, onDismiss: {
                Task {
                    await CookieExporter.export(to: manager.cookiesFile)
                    await refreshLogins()
                }
            }) { site in
                LoginSheet(site: site, alreadyConnected: connected.contains(site.id)) {
                    Task { await refreshLogins() }
                }
            }
            .confirmationDialog("Uscire da tutti gli account?", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("Esci", role: .destructive) {
                    Task {
                        await CookieExporter.logoutAll(cookiesFile: manager.cookiesFile)
                        await refreshLogins()
                        message = "Disconnesso da tutti gli account."
                    }
                }
            }
            .onAppear(perform: refreshSize)
            .task { await refreshLogins() }
        }
    }

    @ViewBuilder
    private func accountRow(_ site: LoginSite) -> some View {
        let isOn = connected.contains(site.id)
        Button {
            loginSite = site
        } label: {
            HStack {
                Text(isOn ? site.name : "Accedi a \(site.name)")
                    .foregroundStyle(isOn ? Color.primary : Theme.amber)
                Spacer()
                if isOn {
                    Label("Collegato", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                        .labelStyle(.titleAndIcon)
                }
            }
        }
        .swipeActions(edge: .trailing) {
            if isOn {
                Button("Esci", role: .destructive) {
                    Task {
                        await LoginStatus.logout(site: site.id, cookiesFile: manager.cookiesFile)
                        await refreshLogins()
                        message = "Disconnesso da \(site.name)."
                    }
                }
            }
        }
    }

    private func refreshLogins() async {
        let now = await LoginStatus.connectedSites()
        withAnimation { connected = now }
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
    /// Se eri già collegato (es. per cambiare account) non chiudo la pagina da solo.
    var alreadyConnected = false
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var loggedIn = false

    var body: some View {
        NavigationStack {
            WebView(url: site.url, siteID: alreadyConnected ? nil : site.id) {
                guard !loggedIn else { return }
                withAnimation { loggedIn = true }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDone()
                Task {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    dismiss()
                }
            }
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .top) {
                    if loggedIn {
                        Label("Accesso a \(site.name) riuscito", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(Capsule().fill(Color.green))
                            .padding(.top, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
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
    var siteID: String?
    var onLoggedIn: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(siteID: siteID, onLoggedIn: onLoggedIn) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: config)
        view.allowsBackForwardNavigationGestures = true
        config.websiteDataStore.httpCookieStore.add(context.coordinator)
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
    }

    /// Osserva i cookie: appena compare quello di sessione, l'accesso è fatto.
    final class Coordinator: NSObject, WKHTTPCookieStoreObserver {
        let siteID: String?
        let onLoggedIn: (() -> Void)?
        private var fired = false

        init(siteID: String?, onLoggedIn: (() -> Void)?) {
            self.siteID = siteID
            self.onLoggedIn = onLoggedIn
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            guard let siteID, !fired else { return }
            cookieStore.getAllCookies { [weak self] cookies in
                guard let self, !self.fired else { return }
                if cookies.contains(where: { LoginStatus.matches($0, site: siteID) }) {
                    self.fired = true
                    DispatchQueue.main.async { self.onLoggedIn?() }
                }
            }
        }
    }
}
