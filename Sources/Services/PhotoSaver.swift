import Foundation
import Photos
import UIKit

enum PhotoSaver {
    struct SaveError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func save(_ file: MediaFile) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw SaveError(message: "Permesso Foto negato: attivalo in Impostazioni › TessyDL › Foto.")
        }
        let url = file.url
        let ext = url.pathExtension.lowercased()

        switch file.kind {
        case .video:
            guard UIVideoAtPathIsCompatibleWithSavedPhotosAlbum(url.path) else {
                throw SaveError(message: "Questo formato video (\(ext)) non è accettato da Foto. Usa Condividi › Salva in File.")
            }
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
        case .image:
            if ["jpg", "jpeg", "png", "heic", "gif"].contains(ext) {
                try await PHPhotoLibrary.shared().performChanges {
                    _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                }
            } else {
                // es. WebP: lo converto in JPEG prima di salvarlo
                guard let image = UIImage(contentsOfFile: url.path),
                      let data = image.jpegData(compressionQuality: 0.95) else {
                    throw SaveError(message: "Impossibile leggere l'immagine.")
                }
                try await PHPhotoLibrary.shared().performChanges {
                    let req = PHAssetCreationRequest.forAsset()
                    req.addResource(with: .photo, data: data, options: nil)
                }
            }
        case .other:
            throw SaveError(message: "Questo file non è una foto né un video.")
        }
    }
}
