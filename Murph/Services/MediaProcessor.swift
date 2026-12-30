import Foundation
import AVFoundation
import Photos
import ImageIO
import UniformTypeIdentifiers

enum MediaProcessorError: LocalizedError {
    case photoPermissionDenied
    case exportFailed(String)
    case imageConversionFailed

    var errorDescription: String? {
        switch self {
        case .photoPermissionDenied:
            "Chưa được cấp quyền lưu vào thư viện Ảnh. Hãy bật trong Cài đặt > Murph."
        case .exportFailed(let reason):
            "Không thể xử lý media: \(reason)"
        case .imageConversionFailed:
            "Không thể chuyển đổi định dạng ảnh."
        }
    }
}

final class MediaProcessor {
    static let shared = MediaProcessor()

    private init() {}

    static var tempDirectory: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MurphTemp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var audioDocumentsDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Murph Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func clearTempDirectory() {
        let fm = FileManager.default
        let dir = tempDirectory
        if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
    }

    static func tempDirectorySizeBytes() -> Int64 {
        let fm = FileManager.default
        let dir = tempDirectory
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    static func sanitizedFilename(_ raw: String, fallback: String = "murph_media") -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(cleaned.prefix(80))
        return prefix.isEmpty ? fallback : prefix
    }

    /// Merges separate video and audio files (e.g. YouTube DASH) using AVFoundation passthrough (zero re-encode).
    func muxVideoAndAudio(videoURL: URL, audioURL: URL) async throws -> URL {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)

        let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
        guard let srcVideoTrack = videoTracks.first,
              let dstVideoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw MediaProcessorError.exportFailed("Không tìm thấy luồng video.")
        }
        let videoDuration = try await videoAsset.load(.duration)
        try dstVideoTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: videoDuration),
            of: srcVideoTrack,
            at: .zero
        )
        dstVideoTrack.preferredTransform = try await srcVideoTrack.load(.preferredTransform)

        let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        if let srcAudioTrack = audioTracks.first,
           let dstAudioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioDuration = try await audioAsset.load(.duration)
            let clamped = min(videoDuration, audioDuration)
            try dstAudioTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: clamped),
                of: srcAudioTrack,
                at: .zero
            )
        }

        let outputURL = Self.tempDirectory.appendingPathComponent("mux_\(UUID().uuidString).mp4")
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw MediaProcessorError.exportFailed("Không khởi tạo được AVAssetExportSession.")
        }
        exporter.shouldOptimizeForNetworkUse = true
        try await exporter.export(to: outputURL, as: .mp4)
        return outputURL
    }

    /// Exports an HLS (.m3u8) stream to a local .mp4 or .m4a file using AVFoundation.
    func exportHLS(url: URL, headers: [String: String], audioOnly: Bool) async throws -> URL {
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let asset = AVURLAsset(url: url, options: options)
        let preset = audioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality
        let ext = audioOnly ? "m4a" : "mp4"
        let fileType: AVFileType = audioOnly ? .m4a : .mp4
        let outputURL = Self.tempDirectory.appendingPathComponent("hls_\(UUID().uuidString).\(ext)")

        guard let exporter = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw MediaProcessorError.exportFailed("Không hỗ trợ định dạng HLS này.")
        }
        try await exporter.export(to: outputURL, as: fileType)
        return outputURL
    }

    /// Converts exotic image formats (like WebP) to JPEG if needed before saving to Photos.
    func normalizeImageForPhotos(at fileURL: URL) throws -> URL {
        let ext = fileURL.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "heic", "heif", "gif"].contains(ext) {
            return fileURL
        }
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw MediaProcessorError.imageConversionFailed
        }
        let outURL = Self.tempDirectory.appendingPathComponent("img_\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MediaProcessorError.imageConversionFailed
        }
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw MediaProcessorError.imageConversionFailed
        }
        return outURL
    }

    func ensurePhotosAuthorization() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw MediaProcessorError.photoPermissionDenied
        }
    }

    func saveVideoToPhotos(at fileURL: URL) async throws {
        try await ensurePhotosAuthorization()
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
        }
    }

    func saveImageToPhotos(at fileURL: URL) async throws {
        try await ensurePhotosAuthorization()
        let normalizedURL: URL
        if let imageIOConverted = try? normalizeImageForPhotos(at: fileURL) {
            normalizedURL = imageIOConverted
        } else {
            normalizedURL = try await FFmpegEngine.shared.convertImageToJPEG(inputURL: fileURL)
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: normalizedURL)
        }
        if normalizedURL != fileURL {
            try? FileManager.default.removeItem(at: normalizedURL)
        }
    }

    func saveAudioToFiles(at tempURL: URL, title: String, fileExtension: String) throws -> URL {
        let ext = fileExtension.isEmpty ? "m4a" : fileExtension
        let baseName = Self.sanitizedFilename(title, fallback: "murph_audio")
        var destURL = Self.audioDocumentsDirectory.appendingPathComponent("\(baseName).\(ext)")
        var counter = 2
        while FileManager.default.fileExists(atPath: destURL.path) {
            destURL = Self.audioDocumentsDirectory.appendingPathComponent("\(baseName)_\(counter).\(ext)")
            counter += 1
        }
        try FileManager.default.copyItem(at: tempURL, to: destURL)
        return destURL
    }
}
