import Foundation
import JavaScriptCore

/// No-JIT JavaScriptCore interpreter runtime for hot-updatable extractor overrides and JS helpers.
final class JSExtractorRuntime {
    static let shared = JSExtractorRuntime()

    private let context: JSContext
    private let cacheFileURL: URL

    var hasCustomScript: Bool {
        FileManager.default.fileExists(atPath: cacheFileURL.path)
    }

    private init() {
        self.context = JSContext(virtualMachine: JSVirtualMachine())!
        let docs = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        self.cacheFileURL = docs.appendingPathComponent("custom_extractors.js")
        loadCachedScript()
    }

    private func loadCachedScript() {
        if let script = try? String(contentsOf: cacheFileURL, encoding: .utf8), !script.isEmpty {
            context.evaluateScript(script)
        }
    }

    func updateScript(from remoteURLString: String) async throws -> Int {
        guard let url = URL(string: remoteURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https" || url.scheme == "http" else {
            throw ExtractorError.invalidURL
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let script = String(data: data, encoding: .utf8), !script.isEmpty else {
            throw ExtractorError.network("Không tải được script extractor.")
        }
        try script.write(to: cacheFileURL, atomically: true, encoding: .utf8)
        context.evaluateScript(script)
        return data.count
    }

    func evaluate(script: String) -> JSValue? {
        context.evaluateScript(script)
    }

    func runCustomExtractor(for url: URL, html: String) -> MediaInfo? {
        guard let fn = context.objectForKeyedSubscript("murphExtract"),
              fn.isObject else {
            return nil
        }
        guard let result = fn.call(withArguments: [url.absoluteString, html]),
              let dict = result.toDictionary() as? [String: Any],
              let title = dict["title"] as? String else {
            return nil
        }
        let platform = Platform.detect(from: url) ?? .rednote
        let rawFormats = (dict["formats"] as? [[String: Any]]) ?? []
        let formats: [MediaFormat] = rawFormats.compactMap { item in
            guard let urlStr = item["url"] as? String,
                  let mediaURL = URL(string: urlStr) else { return nil }
            let kindRaw = (item["kind"] as? String) ?? "video"
            let kind = MediaKind(rawValue: kindRaw) ?? .video
            let ext = (item["ext"] as? String) ?? (kind == .audio ? "m4a" : "mp4")
            let label = (item["label"] as? String) ?? ext.uppercased()
            let audioURL = (item["audioURL"] as? String).flatMap { URL(string: $0) }
            return MediaFormat(
                label: label,
                kind: kind,
                fileExtension: ext,
                url: mediaURL,
                audioURL: audioURL,
                height: item["height"] as? Int,
                bitrate: item["bitrate"] as? Int,
                isHLS: (item["isHLS"] as? Bool) ?? urlStr.contains(".m3u8")
            )
        }
        guard !formats.isEmpty else { return nil }
        return MediaInfo(
            sourceURL: url,
            platform: platform,
            title: title,
            author: dict["author"] as? String,
            thumbnailURL: (dict["thumbnailURL"] as? String).flatMap { URL(string: $0) },
            formats: formats.filter { $0.kind != .image },
            images: formats.filter { $0.kind == .image }
        )
    }

    func clearCachedScript() {
        try? FileManager.default.removeItem(at: cacheFileURL)
    }
}
