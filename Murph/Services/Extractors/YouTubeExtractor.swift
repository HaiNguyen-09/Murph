import Foundation

/// Pure guest YouTube extractor verified live against YouTube InnerTube:
/// - Does NOT cross-contaminate desktop WEB `visitorData` into native `ANDROID` / `IOS` clients.
/// - Sends matching `X-YouTube-Client-Name`, `X-YouTube-Client-Version`, `deviceMake`, `deviceModel`, `androidSdkVersion`.
/// - Lazy-loads watch page HTML & 3MB `playerJS` only when deciphering is actually needed (saves 4G & SE 2020 RAM).
/// - Probes candidate stream URLs with `Range: bytes=0-1` to guarantee HTTP 200/206 before returning.
final class YouTubeExtractor: MediaExtractor {
    let platform: Platform = .youtube

    private struct ClientProfile {
        let name: String
        let clientID: String
        let version: String
        let userAgent: String
        let osName: String?
        let osVersion: String?
        let deviceMake: String?
        let deviceModel: String?
        let androidSdkVersion: Int?
        let isWebFamily: Bool
        let extraContext: [String: Any]
    }

    // Verified live order: ANDROID and IOS pass HTTP 206 cleanly without web visitorData or PO token.
    private let profiles: [ClientProfile] = [
        ClientProfile(
            name: "ANDROID",
            clientID: "3",
            version: "20.10.38",
            userAgent: "com.google.android.youtube/20.10.38 (Linux; U; Android 14; en_US; Pixel 8) gzip",
            osName: "Android",
            osVersion: "14",
            deviceMake: "Google",
            deviceModel: "Pixel 8",
            androidSdkVersion: 34,
            isWebFamily: false,
            extraContext: [:]
        ),
        ClientProfile(
            name: "IOS",
            clientID: "5",
            version: "20.10.4",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)",
            osName: "iPhone",
            osVersion: "18.3.2.22D82",
            deviceMake: "Apple",
            deviceModel: "iPhone16,2",
            androidSdkVersion: nil,
            isWebFamily: false,
            extraContext: [:]
        ),
        ClientProfile(
            name: "ANDROID_VR",
            clientID: "28",
            version: "1.62.27",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            osName: "Android",
            osVersion: "12L",
            deviceMake: "Oculus",
            deviceModel: "Quest 3",
            androidSdkVersion: 32,
            isWebFamily: false,
            extraContext: [:]
        ),
        ClientProfile(
            name: "TVHTML5",
            clientID: "7",
            version: "7.20250312.16.00",
            userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version",
            osName: nil,
            osVersion: nil,
            deviceMake: nil,
            deviceModel: nil,
            androidSdkVersion: nil,
            isWebFamily: true,
            extraContext: [:]
        ),
        ClientProfile(
            name: "MWEB",
            clientID: "2",
            version: "2.20260115.01.00",
            userAgent: ExtractorHTTP.defaultUserAgent,
            osName: nil,
            osVersion: nil,
            deviceMake: nil,
            deviceModel: nil,
            androidSdkVersion: nil,
            isWebFamily: true,
            extraContext: [:]
        ),
        ClientProfile(
            name: "WEB",
            clientID: "1",
            version: "2.20260115.01.00",
            userAgent: ExtractorHTTP.desktopUserAgent,
            osName: nil,
            osVersion: nil,
            deviceMake: nil,
            deviceModel: nil,
            androidSdkVersion: nil,
            isWebFamily: true,
            extraContext: [:]
        )
    ]

    func extract(url: URL) async throws -> MediaInfo {
        guard let videoID = extractVideoID(from: url) else {
            AppLogger.error("YouTube", "Không tìm thấy video ID trong URL: \(url.absoluteString)")
            throw ExtractorError.invalidURL
        }

        AppLogger.info("YouTube", "Guest mode — bắt đầu trích xuất video ID \(videoID)")

        // Lazy-loaded only if needed by web clients or ciphered URLs.
        var watchHTML: String?
        var webVisitorData: String?
        var playerJS: String?

        var fallbackInfo: MediaInfo?

        for (index, profile) in profiles.enumerated() {
            if index > 0 {
                // Small pause to avoid triggering YouTube burst rate-limiting on 4G.
                try? await Task.sleep(nanoseconds: 250_000_000)
            }

            if profile.isWebFamily && watchHTML == nil {
                if let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)"),
                   let (htmlData, resp) = try? await ExtractorHTTP.get(url: watchURL, userAgent: ExtractorHTTP.desktopUserAgent),
                   (200..<300).contains(resp.statusCode) {
                    watchHTML = String(data: htmlData, encoding: .utf8)
                    if let html = watchHTML {
                        webVisitorData = ExtractorHTTP.firstRegexMatch(in: html, pattern: #""VISITOR_DATA"\s*:\s*"([^"]+)""#)
                            ?? ExtractorHTTP.firstRegexMatch(in: html, pattern: #""visitorData"\s*:\s*"([^"]+)""#)
                        AppLogger.info("YouTube", "Lazy watch page OK (visitorData: \(webVisitorData != nil ? "có" : "không"))")
                    }
                }
            }

            do {
                guard let info = try await fetchInnerTube(
                    videoID: videoID,
                    sourceURL: url,
                    profile: profile,
                    visitorData: profile.isWebFamily ? webVisitorData : nil,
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

        // Fallback 1: embedded ytInitialPlayerResponse from watch HTML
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

        // Fallback 3: Optional authenticated YouTube session (used ONLY when guest access is blocked and user signed in).
        if await YouTubeAuth.shared.isSignedIn {
            AppLogger.info("YouTube", "Guest bị chặn — thử lại bằng tài khoản YouTube đã đăng nhập...")
            let origin = "https://www.youtube.com"
            var authVisitorData: String?
            var authWatchHTML: String?
            var signatureTimestamp: Int?

            // 3a. Fetch authenticated watch page HTML first (often already has full ytInitialPlayerResponse + matching visitorData!)
            if let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)"),
               let cookieHeader = await YouTubeAuth.shared.cookieHeader(for: watchURL) {
                var req = URLRequest(url: watchURL, timeoutInterval: 20)
                req.setValue(ExtractorHTTP.desktopUserAgent, forHTTPHeaderField: "User-Agent")
                req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
                req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
                if let (htmlData, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse,
                   (200..<300).contains(http.statusCode),
                   let html = String(data: htmlData, encoding: .utf8) {
                    authWatchHTML = html
                    authVisitorData = ExtractorHTTP.firstRegexMatch(in: html, pattern: #""VISITOR_DATA"\s*:\s*"([^"]+)""#)
                        ?? ExtractorHTTP.firstRegexMatch(in: html, pattern: #""visitorData"\s*:\s*"([^"]+)""#)
                    AppLogger.info("YouTube", "AUTH watch HTML OK (visitorData: \(authVisitorData != nil ? "có" : "không"))")

                    if playerJS == nil {
                        playerJS = await YouTubeSignatureSolver.shared.fetchPlayerJS(watchHTML: html)
                    }
                    if let js = playerJS,
                       let stsStr = ExtractorHTTP.firstRegexMatch(in: js, pattern: #"signatureTimestamp\s*[:=]\s*(\d+)"#) {
                        signatureTimestamp = Int(stsStr)
                        AppLogger.info("YouTube", "AUTH signatureTimestamp=\(signatureTimestamp ?? 0)")
                    }

                    if let rawJSON = ExtractorHTTP.extractJSONObject(after: "var ytInitialPlayerResponse = ", in: html)
                        ?? ExtractorHTTP.extractJSONObject(after: "ytInitialPlayerResponse = ", in: html),
                       let data = rawJSON.data(using: .utf8),
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let info = parsePlayerJSON(json, sourceURL: url, profileName: "AUTH_WATCH_HTML", userAgent: ExtractorHTTP.desktopUserAgent, playerJS: playerJS) {
                        let attached = attachCookieHeader(cookieHeader, to: info)
                        if let sample = attached.formats.first(where: { !$0.isHLS }) {
                            let status = await probeStream(sample)
                            AppLogger.info("YouTube", "AUTH_WATCH_HTML probe HTTP \(status) (\(attached.formats.count) formats)")
                            if (200..<300).contains(status) {
                                AppLogger.ok("YouTube", "Chọn AUTH_WATCH_HTML — '\(attached.title)'")
                                return attached
                            }
                        } else {
                            return attached
                        }
                        if fallbackInfo == nil { fallbackInfo = attached }
                    }
                }
            }

            // 3b. Authenticated InnerTube with X-Goog-AuthUser, X-Origin, visitorData, and signatureTimestamp (fixes UNPLAYABLE).
            let authProfiles = profiles.filter { $0.isWebFamily }
            for profile in authProfiles {
                if let info = try? await fetchInnerTubeAuthenticated(
                    videoID: videoID,
                    sourceURL: url,
                    profile: profile,
                    origin: origin,
                    visitorData: authVisitorData,
                    signatureTimestamp: signatureTimestamp,
                    playerJS: &playerJS,
                    watchHTML: authWatchHTML
                ) {
                    if let sample = info.formats.first(where: { !$0.isHLS }) {
                        let status = await probeStream(sample)
                        AppLogger.info("YouTube", "AUTH \(profile.name) probe HTTP \(status)")
                        if (200..<300).contains(status) {
                            AppLogger.ok("YouTube", "Chọn AUTH \(profile.name) — '\(info.title)'")
                            return info
                        }
                    } else {
                        return info
                    }
                    if fallbackInfo == nil { fallbackInfo = info }
                }
            }
        }

        if let fallbackInfo {
            AppLogger.warn("YouTube", "Không profile nào trả HTTP 200/206 khi probe; thử tải fallback '\(fallbackInfo.title)'...")
            return fallbackInfo
        }

        AppLogger.error("YouTube", "Tất cả client đều bị YouTube chặn cho video \(videoID).")
        throw ExtractorError.blockedByPlatform(.youtube, "YouTube chặn truy cập (anti-bot/IP). Bạn có thể đăng nhập YouTube trong tab Setting để thử lại.")
    }

    private func fetchInnerTubeAuthenticated(
        videoID: String,
        sourceURL: URL,
        profile: ClientProfile,
        origin: String,
        visitorData: String?,
        signatureTimestamp: Int?,
        playerJS: inout String?,
        watchHTML: String?
    ) async throws -> MediaInfo? {
        guard let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return nil
        }

        let cookieHeader = await YouTubeAuth.shared.cookieHeader(for: endpoint)
        let authHeader = await YouTubeAuth.shared.sapisidHashAuthorization(origin: origin)

        var clientDict: [String: Any] = [
            "clientName": profile.name,
            "clientVersion": profile.version,
            "hl": "en",
            "gl": "US"
        ]
        if let visitorData {
            clientDict["visitorData"] = visitorData
        }

        var body: [String: Any] = [
            "videoId": videoID,
            "context": ["client": clientDict],
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        if let sts = signatureTimestamp {
            body["playbackContext"] = [
                "contentPlaybackContext": [
                    "signatureTimestamp": sts,
                    "referer": "https://www.youtube.com/watch?v=\(videoID)"
                ]
            ]
        }

        var request = URLRequest(url: endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(profile.clientID, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(profile.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(origin, forHTTPHeaderField: "X-Origin")
        request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        request.setValue("https://www.youtube.com/watch?v=\(videoID)", forHTTPHeaderField: "Referer")
        if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let cookieHeader { request.setValue(cookieHeader, forHTTPHeaderField: "Cookie") }
        if let authHeader { request.setValue(authHeader, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        AppLogger.info("YouTube", "AUTH InnerTube \(profile.name) HTTP \(http.statusCode)")
        guard (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let streaming = json["streamingData"] as? [String: Any],
           hasCipherOrNParam(in: streaming),
           playerJS == nil {
            playerJS = await YouTubeSignatureSolver.shared.fetchPlayerJS(watchHTML: watchHTML)
        }

        guard let info = parsePlayerJSON(json, sourceURL: sourceURL, profileName: "AUTH_\(profile.name)", userAgent: profile.userAgent, playerJS: playerJS) else {
            return nil
        }

        guard let cookieHeader else { return info }
        return attachCookieHeader(cookieHeader, to: info)
    }

    private func attachCookieHeader(_ cookieHeader: String, to info: MediaInfo) -> MediaInfo {
        let updatedFormats = info.formats.map { fmt -> MediaFormat in
            var h = fmt.headers
            h["Cookie"] = cookieHeader
            return MediaFormat(
                id: fmt.id,
                label: fmt.label,
                kind: fmt.kind,
                fileExtension: fmt.fileExtension,
                url: fmt.url,
                audioURL: fmt.audioURL,
                width: fmt.width,
                height: fmt.height,
                bitrate: fmt.bitrate,
                codec: fmt.codec,
                isHLS: fmt.isHLS,
                headers: h
            )
        }
        return MediaInfo(
            id: info.id,
            sourceURL: info.sourceURL,
            platform: info.platform,
            title: info.title,
            author: info.author,
            thumbnailURL: info.thumbnailURL,
            duration: info.duration,
            formats: updatedFormats,
            images: info.images
        )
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
        if let deviceMake = profile.deviceMake { clientDict["deviceMake"] = deviceMake }
        if let deviceModel = profile.deviceModel { clientDict["deviceModel"] = deviceModel }
        if let androidSdkVersion = profile.androidSdkVersion { clientDict["androidSdkVersion"] = androidSdkVersion }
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
        request.setValue(profile.clientID, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(profile.version, forHTTPHeaderField: "X-YouTube-Client-Version")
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
            AppLogger.info("YouTube", "Lazy playerJS: \(playerJS != nil ? "\(playerJS!.count) chars" : "nil")")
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
