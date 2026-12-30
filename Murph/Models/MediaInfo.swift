import Foundation

enum MediaKind: String, Codable {
    case video
    case audio
    case image
}

struct MediaFormat: Identifiable, Hashable, Codable {
    let id: String
    let label: String
    let kind: MediaKind
    let fileExtension: String
    let url: URL
    let audioURL: URL?
    let width: Int?
    let height: Int?
    let bitrate: Int?
    let codec: String?
    let isHLS: Bool
    let headers: [String: String]

    init(
        id: String = UUID().uuidString,
        label: String,
        kind: MediaKind,
        fileExtension: String,
        url: URL,
        audioURL: URL? = nil,
        width: Int? = nil,
        height: Int? = nil,
        bitrate: Int? = nil,
        codec: String? = nil,
        isHLS: Bool = false,
        headers: [String: String] = [:]
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.fileExtension = fileExtension
        self.url = url
        self.audioURL = audioURL
        self.width = width
        self.height = height
        self.bitrate = bitrate
        self.codec = codec
        self.isHLS = isHLS
        self.headers = headers
    }

    var resolutionText: String? {
        if let height = height, height > 0 {
            return "\(height)p"
        }
        return nil
    }

    var needsMuxing: Bool {
        audioURL != nil
    }

    var isNativeAppleCodec: Bool {
        let ext = fileExtension.lowercased()
        let c = (codec ?? "").uppercased()
        if c.contains("VP9") || c.contains("VP8") || c.contains("AV1") || c.contains("OPUS") || ext == "webm" || ext == "mkv" {
            return false
        }
        return true
    }
}

struct MediaInfo: Identifiable, Hashable, Codable {
    let id: String
    let sourceURL: URL
    let platform: Platform
    let title: String
    let author: String?
    let thumbnailURL: URL?
    let duration: TimeInterval?
    let formats: [MediaFormat]
    let images: [MediaFormat]

    init(
        id: String = UUID().uuidString,
        sourceURL: URL,
        platform: Platform,
        title: String,
        author: String? = nil,
        thumbnailURL: URL? = nil,
        duration: TimeInterval? = nil,
        formats: [MediaFormat] = [],
        images: [MediaFormat] = []
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.platform = platform
        self.title = title
        self.author = author
        self.thumbnailURL = thumbnailURL
        self.duration = duration
        self.formats = formats
        self.images = images
    }

    var isGalleryOnly: Bool {
        formats.isEmpty && !images.isEmpty
    }

    /// Picks the best H.264/MP4-friendly format or fallback for iPhone SE 2020 quick download.
    func preferredQuickFormat(preferH264: Bool = true) -> MediaFormat? {
        let videos = formats.filter { $0.kind == .video }
        if !videos.isEmpty {
            let sorted = videos.sorted { lhs, rhs in
                let lh = lhs.height ?? 0
                let rh = rhs.height ?? 0
                if preferH264 {
                    let lCompat = lhs.isNativeAppleCodec && !lhs.isHLS
                    let rCompat = rhs.isNativeAppleCodec && !rhs.isHLS
                    if lCompat != rCompat { return lCompat }
                    let lSingle = !lhs.needsMuxing
                    let rSingle = !rhs.needsMuxing
                    if lSingle != rSingle && max(lh, rh) >= 720 { return lSingle }
                }
                if lh != rh { return lh > rh }
                return (lhs.bitrate ?? 0) > (rhs.bitrate ?? 0)
            }
            return sorted.first
        }

        let audios = formats.filter { $0.kind == .audio }
        if !audios.isEmpty {
            return audios.sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }.first
        }

        return images.first
    }
}
