import Foundation

/// Full RedNote / Xiaohongshu extractor modeled after XHS-Downloader,
/// with watermark-free CDN normalization and smart polling WKWebView fallback (zero JIT).
final class RedNoteExtractor: MediaExtractor {
    let platform: Platform = .rednote

    func extract(url: URL) async throws -> MediaInfo {
        let resolvedURL = await ExtractorHTTP.resolveRedirect(url: url)
        let normalizedURL = normalizeRedNoteURL(resolvedURL)

        // 1. Fast HTTP path (tries both mobile & desktop headers + optional saved cookies)
        for ua in [ExtractorHTTP.defaultUserAgent, ExtractorHTTP.desktopUserAgent] {
            if let (data, response) = try? await ExtractorHTTP.get(
                url: normalizedURL,
                userAgent: ua,
                extraHeaders: ["Referer": "https://www.rednote.com/"]
            ),
               let finalURL = response.url,
               !finalURL.path.contains("/login"),
               let html = String(data: data, encoding: .utf8),
               let info = parseInitialState(from: html, sourceURL: normalizedURL) {
                return info
            }
        }

        // 2. Smart polling headless WKWebView fallback (bypasses x-s/x-t signing without JIT)
        let pollJS = """
        (function() {
            try {
                if (location.pathname.indexOf('/login') !== -1) {
                    return JSON.stringify({ ready: true, loginRequired: true });
                }
                if (window.__INITIAL_STATE__ && window.__INITIAL_STATE__.note && window.__INITIAL_STATE__.note.noteDetailMap) {
                    var keys = Object.keys(window.__INITIAL_STATE__.note.noteDetailMap);
                    if (keys.length > 0) {
                        return JSON.stringify({ ready: true, state: window.__INITIAL_STATE__ });
                    }
                }
                var videos = Array.from(document.querySelectorAll('video')).map(function(v) { return v.currentSrc || v.src; }).filter(Boolean);
                var ogVideo = (document.querySelector('meta[property="og:video"]') || {}).content || '';
                if (ogVideo) videos.push(ogVideo);
                var imgs = Array.from(document.querySelectorAll('img[src*="xhscdn.com"], meta[property="og:image"]'))
                    .map(function(el) { return el.content || el.src; })
                    .filter(Boolean);
                if (videos.length > 0 || imgs.length > 0) {
                    return JSON.stringify({ ready: true, title: document.title, videos: videos, images: imgs });
                }
                return JSON.stringify({ ready: false });
            } catch (e) {
                return JSON.stringify({ ready: true, error: String(e) });
            }
        })();
        """

        if let raw = try? await WebViewExtractor.shared.loadAndPoll(
            url: normalizedURL,
            pollJavascript: pollJS,
            mobileUserAgent: true,
            maxWait: 10.0,
            pollInterval: 0.45
        ),
           let data = raw.data(using: .utf8),
           let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if (payload["loginRequired"] as? Bool) == true {
                AppLogger.warn("RedNote", "RedNote chuyển hướng /login đối với truy cập guest.")
                throw ExtractorError.blockedByPlatform(.rednote, "RedNote ép chuyển hướng sang trang đăng nhập.")
            }
            if let stateDict = payload["state"] as? [String: Any],
               let info = buildMediaInfo(fromState: stateDict, sourceURL: normalizedURL) {
                return info
            }

            let videos = (payload["videos"] as? [String]) ?? []
            let imgs = (payload["images"] as? [String]) ?? []
            let title = (payload["title"] as? String) ?? "RedNote Media"
            let headers = ["Referer": "https://www.rednote.com/"]
            var formats: [MediaFormat] = []
            var images: [MediaFormat] = []
            var seen = Set<String>()

            for v in videos {
                let clean = normalizeMediaScheme(v)
                guard !seen.contains(clean), let vURL = URL(string: clean) else { continue }
                seen.insert(clean)
                formats.append(MediaFormat(label: "Video MP4 (Gốc)", kind: .video, fileExtension: "mp4", url: vURL, headers: headers))
            }
            for img in imgs {
                let clean = GalleryEngine.cleanRedNoteImageURL(img)
                guard !clean.contains("avatar"), !clean.contains("icon"), !seen.contains(clean), let iURL = URL(string: clean) else { continue }
                seen.insert(clean)
                images.append(MediaFormat(label: "Ảnh gốc \(images.count + 1)", kind: .image, fileExtension: "jpg", url: iURL, headers: headers))
            }
            if !formats.isEmpty || !images.isEmpty {
                return MediaInfo(sourceURL: normalizedURL, platform: .rednote, title: title, thumbnailURL: images.first?.url, formats: formats, images: images)
            }
        }

