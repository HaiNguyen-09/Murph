import Foundation

final class InstagramExtractor: MediaExtractor {
    let platform: Platform = .instagram

    func extract(url: URL) async throws -> MediaInfo {
        if let (data, response) = try? await ExtractorHTTP.get(url: url, userAgent: ExtractorHTTP.defaultUserAgent),
           let finalURL = response.url,
           !finalURL.path.contains("/accounts/login"),
           let html = String(data: data, encoding: .utf8),
           let info = parseHTML(html: html, sourceURL: url) {
            return info
        }

        // Headless WKWebView smart polling fallback using optional saved cookies
        let pollJS = """
        (function() {
            if (location.pathname.indexOf('/accounts/login') !== -1) {
                return JSON.stringify({ ready: true, loginRequired: true });
            }
            var videos = Array.from(document.querySelectorAll('video')).map(function(v) { return v.currentSrc || v.src; }).filter(Boolean);
            var ogVideo = (document.querySelector('meta[property="og:video"]') || {}).content || '';
            if (ogVideo) videos.push(ogVideo);
            var imgs = Array.from(document.querySelectorAll('article img')).map(function(i) { return i.src; }).filter(function(s) { return s && s.indexOf('s150x150') === -1; });
            var ogImage = (document.querySelector('meta[property="og:image"]') || {}).content || '';
            if (imgs.length === 0 && ogImage) imgs.push(ogImage);
            if (videos.length > 0 || imgs.length > 0) {
                return JSON.stringify({ ready: true, title: document.title, videos: videos, images: imgs });
            }
            return JSON.stringify({ ready: false });
        })();
        """

        if let raw = try? await WebViewExtractor.shared.loadAndPoll(url: url, pollJavascript: pollJS, mobileUserAgent: true, maxWait: 8.5, pollInterval: 0.45),
           let data = raw.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if (dict["loginRequired"] as? Bool) == true {
                AppLogger.warn("Instagram", "Instagram chuyển hướng sang /accounts/login đối với guest.")
                throw ExtractorError.blockedByPlatform(.instagram, "Instagram ép chuyển hướng đăng nhập.")
            }
            let title = (dict["title"] as? String) ?? "Instagram Media"
            let videos = (dict["videos"] as? [String]) ?? []
            let imgs = (dict["images"] as? [String]) ?? []
            var formats: [MediaFormat] = []
            var images: [MediaFormat] = []

            for v in Set(videos) {
                guard let vURL = URL(string: v) else { continue }
                formats.append(MediaFormat(label: "Video MP4", kind: .video, fileExtension: "mp4", url: vURL))
            }
            for (idx, img) in imgs.enumerated() {
                guard let iURL = URL(string: img) else { continue }
                images.append(MediaFormat(label: "Ảnh \(idx + 1)", kind: .image, fileExtension: "jpg", url: iURL))
            }
            if !formats.isEmpty || !images.isEmpty {
                return MediaInfo(sourceURL: url, platform: .instagram, title: title, formats: formats, images: images)
            }
        }

        AppLogger.error("Instagram", "Không lấy được media ở chế độ guest.")
        throw ExtractorError.blockedByPlatform(.instagram, "Instagram giới hạn truy cập khách cho bài viết này.")
    }

    private func parseHTML(html: String, sourceURL: URL) -> MediaInfo? {
        var formats: [MediaFormat] = []
        var images: [MediaFormat] = []

        if let rawVideo = ExtractorHTTP.firstRegexMatch(in: html, pattern: #""video_url"\s*:\s*"([^"]+)""#) {
            let unescaped = ExtractorHTTP.unescapeJSONString(rawVideo)
            if let vURL = URL(string: unescaped) {
                formats.append(MediaFormat(label: "Video MP4", kind: .video, fileExtension: "mp4", url: vURL))
            }
        }
        if formats.isEmpty,
           let ogVideo = ExtractorHTTP.firstRegexMatch(in: html, pattern: #"<meta[^>]*property="og:video"[^>]*content="([^"]+)""#) {
            let decoded = ExtractorHTTP.decodeHTMLEntities(ogVideo)
            if let vURL = URL(string: decoded) {
                formats.append(MediaFormat(label: "Video MP4", kind: .video, fileExtension: "mp4", url: vURL))
            }
        }

        let displayURLs = ExtractorHTTP.allRegexMatches(in: html, pattern: #""display_url"\s*:\s*"([^"]+)""#)
        for (i, raw) in displayURLs.enumerated() {
            let unescaped = ExtractorHTTP.unescapeJSONString(raw)
            if let imgURL = URL(string: unescaped) {
                images.append(MediaFormat(label: "Ảnh \(i + 1)", kind: .image, fileExtension: "jpg", url: imgURL))
            }
        }
        if images.isEmpty,
           let ogImg = ExtractorHTTP.firstRegexMatch(in: html, pattern: #"<meta[^>]*property="og:image"[^>]*content="([^"]+)""#) {
            let decoded = ExtractorHTTP.decodeHTMLEntities(ogImg)
            if let imgURL = URL(string: decoded) {
                images.append(MediaFormat(label: "Ảnh 1", kind: .image, fileExtension: "jpg", url: imgURL))
            }
        }

        guard !formats.isEmpty || !images.isEmpty else { return nil }
        let title = ExtractorHTTP.firstRegexMatch(in: html, pattern: #"<meta[^>]*property="og:title"[^>]*content="([^"]+)""#)
            .map(ExtractorHTTP.decodeHTMLEntities) ?? "Instagram Media"
        return MediaInfo(
            sourceURL: sourceURL,
            platform: .instagram,
            title: title,
            thumbnailURL: images.first?.url,
            formats: formats,
            images: images
        )
    }
}
