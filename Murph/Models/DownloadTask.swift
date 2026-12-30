import Foundation

enum DownloadStatus: Equatable {
    case queued
    case extracting
    case downloading(progress: Double)
    case processing(stage: String)
    case completed(summary: String)
    case failed(message: String)

    var isActive: Bool {
        switch self {
        case .queued, .extracting, .downloading, .processing: true
        case .completed, .failed: false
        }
    }

    var label: String {
        switch self {
        case .queued: "Đang chờ..."
        case .extracting: "Đang phân tích link..."
        case .downloading(let progress):
            "Đang tải \(Int((progress * 100).rounded()))%"
        case .processing(let stage): stage
        case .completed(let summary): summary
        case .failed(let message): message
        }
    }
}

struct DownloadTaskItem: Identifiable {
    let id: UUID
    let sourceURL: URL
    let platform: Platform?
    var title: String
    var thumbnailURL: URL?
    var selectedFormat: MediaFormat?
    var downloadAllImages: Bool
    var status: DownloadStatus
    var createdAt: Date
    var savedAudioFileURL: URL?

    init(
        id: UUID = UUID(),
        sourceURL: URL,
        platform: Platform? = nil,
        title: String? = nil,
        thumbnailURL: URL? = nil,
        selectedFormat: MediaFormat? = nil,
        downloadAllImages: Bool = false,
        status: DownloadStatus = .queued,
        createdAt: Date = Date(),
        savedAudioFileURL: URL? = nil
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.platform = platform ?? Platform.detect(from: sourceURL)
        self.title = title ?? sourceURL.host ?? sourceURL.absoluteString
        self.thumbnailURL = thumbnailURL
        self.selectedFormat = selectedFormat
        self.downloadAllImages = downloadAllImages
        self.status = status
        self.createdAt = createdAt
        self.savedAudioFileURL = savedAudioFileURL
    }
}
