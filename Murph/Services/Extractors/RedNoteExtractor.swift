import Foundation

final class RedNoteExtractor: MediaExtractor {
    let platform: Platform = .rednote

    func extract(url: URL) async throws -> MediaInfo {
        let resolvedURL = await ExtractorHTTP.resolveRedirect(url: url)
        let normalizedURL = normalizeRedNoteURL(resolvedURL)

        // 1. Fast path: HTTP + shared cookies -> parse window.__INITIAL_STATE__
        if let (data, response) = try? await ExtractorHTTP.get(
            url: normalizedURL,
            userAgent: ExtractorHTTP.defaultUserAgent,
            extraHeaders: ["Referer": "https://www.rednote.com/"]
        ),
           let finalURL = response.url,
           !finalURL.path.contains("/login"),
           let html = String(data: data, encoding: .utf8),
           let info = parseInitialState(from: html, sourceURL: normalizedURL) {
            return info
        }

        // 2. Resilient no-JIT path: Headless WKWebView with shared cookies (avoids /login & x-s/x-t signing)
        let js = """
        (function() {
            try {
                if (location.pathname.indexOf('/login') !== -1) {
                    return JSON.stringify({ loginRequired: true });
                }
                if (window.__INITIAL_STATE__) {
                    return JSON.stringify({ state: window.__INITIAL_STATE__ });
                }
                var videos = Array.from(document.querySelectorAll('video')).map(function(v) { return v.currentSrc || v.src; }).filter(Boolean);
                var ogVideo = (document.querySelector('meta[property="og:video"]') || {}).content || '';
                if (ogVideo) videos.push(ogVideo);
                var imgs = Array.from(document.querySelectorAll('meta[property="og:image"]')).map(function(m) { return m.content; }).filter(Boolean);
                return JSON.stringify({ title: document.title, videos: videos, images: imgs });
            } catch (e) {
                return JSON.stringify({ error: String(e) });
            }
        })();
        """

        if let raw = try? await WebViewExtractor.shared.loadAndEvaluate(url: normalizedURL, javascript: js, mobileUserAgent: true, waitAfterLoad: 2.0) as? String,
           let data = raw.data(using: .utf8),
           let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if (payload["loginRequired"] as? Bool) == true {
                throw ExtractorError.loginRequired(.rednote)
            }
            if let stateDict = payload["state"] as? [String: Any],
               let info = buildMediaInfo(fromState: stateDict, sourceURL: normalizedURL) {
                return info
            }
            let videos = (payload["videos"] as? [String]) ?? []
            let imgs = (payload["images"] as? [String]) ?? []
            let title = (payload["title"] as? String) ?? "RedNote Media"
            var formats: [MediaFormat] = []
            var images: [MediaFormat] = []
            let headers = ["Referer": "https://www.rednote.com/"]
            for v in videos {
                guard let vURL = URL(string: normalizeMediaScheme(v)) else { continue }
                formats.append(MediaFormat(label: "Video MP4", kind: .video, fileExtension: "mp4", url: vURL, headers: headers))
            }
            for (i, img) in imgs.enumerated() {
                guard let iURL = URL(string: normalizeMediaScheme(img)) else { continue }
                images.append(MediaFormat(label: "Ảnh \(i + 1)", kind: .image, fileExtension: "jpg", url: iURL, headers: headers))
            }
            if !formats.isEmpty || !images.isEmpty {
                return MediaInfo(sourceURL: normalizedURL, platform: .rednote, title: title, formats: formats, images: images)
            }
        }

        if await CookieStore.shared.hasCookies(for: .rednote) {
            throw ExtractorError.noMediaFound
        } else {
            throw ExtractorError.loginRequired(.rednote)
        }
    }

    /// Preserves note ID and xsec_token across rednote.com / xiaohongshu.com /discovery/item/ and /explore/.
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

        // Video stream extraction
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
                        headers: headers
                    ))
                }
            }
        }

        // Image gallery extraction
        if let imageList = note["imageList"] as? [[String: Any]] {
            for (index, img) in imageList.enumerated() {
                let rawURL = (img["urlDefault"] as? String)
                    ?? (img["urlPre"] as? String)
                    ?? (img["infoList"] as? [[String: Any]])?.last?["url"] as? String
                guard let rawURL, let imgURL = URL(string: normalizeMediaScheme(rawURL)) else { continue }
                if thumbURL == nil { thumbURL = imgURL }
                images.append(MediaFormat(
                    label: "Ảnh \(index + 1)",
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
