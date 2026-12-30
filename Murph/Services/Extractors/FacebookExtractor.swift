import Foundation

final class FacebookExtractor: MediaExtractor {
    let platform: Platform = .facebook

    func extract(url: URL) async throws -> MediaInfo {
        let resolvedURL = await ExtractorHTTP.resolveRedirect(url: url)

        if let (data, _) = try? await ExtractorHTTP.get(url: resolvedURL, userAgent: ExtractorHTTP.desktopUserAgent),
           let html = String(data: data, encoding: .utf8),
           let info = parseHTML(html: html, sourceURL: resolvedURL) {
            return info
        }

        // Headless WKWebView smart polling fallback with optional saved cookies
        let pollJS = """
        (function() {
            var videos = Array.from(document.querySelectorAll('video')).map(function(v) { return v.currentSrc || v.src; }).filter(Boolean);
            var ogVideo = (document.querySelector('meta[property="og:video"]') || {}).content || '';
            if (ogVideo) videos.push(ogVideo);
            var ogImage = (document.querySelector('meta[property="og:image"]') || {}).content || '';
            if (videos.length > 0) {
                return JSON.stringify({ ready: true, title: document.title, videos: videos, image: ogImage });
            }
            return JSON.stringify({ ready: false });
        })();
        """

        if let raw = try? await WebViewExtractor.shared.loadAndPoll(url: resolvedURL, pollJavascript: pollJS, mobileUserAgent: true, maxWait: 8.5, pollInterval: 0.45),
           let data = raw.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let videos = (dict["videos"] as? [String]) ?? []
            let title = (dict["title"] as? String) ?? "Facebook Video"
            let formats = videos.compactMap { str -> MediaFormat? in
                guard let vURL = URL(string: str) else { return nil }
                return MediaFormat(label: "Video MP4", kind: .video, fileExtension: "mp4", url: vURL)
            }
            if !formats.isEmpty {
                let thumb = (dict["image"] as? String).flatMap(URL.init(string:))
                return MediaInfo(sourceURL: resolvedURL, platform: .facebook, title: title, thumbnailURL: thumb, formats: formats)
            }
        }

        throw ExtractorError.noMediaFound
    }

    private func parseHTML(html: String, sourceURL: URL) -> MediaInfo? {
        var formats: [MediaFormat] = []

        let patterns: [(String, String)] = [
            (#""browser_native_hd_url"\s*:\s*"([^"]+)""#, "HD MP4"),
            (#""playable_url_quality_hd"\s*:\s*"([^"]+)""#, "HD MP4"),
            (#""hd_src"\s*:\s*"([^"]+)""#, "HD MP4"),
            (#""browser_native_sd_url"\s*:\s*"([^"]+)""#, "SD MP4"),
            (#""playable_url"\s*:\s*"([^"]+)""#, "SD MP4"),
            (#""sd_src"\s*:\s*"([^"]+)""#, "SD MP4")
        ]

        var seen = Set<String>()
        for (pattern, label) in patterns {
            if let raw = ExtractorHTTP.firstRegexMatch(in: html, pattern: pattern) {
                let cleaned = ExtractorHTTP.unescapeJSONString(raw)
                if !seen.contains(cleaned), let vURL = URL(string: cleaned) {
                    seen.insert(cleaned)
                    formats.append(MediaFormat(
                        label: label,
                        kind: .video,
                        fileExtension: "mp4",
                        url: vURL,
                        height: label.hasPrefix("HD") ? 720 : 480
                    ))
                }
            }
        }

        if formats.isEmpty,
           let ogVideo = ExtractorHTTP.firstRegexMatch(in: html, pattern: #"<meta[^>]*property="og:video"[^>]*content="([^"]+)""#) {
            let decoded = ExtractorHTTP.decodeHTMLEntities(ogVideo)
            if let vURL = URL(string: decoded) {
                formats.append(MediaFormat(label: "Video MP4", kind: .video, fileExtension: "mp4", url: vURL))
            }
        }

        guard !formats.isEmpty else { return nil }
        let title = ExtractorHTTP.firstRegexMatch(in: html, pattern: #"<meta[^>]*property="og:title"[^>]*content="([^"]+)""#)
            .map(ExtractorHTTP.decodeHTMLEntities) ?? "Facebook Video"
        let thumb = ExtractorHTTP.firstRegexMatch(in: html, pattern: #"<meta[^>]*property="og:image"[^>]*content="([^"]+)""#)
            .map(ExtractorHTTP.decodeHTMLEntities)
            .flatMap(URL.init(string:))

        return MediaInfo(
            sourceURL: sourceURL,
            platform: .facebook,
            title: title,
            thumbnailURL: thumb,
            formats: formats
        )
    }
}
