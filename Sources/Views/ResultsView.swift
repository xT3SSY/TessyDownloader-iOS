import AVFoundation
import AVKit
import SwiftUI

struct ResultsView: View {
    @EnvironmentObject var manager: DownloadManager
    @State private var preview: MediaFile?

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if manager.files.contains(where: { !$0.saved && $0.kind != .other }) {
                Button {
                    Task { await manager.saveAll() }
                } label: {
                    Label("Salva tutto in Foto", systemImage: "square.and.arrow.down.fill")
                }
                .buttonStyle(AmberButtonStyle())
            }

            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(manager.files) { file in
                    tile(file)
                }
            }
        }
        .sheet(item: $preview) { file in
            PreviewSheet(file: file)
        }
    }

    private func tile(_ file: MediaFile) -> some View {
        ZStack(alignment: .topTrailing) {
            tileBody(file)

            // X rossa: elimina il file solo dall'app (le copie in Foto restano)
            Button {
                manager.delete(file)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .heavy))
                    .foregroundColor(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.red))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                    .shadow(color: .black.opacity(0.45), radius: 6, x: 0, y: 3)
            }
            .buttonStyle(.plain)
            .padding(8)
            .accessibilityLabel("Elimina dall'app")
        }
    }

    private func tileBody(_ file: MediaFile) -> some View {
        VStack(spacing: 0) {
            Button { preview = file } label: {
                ThumbnailView(file: file)
                    .frame(height: 200)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .overlay(alignment: .center) {
                        if file.kind == .video {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 38))
                                .foregroundStyle(.white.opacity(0.9))
                                .shadow(radius: 6)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if file.saved {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.white, .green)
                                .font(.title3)
                                .padding(8)
                        }
                    }
            }
            HStack(spacing: 0) {
                Button {
                    Task { await manager.save(file) }
                } label: {
                    Image(systemName: file.saved ? "checkmark" : "square.and.arrow.down")
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .disabled(file.saved || file.kind == .other)
                Divider().frame(height: 24)
                ShareLink(item: file.url) {
                    Image(systemName: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 40)
                }
            }
            .background(.ultraThinMaterial)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.glassStroke, lineWidth: 1))
    }
}

struct ThumbnailView: View {
    let file: MediaFile
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white.opacity(0.06)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: file.kind == .video ? "film" : "photo").foregroundStyle(.secondary)
            }
        }
        .task(id: file.id) { image = await Self.load(file) }
    }

    static func load(_ file: MediaFile) async -> UIImage? {
        switch file.kind {
        case .image:
            return await Task.detached(priority: .utility) { () -> UIImage? in
                guard let img = UIImage(contentsOfFile: file.url.path) else { return nil }
                return img.preparingThumbnail(of: CGSize(width: 500, height: 500)) ?? img
            }.value
        case .video:
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: file.url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 500, height: 500)
            let cg = try? await gen.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
            return cg.map { UIImage(cgImage: $0) }
        case .other:
            return nil
        }
    }
}

struct PreviewSheet: View {
    let file: MediaFile
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var manager: DownloadManager

    var body: some View {
        NavigationStack {
            Group {
                if file.kind == .video {
                    VideoPlayer(player: AVPlayer(url: file.url))
                } else if let img = UIImage(contentsOfFile: file.url.path) {
                    Image(uiImage: img).resizable().scaledToFit()
                } else {
                    Text(file.url.lastPathComponent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: file.url) { Image(systemName: "square.and.arrow.up") }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        Task { await manager.save(file) }
                    } label: {
                        Label("Salva in Foto", systemImage: "square.and.arrow.down").bold()
                    }
                }
            }
        }
    }
}