        AppLogger.error("RedNote", "Không lấy được media ở chế độ guest (có thể bị chặn chống bot/login wall).")
        throw ExtractorError.blockedByPlatform(.rednote, "Trang yêu cầu phiên truy cập hoặc chặn bot.")
    }

    private func normalizeRedNoteURL(_ url: URL) -> URL {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var kept = URLComponents()
        kept.scheme = "https"
        kept.host = components.host ?? "www.rednote.com"
        kept.path = components.path
        let allowedQuery = components.queryItems?.filter { $0.name == "xsec_token" || $0.name == "xsec_source" }
        kept.queryItems = (allowedQuery?.isEmpty == false) ? allowedQuery : nil
        return kept.url ?? url
    }

    private func parseInitialState(from html: String, sourceURL: URL) -> MediaInfo? {
        guard let jsonStr = ExtractorHTTP.extractJSONObject(after: "window.__INITIAL_STATE__=", in: html)
            ?? ExtractorHTTP.extractJSONObject(after: "window.__INITIAL_STATE__ =", in: html) else {
            return nil
        }
        let sanitized = jsonStr.replacingOccurrences(of: ":undefined", with: ":null")
        guard let data = sanitized.data(using: .utf8),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return buildMediaInfo(fromState: state, sourceURL: sourceURL)
    }

    private func buildMediaInfo(fromState state: [String: Any], sourceURL: URL) -> MediaInfo? {
        guard let noteSection = state["note"] as? [String: Any],
              let detailMap = noteSection["noteDetailMap"] as? [String: Any] else {
            return nil
        }

        let targetNoteID = ExtractorHTTP.firstRegexMatch(in: sourceURL.path, pattern: #"/(?:item|explore)/([a-fA-F0-9]+)"#)
        let rawEntry: [String: Any]?
        if let id = targetNoteID, let entry = detailMap[id] as? [String: Any] {
            rawEntry = entry
        } else {
            rawEntry = detailMap.values.first as? [String: Any]
        }

        guard let note = rawEntry?["note"] as? [String: Any] else { return nil }
        let title = ((note["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? ((note["desc"] as? String)?.prefix(80)).map(String.init)
            ?? "RedNote Post"
        let author = (note["user"] as? [String: Any])?["nickname"] as? String
        let headers = ["Referer": "https://www.rednote.com/", "User-Agent": ExtractorHTTP.defaultUserAgent]

        var formats: [MediaFormat] = []
        var images: [MediaFormat] = []
        var thumbURL: URL?

        if let video = note["video"] as? [String: Any],
           let media = video["media"] as? [String: Any],
           let stream = media["stream"] as? [String: Any] {
            for codecKey in ["h264", "h265", "av1"] {
                guard let variants = stream[codecKey] as? [[String: Any]] else { continue }
                for variant in variants {
                    guard let masterStr = (variant["masterUrl"] as? String)
                        ?? (variant["backupUrls"] as? [String])?.first,
                          let mediaURL = URL(string: normalizeMediaScheme(masterStr)) else { continue }
                    let height = variant["height"] as? Int
                    let width = variant["width"] as? Int
                    let label = height.map { "\($0)p \(codecKey.uppercased())" } ?? codecKey.uppercased()
                    formats.append(MediaFormat(
                        label: label,
                        kind: .video,
                        fileExtension: "mp4",
                        url: mediaURL,
                        width: width,
                        height: height,
                        bitrate: variant["videoBitrate"] as? Int,
                        codec: codecKey.uppercased(),
                        headers: headers
                    ))
                }
            }
        }

        if let imageList = note["imageList"] as? [[String: Any]] {
            var seen = Set<String>()
            for img in imageList {
                let rawURL = (img["urlDefault"] as? String)
                    ?? (img["infoList"] as? [[String: Any]])?.last?["url"] as? String
                    ?? (img["urlPre"] as? String)
                guard let rawURL else { continue }
                let clean = GalleryEngine.cleanRedNoteImageURL(rawURL)
                guard !seen.contains(clean), let imgURL = URL(string: clean) else { continue }
                seen.insert(clean)
                if thumbURL == nil { thumbURL = imgURL }
                images.append(MediaFormat(
                    label: "Ảnh gốc \(images.count + 1)",
                    kind: .image,
                    fileExtension: "jpg",
                    url: imgURL,
                    headers: headers
                ))
            }
        }

        guard !formats.isEmpty || !images.isEmpty else { return nil }
        return MediaInfo(
            sourceURL: sourceURL,
            platform: .rednote,
            title: title,
            author: author,
            thumbnailURL: thumbURL,
            formats: formats,
            images: images
        )
    }

    private func normalizeMediaScheme(_ raw: String) -> String {
        let cleaned = ExtractorHTTP.unescapeJSONString(raw)
        if cleaned.hasPrefix("//") { return "https:\(cleaned)" }
        if cleaned.hasPrefix("http://") { return cleaned.replacingOccurrences(of: "http://", with: "https://") }
        return cleaned
    }
}
