import Foundation
import UIKit
import ffmpegkit

enum FFmpegEngineError: LocalizedError {
    case failed(String)
    case cancelledForMemory
    case insufficientDiskSpace

    var errorDescription: String? {
        switch self {
        case .failed(let detail):
            "FFmpeg lỗi: \(detail)"
        case .cancelledForMemory:
            "Đã tạm dừng FFmpeg để tránh tràn RAM trên iPhone."
        case .insufficientDiskSpace:
            "Bộ nhớ trống trên máy không đủ để xử lý video."
        }
    }
}

/// Strictly resource-limited FFmpeg 9.1.1 engine tailored for iPhone SE 2020 (A13, 3GB RAM, No JIT).
/// - Serial queue (never runs 2 FFmpeg jobs at once)
/// - Low QoS (`.utility`)
/// - Thread cap (`-threads 1` by default, max `2`)
/// - Remux (`-c copy`) first; hardware `h264_videotoolbox` when transcoding is required
/// - Auto-cancels on iOS memory warnings
final class FFmpegEngine {
    static let shared = FFmpegEngine()

    private let queue = DispatchQueue(label: "com.hainguyen.murph.ffmpeg", qos: .utility)
    private var memoryObserver: NSObjectProtocol?
    private var activeSessionCancelledForMemory = false

