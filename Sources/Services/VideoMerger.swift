import AVFoundation
import Foundation

/// Unisce video (senza audio) e audio scaricati separatamente in un unico MP4,
/// senza ricodifica (passthrough). Sostituisce ffmpeg, che su iOS non c'è.
enum VideoMerger {
    struct MergeError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// true se iOS riesce a riprodurre il file (contenitore e codec supportati).
    static func isPlayable(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        let playable = (try? await asset.load(.isPlayable)) ?? false
        let video = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        return playable && !video.isEmpty
    }

    static func hasAudio(_ url: URL) async -> Bool {
        let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        return !(tracks ?? []).isEmpty
    }

    static func merge(video: URL, audio: URL, output: URL) async throws {
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        let composition = AVMutableComposition()

        guard let srcVideo = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw MergeError(message: "Traccia video mancante")
        }
        let duration = try await videoAsset.load(.duration)
        let range = CMTimeRange(start: .zero, duration: duration)

        let dstVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        try dstVideo?.insertTimeRange(range, of: srcVideo, at: .zero)
        dstVideo?.preferredTransform = try await srcVideo.load(.preferredTransform)

        if let srcAudio = try await audioAsset.loadTracks(withMediaType: .audio).first {
            let audioDuration = try await audioAsset.load(.duration)
            let audioRange = CMTimeRange(start: .zero, duration: CMTimeMinimum(duration, audioDuration))
            let dstAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            try dstAudio?.insertTimeRange(audioRange, of: srcAudio, at: .zero)
        }

        try? FileManager.default.removeItem(at: output)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw MergeError(message: "Impossibile preparare l'unione audio/video")
        }
        export.outputURL = output
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await export.export()
        if export.status != .completed {
            throw MergeError(message: export.error?.localizedDescription ?? "Unione audio/video fallita")
        }
    }
}
