import Foundation

final class ExtractorRouter {
    static let shared = ExtractorRouter()

    private let extractors: [Platform: MediaExtractor] = [
        .youtube: YouTubeExtractor(),
        .tiktok: TikTokExtractor(),
        .x: XExtractor(),
        .rednote: RedNoteExtractor(),
        .soundcloud: SoundCloudExtractor(),
        .instagram: InstagramExtractor(),
        .facebook: FacebookExtractor()
    ]

    private init() {}

    func extract(url: URL) async throws -> MediaInfo {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw ExtractorError.invalidURL
        }

        var targetURL = url
        var platform = Platform.detect(from: targetURL)
        if platform == nil {
            targetURL = await ExtractorHTTP.resolveRedirect(url: url)
            platform = Platform.detect(from: targetURL)
        }

        guard let resolvedPlatform = platform,
              let extractor = extractors[resolvedPlatform] else {
            throw ExtractorError.unsupportedPlatform
        }

        // Optional hot-updatable JS override (runs via no-JIT JavaScriptCore).
        if let (data, _) = try? await ExtractorHTTP.get(url: targetURL),
           let html = String(data: data, encoding: .utf8),
           let overridden = JSExtractorRuntime.shared.runCustomExtractor(for: targetURL, html: html) {
            return overridden
        }

        return try await extractor.extract(url: targetURL)
    }
}