    private init() {
        // Keep logs quiet to avoid memory churn during long muxes (LevelAVLogError = 16).
        FFmpegKitConfig.setLogLevel(16)

        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.activeSessionCancelledForMemory = true
            FFmpegKit.cancel()
            MediaProcessor.clearTempDirectory()
        }
    }

    deinit {
        if let memoryObserver {
            NotificationCenter.default.removeObserver(memoryObserver)
        }
    }

    private var threadCount: String {
        let count = AppSettings.shared.ffmpegThreads
        return String(max(1, min(count, 2)))
    }

    private func ensureDiskSpace(minBytes: Int64 = 120 * 1024 * 1024) throws {
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSTemporaryDirectory())
        if let free = attrs?[.systemFreeSize] as? Int64, free < minBytes {
            throw FFmpegEngineError.insufficientDiskSpace
        }
    }

    private func run(arguments: [String]) async throws {
        try ensureDiskSpace()
        activeSessionCancelledForMemory = false

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: FFmpegEngineError.failed("Engine đã giải phóng."))
                    return
                }
                let session = FFmpegKit.execute(withArguments: arguments)
                let rc = session?.getReturnCode()

                if self.activeSessionCancelledForMemory {
                    self.activeSessionCancelledForMemory = false
                    continuation.resume(throwing: FFmpegEngineError.cancelledForMemory)
                    return
                }

                if ReturnCode.isSuccess(rc) {
                    AppLogger.ok("FFmpeg", "Hoàn tất lệnh (-threads \(self.threadCount))")
                    continuation.resume()
                } else {
                    let logs = (session?.getAllLogsAsString() ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let tail = String(logs.suffix(220))
                    AppLogger.error("FFmpeg", tail.isEmpty ? "Mã lỗi \(rc?.getValue() ?? -1)" : tail)
                    continuation.resume(throwing: FFmpegEngineError.failed(tail.isEmpty ? "Mã lỗi \(rc?.getValue() ?? -1)" : tail))
                }
            }
        }
    }

    /// Merges separate video and audio files (MP4/WebM/MKV/VP9/AV1/Opus/M4A).
    /// Tries fast zero-CPU stream copy first; falls back to hardware VideoToolbox H.264 + AAC for Photos compatibility.
    func muxVideoAndAudio(videoURL: URL, audioURL: URL, forceCompatibleMP4: Bool) async throws -> URL {
        let outputURL = MediaProcessor.tempDirectory.appendingPathComponent("ffmux_\(UUID().uuidString).mp4")

        // 1. Try lossless stream copy first (fastest, almost zero CPU/RAM).
        let copyArgs = [
            "-y",
            "-threads", threadCount,
            "-i", videoURL.path,
            "-i", audioURL.path,
            "-map", "0:v:0",
            "-map", "1:a:0",
            "-c", "copy",
            "-movflags", "+faststart",
            outputURL.path
        ]
        if (try? await run(arguments: copyArgs)) != nil {
            if !forceCompatibleMP4 {
                return outputURL
            }
            // Check if the copied container actually plays natively in Photos (H.264/HEVC).
            let videoExt = videoURL.pathExtension.lowercased()
            if videoExt == "mp4" {
                return outputURL
            }
            try? FileManager.default.removeItem(at: outputURL)
        }

        // 2. Transcode via Apple hardware VideoToolbox (cool & fast on A13) + AAC.
        let vtArgs = [
            "-y",
            "-threads", threadCount,
            "-i", videoURL.path,
            "-i", audioURL.path,
            "-map", "0:v:0",
            "-map", "1:a:0",
            "-c:v", "h264_videotoolbox",
            "-q:v", "65",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "192k",
            "-movflags", "+faststart",
            outputURL.path
        ]
        if (try? await run(arguments: vtArgs)) != nil {
            return outputURL
        }
        try? FileManager.default.removeItem(at: outputURL)

        // 3. Final safe software fallback (limited threads + ultrafast preset).
        let swArgs = [
            "-y",
            "-threads", threadCount,
            "-i", videoURL.path,
            "-i", audioURL.path,
            "-map", "0:v:0",
            "-map", "1:a:0",
            "-c:v", "libx264",
            "-preset", "ultrafast",
            "-crf", "23",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "160k",
            "-movflags", "+faststart",
            outputURL.path
        ]
        try await run(arguments: swArgs)
        return outputURL
    }

    /// Converts an exotic container (WebM/MKV/VP9/AV1) into Photos-compatible MP4 using hardware VideoToolbox.
    func transcodeVideoToMP4(inputURL: URL) async throws -> URL {
        let outputURL = MediaProcessor.tempDirectory.appendingPathComponent("ffmp4_\(UUID().uuidString).mp4")

        let copyArgs = [
            "-y",
            "-threads", threadCount,
            "-i", inputURL.path,
            "-c", "copy",
            "-movflags", "+faststart",
            outputURL.path
        ]
        if inputURL.pathExtension.lowercased() == "mp4",
           (try? await run(arguments: copyArgs)) != nil {
            return outputURL
        }

        let vtArgs = [
            "-y",
            "-threads", threadCount,
            "-i", inputURL.path,
            "-c:v", "h264_videotoolbox",
            "-q:v", "65",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "192k",
            "-movflags", "+faststart",
            outputURL.path
        ]
        if (try? await run(arguments: vtArgs)) != nil {
            return outputURL
        }
        try? FileManager.default.removeItem(at: outputURL)

        let swArgs = [
            "-y",
            "-threads", threadCount,
            "-i", inputURL.path,
            "-c:v", "libx264",
            "-preset", "ultrafast",
            "-crf", "23",
            "-pix_fmt", "yuv420p",
            "-c:a", "aac",
            "-b:a", "160k",
            "-movflags", "+faststart",
            outputURL.path
        ]
        try await run(arguments: swArgs)
        return outputURL
    }

    /// Converts audio (Opus/WebM/M4A/HLS) to MP3 or M4A and embeds title/artist metadata + optional cover art.
    func finalizeAudio(
        inputURL: URL,
        coverImageURL: URL?,
        title: String,
        artist: String?,
        targetExtension: String
    ) async throws -> URL {
        let ext = targetExtension.lowercased() == "mp3" ? "mp3" : "m4a"
        let outputURL = MediaProcessor.tempDirectory.appendingPathComponent("ffaud_\(UUID().uuidString).\(ext)")

        var args: [String] = [
            "-y",
            "-threads", threadCount,
            "-i", inputURL.path
        ]
        if let coverImageURL {
            args += ["-i", coverImageURL.path]
        }

        if ext == "mp3" {
            args += ["-map", "0:a:0"]
            if coverImageURL != nil {
                args += ["-map", "1:0", "-c:v", "mjpeg", "-disposition:v:0", "attached_pic"]
            }
            if inputURL.pathExtension.lowercased() == "mp3" {
                args += ["-c:a", "copy"]
            } else {
                args += ["-c:a", "libmp3lame", "-q:a", "2"]
            }
            args += ["-id3v2_version", "3"]
        } else {
            args += ["-map", "0:a:0"]
            if coverImageURL != nil {
                args += ["-map", "1:0", "-c:v", "mjpeg", "-disposition:v:0", "attached_pic"]
            }
            if ["m4a", "mp4", "aac"].contains(inputURL.pathExtension.lowercased()) {
                args += ["-c:a", "copy"]
            } else {
                args += ["-c:a", "aac", "-b:a", "192k"]
            }
        }

        args += ["-metadata", "title=\(title)"]
        if let artist, !artist.isEmpty {
            args += ["-metadata", "artist=\(artist)"]
        }
        args.append(outputURL.path)

        try await run(arguments: args)
        return outputURL
    }

    /// Fallback image decoder/converter using FFmpeg when ImageIO cannot handle an exotic format (e.g., animated/lossless WebP or AVIF).
    func convertImageToJPEG(inputURL: URL) async throws -> URL {
        let outputURL = MediaProcessor.tempDirectory.appendingPathComponent("ffimg_\(UUID().uuidString).jpg")
        let args = [
            "-y",
            "-threads", "1",
            "-i", inputURL.path,
            "-frames:v", "1",
            "-q:v", "2",
            outputURL.path
        ]
        try await run(arguments: args)
        return outputURL
    }
}
