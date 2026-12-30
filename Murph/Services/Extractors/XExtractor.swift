import Foundation

final class XExtractor: MediaExtractor {
    let platform: Platform = .x

    func extract(url: URL) async throws -> MediaInfo {
        guard let tweetID = ExtractorHTTP.firstRegexMatch(in: url.absoluteString, pattern: #"/status/(\d+)"#) else {
            throw ExtractorError.invalidURL
        }

        // Fast public syndication endpoint
        if let info = try? await fetchSyndication(tweetID: tweetID, sourceURL: url) {
            return info
        }

        // Headless WKWebView smart polling fallback for login-gated / NSFW posts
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
        if let raw = try? await WebViewExtractor.shared.loadAndPoll(url: url, pollJavascript: pollJS, mobileUserAgent: true, maxWait: 8.0, pollInterval: 0.45),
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
                return MediaInfo(sourceURL: url, platform: .x, title: title, formats: formats, images: images)
            }
        }

        throw ExtractorError.noMediaFound
    }

    private func fetchSyndication(tweetID: String, sourceURL: URL) async throws -> MediaInfo? {
        guard let apiURL = URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(tweetID)&lang=en&token=x") else {
            return nil
        }
        let (data, response) = try await ExtractorHTTP.get(url: apiURL, userAgent: ExtractorHTTP.desktopUserAgent)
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
        return MediaInfo(
            sourceURL: sourceURL,
            platform: .x,
            title: title,
            author: author,
            thumbnailURL: thumbURL,
            formats: formats,
            images: images
        )
    }

    private func upgradeImageToOrig(_ raw: String) -> URL? {
        guard var components = URLComponents(string: raw) else { return nil }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "name" }
        items.append(URLQueryItem(name: "name", value: "orig"))
        components.queryItems = items
        return components.url
    }
}
