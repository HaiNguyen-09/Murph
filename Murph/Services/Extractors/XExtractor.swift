import Foundation

final class XExtractor: MediaExtractor {
    let platform: Platform = .x

    func extract(url: URL) async throws -> MediaInfo {
        let resolvedURL = await ExtractorHTTP.resolveRedirect(url: url)
        guard let tweetID = ExtractorHTTP.firstRegexMatch(in: resolvedURL.absoluteString, pattern: #"/status/(\d+)"#) else {
            AppLogger.error("X", "Không tìm thấy tweet ID trong URL: \(resolvedURL.absoluteString)")
            throw ExtractorError.invalidURL
        }

        AppLogger.info("X", "Bắt đầu trích xuất tweet ID \(tweetID)")

        // 1. Syndication API with computed token (same formula used by yt-dlp / react-tweet)
        do {
            if let info = try await fetchSyndication(tweetID: tweetID, sourceURL: resolvedURL) {
                AppLogger.ok("X", "Syndication OK: \(info.formats.count) video, \(info.images.count) ảnh")
                return info
            }
            AppLogger.warn("X", "Syndication không trả về media, thử FxTwitter...")
        } catch {
            AppLogger.warn("X", "Syndication lỗi: \(error.localizedDescription)")
        }

        // 2. FxTwitter JSON API (reliable for videos, GIFs, multi-image posts, zero login required)
        do {
            if let info = try await fetchFxTwitter(tweetID: tweetID, sourceURL: resolvedURL) {
                AppLogger.ok("X", "FxTwitter OK: \(info.formats.count) video, \(info.images.count) ảnh")
                return info
            }
            AppLogger.warn("X", "FxTwitter không trả về media, thử VxTwitter...")
        } catch {
            AppLogger.warn("X", "FxTwitter lỗi: \(error.localizedDescription)")
        }

        // 3. VxTwitter JSON API fallback
        do {
            if let info = try await fetchVxTwitter(tweetID: tweetID, sourceURL: resolvedURL) {
                AppLogger.ok("X", "VxTwitter OK: \(info.formats.count) video, \(info.images.count) ảnh")
                return info
            }
            AppLogger.warn("X", "VxTwitter không trả về media, thử WKWebView...")
        } catch {
            AppLogger.warn("X", "VxTwitter lỗi: \(error.localizedDescription)")
        }

        // 4. Headless WKWebView smart polling fallback (for login-gated / NSFW posts when user has cookies)
        let pollJS = """
        (function() {
            var videos = Array.from(document.querySelectorAll('video')).map(function(v) { return v.currentSrc || v.src; }).filter(Boolean);
            var images = Array.from(document.querySelectorAll('img[src*="pbs.twimg.com/media"]')).map(function(i) { return i.src; });
            if (videos.length > 0 || images.length > 0) {
                return JSON.stringify({ ready: true, title: document.title, videos: videos, images: images });
            }
            return JSON.stringify({ ready: false });
        })();
        """
        if let raw = try? await WebViewExtractor.shared.loadAndPoll(url: resolvedURL, pollJavascript: pollJS, mobileUserAgent: true, maxWait: 8.5, pollInterval: 0.45),
           let data = raw.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let title = (dict["title"] as? String) ?? "X Post \(tweetID)"
            let videos = (dict["videos"] as? [String]) ?? []
            let imgs = (dict["images"] as? [String]) ?? []
            var formats: [MediaFormat] = []
            var images: [MediaFormat] = []
            var seenImgs = Set<String>()

            for v in Set(videos) {
                guard let vURL = URL(string: v) else { continue }
                formats.append(MediaFormat(
                    label: v.contains(".m3u8") ? "Video HLS" : "Video MP4",
                    kind: .video,
                    fileExtension: "mp4",
                    url: vURL,
                    isHLS: v.contains(".m3u8")
                ))
            }
            for img in imgs {
                if let origURL = upgradeImageToOrig(img), !seenImgs.contains(origURL.absoluteString) {
                    seenImgs.insert(origURL.absoluteString)
                    images.append(MediaFormat(
                        label: "Ảnh gốc \(images.count + 1)",
                        kind: .image,
                        fileExtension: "jpg",
                        url: origURL
                    ))
                }
            }
            if !formats.isEmpty || !images.isEmpty {
                AppLogger.ok("X", "WKWebView OK: \(formats.count) video, \(images.count) ảnh")
                return MediaInfo(sourceURL: resolvedURL, platform: .x, title: title, formats: formats, images: images)
            }
        }

