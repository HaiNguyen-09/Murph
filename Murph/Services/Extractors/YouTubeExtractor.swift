import Foundation

/// Pure guest YouTube extractor (zero login, zero cookies, zero JIT):
/// 1. Fetches watch page HTML to obtain guest `VISITOR_DATA`, `playerJS`, and `ytInitialPlayerResponse`.
/// 2. Calls InnerTube `/youtubei/v1/player` with `X-Goog-Visitor-Id` across multiple guest clients
///    (`ANDROID_VR`, `IOS`, `ANDROID`, `TVHTML5_SIMPLY_EMBEDDED_PLAYER`, `WEB_EMBEDDED_PLAYER`, `MWEB`, `WEB`).
/// 3. Deciphers `signatureCipher` & `n` throttling tokens via JavaScriptCore interpreter mode.
/// 4. Probes candidate stream URLs with `Range: bytes=0-1` to skip HTTP 403 profiles automatically.
/// 5. Falls back to watch-page `ytInitialPlayerResponse`, then headless guest `WKWebView` embed page.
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
            name: "ANDROID_VR",
            version: "1.62.27",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            osName: "Android",
            osVersion: "12L",
            extraContext: [:]
        ),
        ClientProfile(
            name: "IOS",
            version: "20.10.4",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)",
            osName: "iPhone",
            osVersion: "18.3.2.22D82",
            extraContext: [:]
        ),
        ClientProfile(
            name: "ANDROID",
            version: "20.10.38",
            userAgent: "com.google.android.youtube/20.10.38 (Linux; U; Android 14; en_US; Pixel 8) gzip",
            osName: "Android",
            osVersion: "14",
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
            name: "WEB_EMBEDDED_PLAYER",
            version: "1.20260115.01.00",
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
            AppLogger.error("YouTube", "Không tìm thấy video ID trong URL: \(url.absoluteString)")
            throw ExtractorError.invalidURL
        }

        AppLogger.info("YouTube", "Guest mode — bắt đầu trích xuất video ID \(videoID)")

        // Pre-fetch watch page once to extract guest VISITOR_DATA, playerJS URL, and fallback player JSON.
        var watchHTML: String?
        var visitorData: String?
        if let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)"),
           let (htmlData, resp) = try? await ExtractorHTTP.get(url: watchURL, userAgent: ExtractorHTTP.desktopUserAgent),
           (200..<300).contains(resp.statusCode) {
            watchHTML = String(data: htmlData, encoding: .utf8)
            if let html = watchHTML {
                visitorData = ExtractorHTTP.firstRegexMatch(in: html, pattern: #""VISITOR_DATA"\s*:\s*"([^"]+)""#)
                    ?? ExtractorHTTP.firstRegexMatch(in: html, pattern: #""visitorData"\s*:\s*"([^"]+)""#)
                AppLogger.info("YouTube", "Watch page OK (visitorData: \(visitorData != nil ? "có" : "không"))")
            }
        }

        var playerJS: String? = await YouTubeSignatureSolver.shared.fetchPlayerJS(watchHTML: watchHTML)
        AppLogger.info("YouTube", "playerJS: \(playerJS != nil ? "\(playerJS!.count) chars" : "nil")")

        var fallbackInfo: MediaInfo?

        for profile in profiles {
            do {
                guard let info = try await fetchInnerTube(
                    videoID: videoID,
                    sourceURL: url,
                    profile: profile,
                    visitorData: visitorData,
                    watchHTML: &watchHTML,
                    playerJS: &playerJS
                ) else {
                    continue
                }

                if fallbackInfo == nil {
                    fallbackInfo = info
                }

                if let sample = info.formats.first(where: { !$0.isHLS }) {
                    let probeStatus = await probeStream(sample)
                    AppLogger.info("YouTube", "\(profile.name) probe HTTP \(probeStatus) (\(info.formats.count) formats)")
                    if (200..<300).contains(probeStatus) {
                        AppLogger.ok("YouTube", "Chọn \(profile.name) — '\(info.title)'")
                        return info
                    }
                    AppLogger.warn("YouTube", "\(profile.name) bị HTTP \(probeStatus), thử client khác...")
                } else {
                    AppLogger.ok("YouTube", "Chọn \(profile.name) (HLS)")
                    return info
                }
            } catch {
                AppLogger.warn("YouTube", "\(profile.name) lỗi: \(error.localizedDescription)")
            }
        }

        // Fallback 1: parse embedded ytInitialPlayerResponse directly from watch HTML
        if let html = watchHTML,
           let rawJSON = ExtractorHTTP.extractJSONObject(after: "var ytInitialPlayerResponse = ", in: html)
            ?? ExtractorHTTP.extractJSONObject(after: "ytInitialPlayerResponse = ", in: html),
           let data = rawJSON.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let info = parsePlayerJSON(json, sourceURL: url, profileName: "WATCH_HTML", userAgent: ExtractorHTTP.desktopUserAgent, playerJS: playerJS) {
            if let sample = info.formats.first(where: { !$0.isHLS }) {
                let status = await probeStream(sample)
                AppLogger.info("YouTube", "WATCH_HTML probe HTTP \(status)")
                if (200..<300).contains(status) {
                    AppLogger.ok("YouTube", "Chọn WATCH_HTML — '\(info.title)'")
                    return info
                }
            } else {
                return info
            }
            if fallbackInfo == nil { fallbackInfo = info }
        }

        // Fallback 2: guest WKWebView embed page (non-persistent, zero login)
        if let embedURL = URL(string: "https://www.youtube.com/embed/\(videoID)") {
            let pollJS = """
            (function() {
                try {
                    if (window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.streamingData) {
                        return JSON.stringify({ ready: true, player: window.ytInitialPlayerResponse });
                    }
                    var v = document.querySelector('video');
                    if (v && (v.currentSrc || v.src) && (v.currentSrc || v.src).indexOf('blob:') !== 0) {
                        return JSON.stringify({ ready: true, videoURL: v.currentSrc || v.src, title: document.title });
                    }
                    return JSON.stringify({ ready: false });
                } catch (e) {
                    return JSON.stringify({ ready: true, error: String(e) });
                }
            })();
            """
            if let raw = try? await WebViewExtractor.shared.loadAndPoll(url: embedURL, pollJavascript: pollJS, mobileUserAgent: true, maxWait: 7.0, pollInterval: 0.45),
               let data = raw.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let playerDict = dict["player"] as? [String: Any],
                   let info = parsePlayerJSON(playerDict, sourceURL: url, profileName: "EMBED_WEBVIEW", userAgent: ExtractorHTTP.defaultUserAgent, playerJS: playerJS) {
                    AppLogger.ok("YouTube", "Chọn EMBED_WEBVIEW — '\(info.title)'")
                    return info
                }
                if let vStr = dict["videoURL"] as? String, let vURL = URL(string: vStr) {
                    AppLogger.ok("YouTube", "Chọn EMBED_WEBVIEW direct video")
                    return MediaInfo(
                        sourceURL: url,
                        platform: .youtube,
                        title: (dict["title"] as? String) ?? "YouTube Video",
                        formats: [MediaFormat(label: "Video MP4", kind: .video, fileExtension: "mp4", url: vURL)]
                    )
                }
            }
        }

        if let fallbackInfo {
            AppLogger.warn("YouTube", "Không profile nào trả HTTP 200/206 khi probe; thử tải fallback '\(fallbackInfo.title)'...")
            return fallbackInfo
        }

        AppLogger.error("YouTube", "Tất cả guest client (InnerTube + HTML + WKWebView) đều bị YouTube chặn cho video \(videoID).")
        throw ExtractorError.blockedByPlatform(.youtube, "YouTube chặn truy cập guest (anti-bot/IP hoặc video riêng tư/giới hạn tuổi).")
    }

    private func probeStream(_ format: MediaFormat) async -> Int {
        var req = URLRequest(url: format.url, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        for (k, v) in format.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode ?? -1
        } catch {
            AppLogger.warn("YouTube", "Probe exception: \(error.localizedDescription)")
            return -1
        }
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
        visitorData: String?,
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
        if let visitorData { clientDict["visitorData"] = visitorData }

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

        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        if let visitorData {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        AppLogger.info("YouTube", "InnerTube \(profile.name) HTTP \(http.statusCode)")
        guard (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let streaming = json["streamingData"] as? [String: Any],
           hasCipherOrNParam(in: streaming),
           playerJS == nil {
            if watchHTML == nil,
               let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)"),
               let (htmlData, _) = try? await ExtractorHTTP.get(url: watchURL, userAgent: ExtractorHTTP.desktopUserAgent) {
                watchHTML = String(data: htmlData, encoding: .utf8)
            }
            playerJS = await YouTubeSignatureSolver.shared.fetchPlayerJS(watchHTML: watchHTML)
        }

        return parsePlayerJSON(json, sourceURL: sourceURL, profileName: profile.name, userAgent: profile.userAgent, playerJS: playerJS)
    }

    private func parsePlayerJSON(
        _ json: [String: Any],
        sourceURL: URL,
        profileName: String,
        userAgent: String,
        playerJS: String?
    ) -> MediaInfo? {
        let details = json["videoDetails"] as? [String: Any]
        let title = (details?["title"] as? String) ?? "YouTube Video"
        let author = details?["author"] as? String
        let duration = (details?["lengthSeconds"] as? String).flatMap(TimeInterval.init)
        let thumbURL = ((details?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?
            .last?["url"]
            .flatMap { $0 as? String }
            .flatMap(URL.init(string:))

        guard let streaming = json["streamingData"] as? [String: Any] else {
            if let playability = json["playabilityStatus"] as? [String: Any] {
                let status = (playability["status"] as? String) ?? "UNKNOWN"
                let reason = (playability["reason"] as? String) ?? ""
                AppLogger.warn("YouTube", "\(profileName) playability=\(status) \(reason)")
            }
            return nil
        }

        var headers: [String: String] = [
            "User-Agent": userAgent,
            "Accept": "*/*",
            "Accept-Language": "en-US,en;q=0.9"
        ]
        if profileName.contains("WEB") || profileName.contains("TV") || profileName == "WATCH_HTML" {
            headers["Origin"] = "https://www.youtube.com"
            headers["Referer"] = "https://www.youtube.com/"
        }

        var formats: [MediaFormat] = []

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
        for key in ["formats", "adaptiveFormats"] {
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
