import Foundation

/// Low-memory sequential gallery downloader inspired by `gallery-dl`,
/// tuned for iPhone SE 2020 (3GB RAM): 1 image at a time, immediate temp cleanup, retry & skip-on-error.
struct GalleryDownloadResult {
    let savedCount: Int
    let failedCount: Int
}

final class GalleryEngine {
    static let shared = GalleryEngine()

    private init() {}

    func downloadGallery(
        images: [MediaFormat],
        downloadFile: (URL, [String: String], String, @escaping @Sendable (Double) -> Void) async throws -> URL,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async -> GalleryDownloadResult {
        let total = images.count
        var saved = 0
        var failed = 0

        for (index, item) in images.enumerated() {
            let baseProgress = Double(index) / Double(max(total, 1))
            var succeeded = false

            for attempt in 1...2 {
                var tempFile: URL?
                defer {
                    if let tempFile {
                        try? FileManager.default.removeItem(at: tempFile)
                    }
                }

                do {
                    onProgress(baseProgress, "Đang tải ảnh \(index + 1)/\(total)...")
                    let fileURL = try await downloadFile(item.url, item.headers, item.fileExtension) { frac in
                        let combined = (Double(index) + frac) / Double(max(total, 1))
                        onProgress(combined, "Đang tải ảnh \(index + 1)/\(total)...")
                    }
                    tempFile = fileURL

                    onProgress(
                        Double(index + 1) / Double(max(total, 1)),
                        "Đang lưu ảnh \(index + 1)/\(total) vào Ảnh..."
                    )
                    try await MediaProcessor.shared.saveImageToPhotos(at: fileURL)
                    succeeded = true
                    saved += 1
                    break
                } catch {
                    if attempt == 2 {
                        failed += 1
                    } else {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                    }
                }
            }

            if !succeeded {
                continue
            }
        }

        return GalleryDownloadResult(savedCount: saved, failedCount: failed)
    }

    /// Removes known watermark/resize suffixes from RedNote/Xiaohongshu CDN image URLs.
    static func cleanRedNoteImageURL(_ raw: String) -> String {
        var cleaned = ExtractorHTTP.unescapeJSONString(raw)
        if cleaned.hasPrefix("//") {
            cleaned = "https:\(cleaned)"
        } else if cleaned.hasPrefix("http://") {
            cleaned = cleaned.replacingOccurrences(of: "http://", with: "https://")
        }
        // Strip image style suffix like `!nd_dft_wlteh_jpg_3`
        if let bangIndex = cleaned.firstIndex(of: "!") {
            cleaned = String(cleaned[..<bangIndex])
        }
        // Strip imageView2 query resizing
        if let qRange = cleaned.range(of: "?imageView2") {
            cleaned = String(cleaned[..<qRange.lowerBound])
        }
        return cleaned
    }

    /// Extracts the first http/https URL from noisy share text (TikTok, RedNote, X, etc.).
    static func extractFirstURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = URL(string: trimmed),
           let scheme = direct.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return direct
        }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return detector.firstMatch(in: trimmed, options: [], range: range)?.url
    }
}