        AppLogger.error("X", "Tất cả nguồn (Syndication, FxTwitter, VxTwitter, WKWebView) đều không lấy được media cho tweet \(tweetID).")
        throw ExtractorError.noMediaFound
    }

    /// Computes X syndication token: ((id / 1e15) * pi) in base36, stripping '0' and '.'.
    private func syndicationToken(for tweetID: String) -> String {
        guard let numericID = Double(tweetID) else { return "0" }
        var value = (numericID / 1e15) * Double.pi
        if value <= 0 { return "0" }

        let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        var intPart = UInt64(value)
        var intStr = ""
        if intPart == 0 {
            intStr = "0"
        } else {
            while intPart > 0 {
                intStr.insert(digits[Int(intPart % 36)], at: intStr.startIndex)
                intPart /= 36
            }
        }

        var frac = value - floor(value)
        var fracStr = ""
        for _ in 0..<12 {
            frac *= 36
            let d = Int(frac)
            fracStr.append(digits[d])
            frac -= Double(d)
        }

        return (intStr + fracStr)
            .replacingOccurrences(of: "0", with: "")
            .replacingOccurrences(of: ".", with: "")
    }

    private func fetchSyndication(tweetID: String, sourceURL: URL) async throws -> MediaInfo? {
        let token = syndicationToken(for: tweetID)
        guard let apiURL = URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(tweetID)&lang=en&token=\(token)") else {
            return nil
        }
        let (data, response) = try await ExtractorHTTP.get(url: apiURL, userAgent: ExtractorHTTP.desktopUserAgent)
        AppLogger.info("X", "Syndication HTTP \(response.statusCode) (\(data.count) bytes)")
        guard (200..<300).contains(response.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let text = (json["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (text?.isEmpty == false) ? String(text!.prefix(90)) : "X Post \(tweetID)"
        let author = (json["user"] as? [String: Any])?["name"] as? String

        var formats: [MediaFormat] = []
        var images: [MediaFormat] = []
        var thumbURL: URL?

        if let mediaDetails = json["mediaDetails"] as? [[String: Any]] {
            for media in mediaDetails {
                let type = (media["type"] as? String) ?? ""
                if type == "video" || type == "animated_gif" {
                    if let thumb = media["media_url_https"] as? String {
                        thumbURL = URL(string: thumb)
                    }
                    if let variants = (media["video_info"] as? [String: Any])?["variants"] as? [[String: Any]] {
                        let mp4s = variants
                            .filter { ($0["content_type"] as? String) == "video/mp4" }
                            .sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
                        for variant in mp4s {
                            guard let urlStr = variant["url"] as? String,
                                  let mediaURL = URL(string: urlStr) else { continue }
                            let bitrate = variant["bitrate"] as? Int
                            let kbps = (bitrate ?? 0) / 1000
                            let dims = ExtractorHTTP.firstRegexMatch(in: urlStr, pattern: #"/(\d+x\d+)/"#)
                            let label = [dims, kbps > 0 ? "\(kbps) kbps" : nil].compactMap { $0 }.joined(separator: " • ")
                            formats.append(MediaFormat(
                                label: label.isEmpty ? "MP4" : "MP4 (\(label))",
                                kind: .video,
                                fileExtension: "mp4",
                                url: mediaURL,
                                bitrate: bitrate
                            ))
                        }
                    }
                } else if type == "photo", let urlStr = media["media_url_https"] as? String,
                          let origURL = upgradeImageToOrig(urlStr) {
                    if thumbURL == nil { thumbURL = origURL }
                    images.append(MediaFormat(
                        label: "Ảnh gốc \(images.count + 1)",
                        kind: .image,
                        fileExtension: "jpg",
                        url: origURL
                    ))
                }
            }
        }

        guard !formats.isEmpty || !images.isEmpty else { return nil }
        return MediaInfo(sourceURL: sourceURL, platform: .x, title: title, author: author, thumbnailURL: thumbURL, formats: formats, images: images)
    }

    private func fetchFxTwitter(tweetID: String, sourceURL: URL) async throws -> MediaInfo? {
        guard let apiURL = URL(string: "https://api.fxtwitter.com/status/\(tweetID)") else { return nil }
        let (data, response) = try await ExtractorHTTP.get(url: apiURL, userAgent: "Murph/2.1 (+https://github.com/HaiNguyen-09/Murph)")
        AppLogger.info("X", "FxTwitter HTTP \(response.statusCode) (\(data.count) bytes)")
        guard (200..<300).contains(response.statusCode),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tweet = root["tweet"] as? [String: Any] else {
            return nil
        }

        let text = (tweet["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (text?.isEmpty == false) ? String(text!.prefix(90)) : "X Post \(tweetID)"
        let author = (tweet["author"] as? [String: Any])?["name"] as? String

        var formats: [MediaFormat] = []
        var images: [MediaFormat] = []
        var thumbURL: URL?

        if let media = tweet["media"] as? [String: Any] {
            if let videos = media["videos"] as? [[String: Any]] {
                for (idx, v) in videos.enumerated() {
                    if thumbURL == nil, let t = v["thumbnail_url"] as? String {
                        thumbURL = URL(string: t)
                    }
                    let width = v["width"] as? Int
                    let height = v["height"] as? Int
                    if let variants = v["variants"] as? [[String: Any]], !variants.isEmpty {
                        let mp4s = variants
                            .filter { (($0["content_type"] as? String) ?? "").contains("mp4") }
                            .sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
                        for variant in mp4s {
                            guard let urlStr = variant["url"] as? String,
                                  let mediaURL = URL(string: urlStr) else { continue }
                            let bitrate = variant["bitrate"] as? Int
                            let kbps = (bitrate ?? 0) / 1000
                            let dims = ExtractorHTTP.firstRegexMatch(in: urlStr, pattern: #"/(\d+x\d+)/"#)
                            let label = [videos.count > 1 ? "Video \(idx + 1)" : "MP4", dims, kbps > 0 ? "\(kbps) kbps" : nil].compactMap { $0 }.joined(separator: " • ")
                            formats.append(MediaFormat(
                                label: label,
                                kind: .video,
                                fileExtension: "mp4",
                                url: mediaURL,
                                width: width,
                                height: height,
                                bitrate: bitrate
                            ))
                        }
                    } else if let direct = v["url"] as? String, let mediaURL = URL(string: direct) {
                        formats.append(MediaFormat(
                            label: videos.count > 1 ? "Video \(idx + 1) MP4" : "Video MP4",
                            kind: .video,
                            fileExtension: "mp4",
                            url: mediaURL,
                            width: width,
                            height: height
                        ))
                    }
                }
            }

            if let photos = media["photos"] as? [[String: Any]] {
                for p in photos {
                    guard let rawURL = p["url"] as? String,
                          let origURL = upgradeImageToOrig(rawURL) else { continue }
                    if thumbURL == nil { thumbURL = origURL }
                    images.append(MediaFormat(
                        label: "Ảnh gốc \(images.count + 1)",
                        kind: .image,
                        fileExtension: "jpg",
                        url: origURL
                    ))
                }
            }
        }

        guard !formats.isEmpty || !images.isEmpty else { return nil }
        return MediaInfo(sourceURL: sourceURL, platform: .x, title: title, author: author, thumbnailURL: thumbURL, formats: formats, images: images)
    }

    private func fetchVxTwitter(tweetID: String, sourceURL: URL) async throws -> MediaInfo? {
        guard let apiURL = URL(string: "https://api.vxtwitter.com/Twitter/status/\(tweetID)") else { return nil }
        let (data, response) = try await ExtractorHTTP.get(url: apiURL, userAgent: "Murph/2.1")
        AppLogger.info("X", "VxTwitter HTTP \(response.statusCode) (\(data.count) bytes)")
        guard (200..<300).contains(response.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let text = (json["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (text?.isEmpty == false) ? String(text!.prefix(90)) : "X Post \(tweetID)"
        let author = json["user_name"] as? String

        var formats: [MediaFormat] = []
        var images: [MediaFormat] = []
        var thumbURL: URL?

        if let mediaExtended = json["media_extended"] as? [[String: Any]] {
            for item in mediaExtended {
                let type = (item["type"] as? String) ?? ""
                guard let urlStr = item["url"] as? String else { continue }
                if type == "video" || type == "gif", let mediaURL = URL(string: urlStr) {
                    if thumbURL == nil, let t = item["thumbnail_url"] as? String {
                        thumbURL = URL(string: t)
                    }
                    let size = item["size"] as? [String: Any]
                    formats.append(MediaFormat(
                        label: type == "gif" ? "GIF MP4" : "Video MP4",
                        kind: .video,
                        fileExtension: "mp4",
                        url: mediaURL,
                        width: size?["width"] as? Int,
                        height: size?["height"] as? Int
                    ))
                } else if type == "image", let origURL = upgradeImageToOrig(urlStr) {
                    if thumbURL == nil { thumbURL = origURL }
                    images.append(MediaFormat(
                        label: "Ảnh gốc \(images.count + 1)",
                        kind: .image,
                        fileExtension: "jpg",
                        url: origURL
                    ))
                }
            }
        }

        guard !formats.isEmpty || !images.isEmpty else { return nil }
        return MediaInfo(sourceURL: sourceURL, platform: .x, title: title, author: author, thumbnailURL: thumbURL, formats: formats, images: images)
    }

    private func upgradeImageToOrig(_ raw: String) -> URL? {
        guard var components = URLComponents(string: raw) else { return nil }
        if (components.host ?? "").contains("twimg.com") {
            var items = components.queryItems ?? []
            items.removeAll { $0.name == "name" }
            items.append(URLQueryItem(name: "name", value: "orig"))
            components.queryItems = items
        }
        return components.url
    }
}
