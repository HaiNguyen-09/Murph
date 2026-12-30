import Foundation

final class YouTubeExtractor: MediaExtractor {
    let platform: Platform = .youtube

    private struct ClientProfile {
        let name: String
        let version: String
        let userAgent: String
        let osName: String?
        let osVersion: String?
    }

    private let profiles: [ClientProfile] = [
        ClientProfile(
            name: "IOS",
            version: "20.10.4",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)",
            osName: "iPhone",
            osVersion: "18.3.2.22D82"
        ),
        ClientProfile(
            name: "ANDROID_VR",
            version: "1.62.27",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            osName: "Android",
            osVersion: "12L"
        ),
        ClientProfile(
            name: "WEB",
            version: "2.20260115.01.00",
            userAgent: ExtractorHTTP.desktopUserAgent,
            osName: nil,
            osVersion: nil
        )
    ]

    func extract(url: URL) async throws -> MediaInfo {
        guard let videoID = extractVideoID(from: url) else {
            throw ExtractorError.invalidURL
        }

        var lastError: Error?
        for profile in profiles {
            do {
                if let info = try await fetchInnerTube(videoID: videoID, sourceURL: url, profile: profile) {
                    return info
                }
            } catch {
                lastError = error
            }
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

    private func fetchInnerTube(videoID: String, sourceURL: URL, profile: ClientProfile) async throws -> MediaInfo? {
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

        let body: [String: Any] = [
            "videoId": videoID,
            "context": ["client": clientDict],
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

        let headers = ["User-Agent": profile.userAgent]
        var formats: [MediaFormat] = []

        // Muxed progressive formats
        if let muxed = streaming["formats"] as? [[String: Any]] {
            for item in muxed {
                guard let urlStr = item["url"] as? String,
                      let mediaURL = URL(string: urlStr) else { continue }
                let mime = (item["mimeType"] as? String) ?? ""
                let ext = mime.contains("mp4") ? "mp4" : "webm"
                let height = item["height"] as? Int
                let label = height.map { "\($0)p \(ext.uppercased()) (Muxed)" } ?? ext.uppercased()
                formats.append(MediaFormat(
                    label: label,
                    kind: .video,
                    fileExtension: ext,
                    url: mediaURL,
                    width: item["width"] as? Int,
                    height: height,
                    bitrate: item["bitrate"] as? Int,
                    headers: headers
                ))
            }
        }

        // Adaptive DASH streams (best audio paired with H.264/MP4 video tracks for AVFoundation passthrough)
        if let adaptive = streaming["adaptiveFormats"] as? [[String: Any]] {
            let bestAudioItem = adaptive
                .filter {
                    let mime = ($0["mimeType"] as? String) ?? ""
                    return mime.contains("audio/mp4") && ($0["url"] as? String) != nil
                }
                .sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
                .first
            let bestAudioURL = (bestAudioItem?["url"] as? String).flatMap(URL.init(string:))

            for item in adaptive {
                guard let urlStr = item["url"] as? String,
                      let mediaURL = URL(string: urlStr) else { continue }
                let mime = (item["mimeType"] as? String) ?? ""
                if mime.contains("video/mp4") {
                    let height = item["height"] as? Int
                    let label = height.map { "\($0)p MP4 (DASH)" } ?? "MP4 (DASH)"
                    formats.append(MediaFormat(
                        label: label,
                        kind: .video,
                        fileExtension: "mp4",
                        url: mediaURL,
                        audioURL: bestAudioURL,
                        width: item["width"] as? Int,
                        height: height,
                        bitrate: item["bitrate"] as? Int,
                        headers: headers
                    ))
                } else if mime.contains("audio/mp4") {
                    let kbps = ((item["bitrate"] as? Int) ?? 0) / 1000
                    let label = kbps > 0 ? "Audio M4A (\(kbps) kbps)" : "Audio M4A"
                    formats.append(MediaFormat(
                        label: label,
                        kind: .audio,
                        fileExtension: "m4a",
                        url: mediaURL,
                        bitrate: item["bitrate"] as? Int,
                        headers: headers
                    ))
                }
            }
        }

        // HLS fallback
        if let hlsStr = streaming["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: hlsStr) {
            formats.append(MediaFormat(
                label: "Tự động (HLS MP4)",
                kind: .video,
                fileExtension: "mp4",
                url: hlsURL,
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
            formats: formats
        )
    }
}
