import ImageIO
import Observation
import UIKit

enum AvatarError: LocalizedError {
    case unreadableImage
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "That file couldn't be read as a picture."
        case .encodingFailed: "The picture couldn't be prepared for saving."
        }
    }
}

/// The owner's profile picture. Kept on this iPhone as a small JPEG next to their other data,
/// encrypted at rest and erased with the account. It is never uploaded anywhere.
@MainActor @Observable
final class AvatarStore {
    nonisolated static let maximumPixels: CGFloat = 512

    private(set) var image: UIImage?

    @ObservationIgnored private let url: URL

    init(directory: URL = LocalStorage.directory) {
        url = directory.appending(path: "avatar.jpg")
        if let data = try? Data(contentsOf: url) { image = UIImage(data: data) }
    }

    /// Shrinks the picture to at most 512 pixels on a side (off the main thread), saves it and shows it.
    func set(imageData: Data) async throws {
        let url = url
        let jpeg = try await Task.detached(priority: .userInitiated) { () throws -> Data in
            guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else { throw AvatarError.unreadableImage }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: AvatarStore.maximumPixels,
            ]
            guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw AvatarError.unreadableImage
            }
            guard let data = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.85) else { throw AvatarError.encodingFailed }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return data
        }.value
        image = UIImage(data: jpeg)
    }

    func remove() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        image = nil
    }

    /// Drops the in-memory picture after the files were erased.
    func erase() throws {
        try remove()
    }
}
