import Foundation

final class SoundCloudExtractor: MediaExtractor {
    let platform: Platform = .soundcloud
    private static var cachedClientID: String?

    func extract(url: URL) async throws -> MediaInfo {
        let resolvedURL = await ExtractorHTTP.resolveRedirect(url: url)
        let clientID = try await fetchClientID(from: resolvedURL)

        var components = URLComponents(string: "https://api-v2.soundcloud.com/resolve")!
        components.queryItems = [
            URLQueryItem(name: "url", value: resolvedURL.absoluteString),
            URLQueryItem(name: "client_id", value: clientID)
        ]
        guard let resolveURL = components.url else { throw ExtractorError.invalidURL }

        let (data, response) = try await ExtractorHTTP.get(url: resolveURL, userAgent: ExtractorHTTP.desktopUserAgent)
        guard (200..<300).contains(response.statusCode),
              let track = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            Self.cachedClientID = nil
            throw ExtractorError.parseFailed("SoundCloud resolve thất bại.")
        }

        let title = (track["title"] as? String) ?? "SoundCloud Track"
        let author = (track["user"] as? [String: Any])?["username"] as? String
        let duration = (track["duration"] as? Double).map { $0 / 1000.0 }
        let thumbURL = ((track["artwork_url"] as? String)?.replacingOccurrences(of: "-large", with: "-t500x500")).flatMap(URL.init(string:))

        guard let media = track["media"] as? [String: Any],
              let transcodings = media["transcodings"] as? [[String: Any]] else {
            throw ExtractorError.noMediaFound
        }

        var formats: [MediaFormat] = []
        for t in transcodings {
            guard let tURLStr = t["url"] as? String,
                  let formatInfo = t["format"] as? [String: Any],
                  let proto = formatInfo["protocol"] as? String else { continue }
            var streamComp = URLComponents(string: tURLStr)
            var items = streamComp?.queryItems ?? []
            items.append(URLQueryItem(name: "client_id", value: clientID))
            streamComp?.queryItems = items
            guard let streamEndpoint = streamComp?.url else { continue }

            guard let (sData, sResp) = try? await ExtractorHTTP.get(url: streamEndpoint, userAgent: ExtractorHTTP.desktopUserAgent),
                  (200..<300).contains(sResp.statusCode),
                  let sJSON = try? JSONSerialization.jsonObject(with: sData) as? [String: Any],
                  let finalStr = sJSON["url"] as? String,
                  let finalURL = URL(string: finalStr) else { continue }

            let isProgressive = proto == "progressive"
            let label = isProgressive ? "MP3 Trực tiếp (Progressive)" : "Audio HLS (M4A)"
            let ext = isProgressive ? "mp3" : "m4a"
            formats.append(MediaFormat(
                label: label,
                kind: .audio,
                fileExtension: ext,
                url: finalURL,
                bitrate: isProgressive ? 128000 : 160000,
                isHLS: !isProgressive
            ))
        }

        guard !formats.isEmpty else { throw ExtractorError.noMediaFound }
        return MediaInfo(
            sourceURL: resolvedURL,
            platform: .soundcloud,
            title: title,
            author: author,
            thumbnailURL: thumbURL,
            duration: duration,
            formats: formats
        )
    }

    private func fetchClientID(from pageURL: URL) async throws -> String {
        if let cached = Self.cachedClientID { return cached }

        let (data, _) = try await ExtractorHTTP.get(url: pageURL, userAgent: ExtractorHTTP.desktopUserAgent)
        guard let html = String(data: data, encoding: .utf8) else {
            throw ExtractorError.network("Không tải được trang SoundCloud.")
        }

        let scriptURLs = ExtractorHTTP.allRegexMatches(
            in: html,
            pattern: #"src="(https://a-v2\.sndcdn\.com/assets/[^"]+\.js)""#
        ).reversed()

        for scriptStr in scriptURLs.prefix(6) {
            guard let scriptURL = URL(string: scriptStr),
                  let (jsData, _) = try? await ExtractorHTTP.get(url: scriptURL, userAgent: ExtractorHTTP.desktopUserAgent),
                  let js = String(data: jsData, encoding: .utf8),
                  let clientID = ExtractorHTTP.firstRegexMatch(in: js, pattern: #"client_id\s*[:=]\s*["']([a-zA-Z0-9]{20,40})["']"#) else {
                continue
            }
            Self.cachedClientID = clientID
            return clientID
        }

        throw ExtractorError.parseFailed("Không tìm thấy client_id của SoundCloud.")
    }
}
