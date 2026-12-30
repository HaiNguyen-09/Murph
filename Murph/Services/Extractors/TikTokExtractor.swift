import Foundation

final class TikTokExtractor: MediaExtractor {
    let platform: Platform = .tiktok

    func extract(url: URL) async throws -> MediaInfo {
        let resolvedURL = await ExtractorHTTP.resolveRedirect(url: url)

        if let (data, _) = try? await ExtractorHTTP.get(url: resolvedURL, userAgent: ExtractorHTTP.desktopUserAgent),
           let html = String(data: data, encoding: .utf8),
           let info = parseHTML(html: html, sourceURL: resolvedURL) {
            return info
        }

        // Headless WKWebView smart polling fallback when TikTok blocks raw HTTP
        let pollJS = """
        (function() {
            var el = document.getElementById('__UNIVERSAL_DATA_FOR_REHYDRATION__');
            if (el && el.textContent && el.textContent.length > 100) {
                return JSON.stringify({ ready: true, json: el.textContent });
            }
            var sigi = document.getElementById('SIGI_STATE');
            if (sigi && sigi.textContent && sigi.textContent.length > 100) {
                return JSON.stringify({ ready: true, sigi: sigi.textContent });
            }
            return JSON.stringify({ ready: false });
        })();
        """
        if let raw = try? await WebViewExtractor.shared.loadAndPoll(url: resolvedURL, pollJavascript: pollJS, mobileUserAgent: false, maxWait: 8.0, pollInterval: 0.45),
           let data = raw.data(using: .utf8),
           let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let u = payload["json"] as? String, let info = parseUniversalJSON(jsonString: u, sourceURL: resolvedURL) {
                return info
            }
            if let s = payload["sigi"] as? String, let info = parseSigiJSON(jsonString: s, sourceURL: resolvedURL) {
                return info
            }
        }

        throw ExtractorError.noMediaFound
    }

    private func parseHTML(html: String, sourceURL: URL) -> MediaInfo? {
        if let jsonStr = ExtractorHTTP.firstRegexMatch(
            in: html,
            pattern: #"<script[^>]*id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>(.*?)</script>"#
        ), let info = parseUniversalJSON(jsonString: jsonStr, sourceURL: sourceURL) {
            return info
        }

        if let jsonStr = ExtractorHTTP.firstRegexMatch(
            in: html,
            pattern: #"<script[^>]*id="SIGI_STATE"[^>]*>(.*?)</script>"#
        ), let info = parseSigiJSON(jsonString: jsonStr, sourceURL: sourceURL) {
            return info
        }

        return nil
    }

    private func parseUniversalJSON(jsonString: String, sourceURL: URL) -> MediaInfo? {
        guard let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaultScope = root["__DEFAULT_SCOPE__"] as? [String: Any],
              let detail = defaultScope["webapp.video-detail"] as? [String: Any],
              let itemInfo = detail["itemInfo"] as? [String: Any],
              let itemStruct = itemInfo["itemStruct"] as? [String: Any] else {
            return nil
        }
        return buildMediaInfo(from: itemStruct, sourceURL: sourceURL)
    }

    private func parseSigiJSON(jsonString: String, sourceURL: URL) -> MediaInfo? {
        guard let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let itemModule = root["ItemModule"] as? [String: Any],
              let firstItem = itemModule.values.first as? [String: Any] else {
            return nil
        }
        return buildMediaInfo(from: firstItem, sourceURL: sourceURL)
    }

    private func buildMediaInfo(from item: [String: Any], sourceURL: URL) -> MediaInfo? {
        let desc = (item["desc"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (desc?.isEmpty == false) ? desc! : "TikTok Media"
        let author = (item["author"] as? [String: Any])?["nickname"] as? String
        let headers = ["Referer": "https://www.tiktok.com/", "User-Agent": ExtractorHTTP.desktopUserAgent]

        var formats: [MediaFormat] = []
        var images: [MediaFormat] = []
        var thumbURL: URL?

        if let video = item["video"] as? [String: Any] {
            if let cover = video["cover"] as? String {
                thumbURL = URL(string: cover)
            }
            if let playAddr = video["playAddr"] as? String, let mediaURL = URL(string: playAddr) {
                formats.append(MediaFormat(
                    label: "Video gốc MP4",
                    kind: .video,
                    fileExtension: "mp4",
                    url: mediaURL,
                    width: video["width"] as? Int,
                    height: video["height"] as? Int,
                    headers: headers
                ))
            }
            if let downloadAddr = video["downloadAddr"] as? String,
               let mediaURL = URL(string: downloadAddr),
               formats.isEmpty {
                formats.append(MediaFormat(
                    label: "Video MP4 (Fallback)",
                    kind: .video,
                    fileExtension: "mp4",
                    url: mediaURL,
                    width: video["width"] as? Int,
                    height: video["height"] as? Int,
                    headers: headers
                ))
            }
        }

        if let music = item["music"] as? [String: Any],
           let playURLStr = music["playUrl"] as? String,
           let audioURL = URL(string: playURLStr) {
            formats.append(MediaFormat(
                label: "Nhạc gốc MP3",
                kind: .audio,
                fileExtension: "mp3",
                url: audioURL,
                headers: headers
            ))
        }

        if let imagePost = item["imagePost"] as? [String: Any],
           let imgList = imagePost["images"] as? [[String: Any]] {
            for (index, img) in imgList.enumerated() {
                if let urlList = (img["imageURL"] as? [String: Any])?["urlList"] as? [String],
                   let first = urlList.first,
                   let imgURL = URL(string: first) {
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
        }

        guard !formats.isEmpty || !images.isEmpty else { return nil }
        return MediaInfo(
            sourceURL: sourceURL,
            platform: .tiktok,
            title: title,
            author: author,
            thumbnailURL: thumbURL,
            formats: formats,
            images: images
        )
    }
}
