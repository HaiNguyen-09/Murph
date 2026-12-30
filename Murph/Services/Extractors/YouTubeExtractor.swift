import Foundation

/// Full YouTube extractor combining InnerTube profiles (IOS, ANDROID_VR, TV_EMBED, MWEB, WEB)
/// with no-JIT JavaScriptCore `signatureCipher` + `n`-param deciphering (`YouTubeSignatureSolver`).
final class YouTubeExtractor: MediaExtractor {
    let platform: Platform = .youtube

    private struct ClientProfile {
        let name: String
        let version: String
        let userAgent: String
        let osName: String?
        let osVersion: String?
        let extraContext: [String: Any]
    }

    private let profiles: [ClientProfile] = [
        ClientProfile(
            name: "IOS",
            version: "20.10.4",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)",
            osName: "iPhone",
            osVersion: "18.3.2.22D82",
            extraContext: [:]
        ),
        ClientProfile(
            name: "ANDROID_VR",
            version: "1.62.27",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            osName: "Android",
            osVersion: "12L",
            extraContext: [:]
        ),
        ClientProfile(
            name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
            version: "2.0",
            userAgent: ExtractorHTTP.desktopUserAgent,
            osName: nil,
            osVersion: nil,
            extraContext: ["thirdParty": ["embedUrl": "https://www.youtube.com/"]]
        ),
        ClientProfile(
            name: "MWEB",
            version: "2.20260115.01.00",
            userAgent: ExtractorHTTP.defaultUserAgent,
            osName: nil,
            osVersion: nil,
            extraContext: [:]
        ),
        ClientProfile(
            name: "WEB",
            version: "2.20260115.01.00",
            userAgent: ExtractorHTTP.desktopUserAgent,
            osName: nil,
            osVersion: nil,
            extraContext: [:]
        )
    ]

    func extract(url: URL) async throws -> MediaInfo {
        guard let videoID = extractVideoID(from: url) else {
            throw ExtractorError.invalidURL
        }

        // Fetch watch page HTML once lazily only if a ciphered stream appears.
        var cachedWatchHTML: String?
        var cachedPlayerJS: String?

        var bestInfo: MediaInfo?
        var lastError: Error?

        for profile in profiles {
            do {
                if let info = try await fetchInnerTube(
                    videoID: videoID,
                    sourceURL: url,
                    profile: profile,
                    watchHTML: &cachedWatchHTML,
                    playerJS: &cachedPlayerJS
                ) {
                    if bestInfo == nil || info.formats.count > (bestInfo?.formats.count ?? 0) {
                        bestInfo = info
                    }
                    // If we already got both muxed and rich DASH streams, stop early to save requests.
                    if info.formats.count >= 6 {
                        return info
                    }
                }
            } catch {
                lastError = error
            }
        }

        if let bestInfo {
            return bestInfo
        }
        throw lastError ?? ExtractorError.noMediaFound
    }

    private func extractVideoID(from url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        if host.contains("youtu.be") {
            let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return id.isEmpty ? nil : id
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = components.queryItems?.first(where: { $0.name == "v" })?.value,
           !v.isEmpty {
            return v
        }
        let pathParts = url.pathComponents
        if let idx = pathParts.firstIndex(where: { ["shorts", "embed", "live", "v"].contains($0) }),
           idx + 1 < pathParts.count {
            return pathParts[idx + 1]
        }
        return nil
    }

    private func fetchInnerTube(
        videoID: String,
        sourceURL: URL,
        profile: ClientProfile,
        watchHTML: inout String?,
        playerJS: inout String?
    ) async throws -> MediaInfo? {
        guard let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }

        var clientDict: [String: Any] = [
            "clientName": profile.name,
            "clientVersion": profile.version,
            "hl": "en",
            "gl": "US"
        ]
        if let osName = profile.osName { clientDict["osName"] = osName }
        if let osVersion = profile.osVersion { clientDict["osVersion"] = osVersion }

        var contextDict: [String: Any] = ["client": clientDict]
        for (k, v) in profile.extraContext {
            contextDict[k] = v
        }

        let body: [String: Any] = [
            "videoId": videoID,
            "context": contextDict,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]

        let (data, response) = try await ExtractorHTTP.postJSON(
            url: endpoint,
            body: body,
            userAgent: profile.userAgent
        )
        guard (200..<300).contains(response.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let details = json["videoDetails"] as? [String: Any]
        let title = (details?["title"] as? String) ?? "YouTube Video"
        let author = details?["author"] as? String
        let duration = (details?["lengthSeconds"] as? String).flatMap(TimeInterval.init)
        let thumbURL = ((details?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?
            .last?["url"]
            .flatMap { $0 as? String }
            .flatMap(URL.init(string:))

        guard let streaming = json["streamingData"] as? [String: Any] else {
            if let playability = json["playabilityStatus"] as? [String: Any],
               let status = playability["status"] as? String,
               status == "LOGIN_REQUIRED" {
                throw ExtractorError.loginRequired(.youtube)
            }
            return nil
        }

        let needsPlayerJS = hasCipherOrNParam(in: streaming)
        if needsPlayerJS && playerJS == nil {
            if watchHTML == nil,
               let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)"),
               let (htmlData, _) = try? await ExtractorHTTP.get(url: watchURL, userAgent: ExtractorHTTP.desktopUserAgent) {
                watchHTML = String(data: htmlData, encoding: .utf8)
            }
            playerJS = await YouTubeSignatureSolver.shared.fetchPlayerJS(watchHTML: watchHTML)
        }

        let headers = ["User-Agent": profile.userAgent]
        var formats: [MediaFormat] = []

        // Muxed progressive formats
        if let muxed = streaming["formats"] as? [[String: Any]] {
            for item in muxed {
                guard let mediaURL = resolveStreamURL(item: item, playerJS: playerJS) else { continue }
                let mime = (item["mimeType"] as? String) ?? ""
                let ext = mime.contains("mp4") ? "mp4" : "webm"
                let codec = parseCodecName(from: mime)
                let height = item["height"] as? Int
                let label = [height.map { "\($0)p" }, codec, ext.uppercased(), "(Muxed)"].compactMap { $0 }.joined(separator: " ")
                formats.append(MediaFormat(
                    label: label,
                    kind: .video,
                    fileExtension: ext,
                    url: mediaURL,
                    width: item["width"] as? Int,
                    height: height,
                    bitrate: item["bitrate"] as? Int,
                    codec: codec,
                    headers: headers
                ))
            }
        }

        // Adaptive DASH streams (both H.264/MP4 AND VP9/AV1/WebM + M4A/Opus — FFmpeg 9.1.1 muxes all of them!)
        if let adaptive = streaming["adaptiveFormats"] as? [[String: Any]] {
            let bestM4AAudio = adaptive
                .filter { (($0["mimeType"] as? String) ?? "").contains("audio/mp4") }
                .compactMap { item -> (URL, Int)? in
                    guard let u = resolveStreamURL(item: item, playerJS: playerJS) else { return nil }
                    return (u, item["bitrate"] as? Int ?? 0)
                }
                .sorted { $0.1 > $1.1 }
                .first?.0

            let bestOpusAudio = adaptive
                .filter { (($0["mimeType"] as? String) ?? "").contains("audio/webm") }
                .compactMap { item -> (URL, Int)? in
                    guard let u = resolveStreamURL(item: item, playerJS: playerJS) else { return nil }
                    return (u, item["bitrate"] as? Int ?? 0)
                }
                .sorted { $0.1 > $1.1 }
                .first?.0

            let bestAnyAudio = bestM4AAudio ?? bestOpusAudio

            var seenVideoKeys = Set<String>()
            for item in adaptive {
                guard let mediaURL = resolveStreamURL(item: item, playerJS: playerJS) else { continue }
                let mime = (item["mimeType"] as? String) ?? ""
                let codec = parseCodecName(from: mime)
                let height = item["height"] as? Int
                let bitrate = item["bitrate"] as? Int

                if mime.contains("video/") {
                    let ext = mime.contains("mp4") ? "mp4" : "webm"
                    let dedupeKey = "\(height ?? 0)-\(codec ?? ext)-\(ext)"
                    guard !seenVideoKeys.contains(dedupeKey) else { continue }
                    seenVideoKeys.insert(dedupeKey)

                    let pairedAudio = (ext == "mp4") ? (bestM4AAudio ?? bestAnyAudio) : (bestOpusAudio ?? bestAnyAudio)
                    let fps = item["fps"] as? Int
                    let resPart = height.map { fps != nil && fps! > 30 ? "\($0)p\(fps!)" : "\($0)p" }
                    let label = [resPart, codec ?? ext.uppercased(), "(DASH)"].compactMap { $0 }.joined(separator: " ")

                    formats.append(MediaFormat(
                        label: label,
                        kind: .video,
                        fileExtension: ext,
                        url: mediaURL,
                        audioURL: pairedAudio,
                        width: item["width"] as? Int,
                        height: height,
                        bitrate: bitrate,
                        codec: codec,
                        headers: headers
                    ))
                } else if mime.contains("audio/") {
                    let isMP4 = mime.contains("audio/mp4")
                    let kbps = (bitrate ?? 0) / 1000
                    let targetExt = isMP4 ? "m4a" : "mp3"
                    let codecLabel = isMP4 ? "AAC/M4A" : "Opus→MP3"
                    let label = kbps > 0 ? "Audio \(codecLabel) (\(kbps) kbps)" : "Audio \(codecLabel)"
                    formats.append(MediaFormat(
                        label: label,
                        kind: .audio,
                        fileExtension: targetExt,
                        url: mediaURL,
                        bitrate: bitrate,
                        codec: isMP4 ? "AAC" : "OPUS",
                        headers: headers
                    ))
                }
            }
        }

        if let hlsStr = streaming["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: hlsStr) {
            formats.append(MediaFormat(
                label: "Tự động (HLS MP4)",
                kind: .video,
                fileExtension: "mp4",
                url: hlsURL,
                codec: "HLS",
                isHLS: true,
                headers: headers
            ))
        }

        guard !formats.isEmpty else { return nil }
        return MediaInfo(
            sourceURL: sourceURL,
            platform: .youtube,
            title: title,
            author: author,
            thumbnailURL: thumbURL,
            duration: duration,
            formats: formats.sorted {
                if $0.kind != $1.kind { return $0.kind == .video }
                let lh = $0.height ?? 0
                let rh = $1.height ?? 0
                if lh != rh { return lh > rh }
                return ($0.bitrate ?? 0) > ($1.bitrate ?? 0)
            }
        )
    }

    private func hasCipherOrNParam(in streaming: [String: Any]) -> Bool {
        let groups = ["formats", "adaptiveFormats"]
        for key in groups {
            guard let arr = streaming[key] as? [[String: Any]] else { continue }
            for item in arr {
                if item["signatureCipher"] != nil || item["cipher"] != nil { return true }
                if let urlStr = item["url"] as? String, urlStr.contains("&n=") || urlStr.contains("?n=") {
                    return true
                }
            }
        }
        return false
    }

    private func resolveStreamURL(item: [String: Any], playerJS: String?) -> URL? {
        if let rawURLStr = item["url"] as? String, let url = URL(string: rawURLStr) {
            return YouTubeSignatureSolver.shared.unthrottleNParam(in: url, playerJS: playerJS)
        }
        if let cipher = (item["signatureCipher"] as? String) ?? (item["cipher"] as? String) {
            return YouTubeSignatureSolver.shared.resolveCipheredURL(cipherQuery: cipher, playerJS: playerJS)
        }
        return nil
    }

    private func parseCodecName(from mime: String) -> String? {
        let upper = mime.uppercased()
        if upper.contains("AV01") { return "AV1" }
        if upper.contains("VP09") || upper.contains("VP9") { return "VP9" }
        if upper.contains("AVC1") { return "H.264" }
        if upper.contains("HEV1") || upper.contains("HVC1") { return "HEVC" }
        if upper.contains("OPUS") { return "OPUS" }
        if upper.contains("MP4A") { return "AAC" }
        return nil
    }
}
