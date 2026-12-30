import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var ytAuth = YouTubeAuth.shared

    @State private var showYouTubeLogin = false
    @State private var cacheSizeText: String = "0 MB"
    @State private var scriptStatusMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Image(systemName: "play.rectangle.fill")
                            .foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("YouTube")
                            Text(ytAuth.isSignedIn ? "Đã đăng nhập (tự dùng khi guest bị chặn)" : "Đang dùng chế độ khách (guest)")
                                .font(.caption2)
                                .foregroundStyle(ytAuth.isSignedIn ? .green : .secondary)
                        }
                        Spacer()
                        if ytAuth.isSignedIn {
                            Button("Đăng xuất", role: .destructive) {
                                Task { await ytAuth.signOut() }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                        Button(ytAuth.isSignedIn ? "Đổi" : "Đăng nhập") {
                            showYouTubeLogin = true
                        }
                        .buttonStyle(.glass)
                        .font(.caption)
                    }
                } header: {
                    Text("Tài khoản YouTube (tùy chọn)")
                } footer: {
                    Text("App luôn thử tải kiểu khách (guest) trước. Chỉ khi YouTube chặn bot theo IP/4G mới dùng phiên đăng nhập này. Các nền tảng khác không cần đăng nhập.")
                }

                Section {
                    Toggle("Chế độ nhẹ (1 tác vụ, QoS thấp)", isOn: $settings.lowPowerModeSE)
                    Stepper("Giới hạn luồng FFmpeg: \(settings.ffmpegThreads)", value: $settings.ffmpegThreads, in: 1...2)
                    Toggle("Ưu tiên H.264/MP4 (khỏi re-encode)", isOn: $settings.preferH264Compatible)
                    Toggle("Chuyển WebM/VP9/AV1 → MP4 (VideoToolbox)", isOn: $settings.transcodeToPhotosMP4)
                    if !settings.lowPowerModeSE {
                        Stepper("Tải đồng thời: \(settings.maxConcurrentDownloads)", value: $settings.maxConcurrentDownloads, in: 1...3)
                    }
                } header: {
                    Text("Tối ưu hiệu năng (iPhone SE 2020)")
                } footer: {
                    Text("Khuyên giữ 1 luồng FFmpeg và bật chế độ nhẹ để máy mát và không bị iOS đóng app do giới hạn 3GB RAM.")
                }

                Section("Cập nhật script extractor (No JIT)") {
                    TextField("https://.../custom_extractors.js", text: $settings.extractorScriptURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.URL)
                    HStack {
                        Button("Tải script mới") {
                            Task {
                                do {
                                    let bytes = try await JSExtractorRuntime.shared.updateScript(from: settings.extractorScriptURL)
                                    scriptStatusMessage = "Đã cập nhật (\(bytes) bytes)."
                                    AppLogger.ok("Script", "Cập nhật custom_extractors.js (\(bytes) bytes)")
                                } catch {
                                    scriptStatusMessage = error.localizedDescription
                                    AppLogger.error("Script", error.localizedDescription)
                                }
                            }
                        }
                        Spacer()
                        Button("Xóa script", role: .destructive) {
                            JSExtractorRuntime.shared.clearCachedScript()
                            scriptStatusMessage = "Đã xóa script tùy chỉnh."
                        }
                    }
                    if let msg = scriptStatusMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Bộ nhớ & Vị trí lưu") {
                    HStack {
                        Text("Cache tạm")
                        Spacer()
                        Text(cacheSizeText)
                            .foregroundStyle(.secondary)
                    }
                    Button("Dọn cache tạm", role: .destructive) {
                        MediaProcessor.clearTempDirectory()
                        refreshCacheSize()
                        AppLogger.info("Cache", "Đã dọn thư mục cache tạm.")
                    }
                    Text("Video & ảnh tự lưu vào Ảnh. Nhạc/audio lưu vào Tệp → Trên iPhone của tôi → Murph → Murph Audio.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Setting")
            .sheet(isPresented: $showYouTubeLogin, onDismiss: {
                Task { await ytAuth.syncFromWebView() }
            }) {
                YouTubeLoginView()
            }
            .task {
                await ytAuth.syncFromWebView()
                refreshCacheSize()
            }
        }
    }

    private func refreshCacheSize() {
        let bytes = MediaProcessor.tempDirectorySizeBytes()
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        cacheSizeText = formatter.string(fromByteCount: bytes)
    }
}
