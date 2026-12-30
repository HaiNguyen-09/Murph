import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    @State private var loginPlatform: Platform?
    @State private var cookieStatus: [Platform: Bool] = [:]
    @State private var cacheSizeText: String = "0 MB"
    @State private var scriptStatusMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(Platform.allCases) { platform in
                        HStack {
                            Image(systemName: platform.symbolName)
                                .foregroundStyle(platform.accentColor)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(platform.displayName)
                                Text(cookieStatus[platform] == true ? "Đã lưu cookie" : "Chưa đăng nhập")
                                    .font(.caption2)
                                    .foregroundStyle(cookieStatus[platform] == true ? .green : .secondary)
                            }
                            Spacer()
                            if cookieStatus[platform] == true {
                                Button("Xóa", role: .destructive) {
                                    Task {
                                        await CookieStore.shared.clearCookies(for: platform)
                                        await refreshCookieStatus()
                                    }
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                            Button("Đăng nhập") {
                                loginPlatform = platform
                            }
                            .buttonStyle(.glass)
                            .font(.caption)
                        }
                    }
                } header: {
                    Text("Đăng nhập Cookie (tùy chọn)")
                } footer: {
                    Text("Video/ảnh công khai không cần đăng nhập. Chỉ dùng mục này cho bài ẩn, giới hạn độ tuổi, hoặc khi nền tảng ép đăng nhập (ví dụ RedNote, Instagram, Facebook).")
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
                                } catch {
                                    scriptStatusMessage = error.localizedDescription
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
                    }
                    Text("Video & ảnh tự lưu vào thư viện Ảnh. Nhạc/audio lưu vào Tệp → Trên iPhone của tôi → Murph → Murph Audio.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
            .sheet(item: $loginPlatform, onDismiss: {
                Task {
                    await CookieStore.shared.syncFromWebView()
                    await refreshCookieStatus()
                }
            }) { platform in
                WebLoginView(platform: platform)
            }
            .task {
                await CookieStore.shared.syncFromWebView()
                await refreshCookieStatus()
                refreshCacheSize()
            }
        }
    }

    private func refreshCookieStatus() async {
        var map: [Platform: Bool] = [:]
        for platform in Platform.allCases {
            map[platform] = CookieStore.shared.hasCookies(for: platform)
        }
        cookieStatus = map
    }

    private func refreshCacheSize() {
        let bytes = MediaProcessor.tempDirectorySizeBytes()
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        cacheSizeText = formatter.string(fromByteCount: bytes)
    }
}
