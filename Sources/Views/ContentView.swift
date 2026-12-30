import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var manager: DownloadManager
    @Environment(\.scenePhase) private var scenePhase

    @State private var link = ""
    @State private var clipboardHasLink = false
    @State private var showSettings = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    inputCard
                    if clipboardHasLink && !manager.isWorking && link.isEmpty {
                        clipboardBanner
                    }
                    statusArea
                    if !manager.files.isEmpty {
                        ResultsView()
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape.fill") }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .alert(
                "Usare il tuo account Instagram?",
                isPresented: Binding(
                    get: { manager.accountRequest != nil },
                    set: { if !$0 { manager.accountRequest = nil } }
                ),
                presenting: manager.accountRequest
            ) { request in
                Button("Usa il mio account") {
                    Task { await manager.download(request, useAccount: true) }
                }
                Button("Annulla", role: .cancel) {}
            } message: { _ in
                Text("Senza account questo contenuto non si scarica. Instagram può limitare gli account usati per scaricare: vale solo per questo download.")
            }
        }
        .task { await manager.boot() }
        .onAppear(perform: checkClipboard)
        .onChange(of: scenePhase) { phase in
            if phase == .active { checkClipboard() }
        }
        .onOpenURL(perform: handleOpenURL)
    }

    // MARK: - Pezzi della schermata

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                Text("Tessy").foregroundStyle(Theme.gradient)
                Text("Downloader")
            }
            .font(.system(size: 32, weight: .bold, design: .rounded))
            Text("Incolla il link di un post, reel o video. Niente pubblicità.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }

    private var inputCard: some View {
        VStack(spacing: 12) {
            TextField("https://www.instagram.com/reel/…", text: $link, axis: .vertical)
                .lineLimit(1...4)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .focused($fieldFocused)
                .padding(14)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.10), lineWidth: 1))
                .overlay(alignment: .trailing) {
                    if !link.isEmpty {
                        Button { link = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .padding(.trailing, 10)
                    }
                }

            HStack(spacing: 12) {
                PasteButton(payloadType: String.self) { strings in
                    guard let s = strings.first else { return }
                    Task { @MainActor in
                        link = s
                        startDownload()
                    }
                }
                .labelStyle(.titleAndIcon)
                .buttonBorderShape(.capsule)
                .tint(Color.white.opacity(0.18))
                .frame(maxWidth: .infinity)

                Button(action: startDownload) {
                    HStack {
                        if manager.isWorking { ProgressView().tint(.black) }
                        Text(manager.isWorking ? "Scarico…" : "Scarica")
                    }
                }
                .buttonStyle(AmberButtonStyle())
                .disabled(manager.isWorking || link.trimmingCharacters(in: .whitespaces).isEmpty)
                .opacity(link.isEmpty ? 0.5 : 1)
            }
        }
        .padding(14)
        .glassCard()
    }

    private var clipboardBanner: some View {
        HStack {
            Image(systemName: "doc.on.clipboard").foregroundStyle(Theme.accent)
            Text("C'è un link negli appunti").font(.subheadline)
            Spacer()
            PasteButton(payloadType: String.self) { strings in
                guard let s = strings.first else { return }
                Task { @MainActor in
                    link = s
                    startDownload()
                }
            }
            .labelStyle(.titleOnly)
            .buttonBorderShape(.capsule)
        }
        .padding(12)
        .glassCard(16)
    }

    @ViewBuilder
    private var statusArea: some View {
        if let err = manager.engineError {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Il motore di download non si è avviato").bold()
                    Text(err).font(.caption).textSelection(.enabled)
                }
            } icon: { Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red) }
        }
        if manager.isWorking || !manager.statusText.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(manager.statusText).font(.subheadline).foregroundStyle(.secondary)
                if manager.isWorking {
                    if let p = manager.progress {
                        ProgressView(value: p).tint(Theme.amber)
                    } else {
                        ProgressView().progressViewStyle(.linear).tint(Theme.amber)
                    }
                }
            }
        }
        if let err = manager.errorText {
            Label {
                Text(err).font(.callout).textSelection(.enabled)
            } icon: { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red) }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        }
        if let warn = manager.warningText {
            Label {
                Text(warn).font(.callout)
            } icon: { Image(systemName: "speaker.slash.fill").foregroundStyle(Theme.amber) }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        }
        if let msg = manager.lastSaveMessage {
            Text(msg).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    // MARK: - Azioni

    private func startDownload() {
        fieldFocused = false
        let text = link
        Task { await manager.download(text) }
    }

    private func checkClipboard() {
        // hasURLs / hasStrings non mostrano l'avviso "incolla da…" di iOS
        let pb = UIPasteboard.general
        clipboardHasLink = pb.hasURLs || pb.hasStrings
    }

    /// tessydl://download?url=<link>  (usato dal Comando rapido nel foglio Condividi)
    private func handleOpenURL(_ url: URL) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let target = comps.queryItems?.first(where: { $0.name == "url" })?.value
            ?? String(url.absoluteString.dropFirst("tessydl://".count))
        guard !target.isEmpty else { return }
        link = target
        startDownload()
    }
}
