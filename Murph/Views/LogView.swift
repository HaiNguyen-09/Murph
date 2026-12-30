import SwiftUI
import UIKit

struct LogView: View {
    @ObservedObject private var logger = AppLogger.shared
    @State private var selectedFilter: LogFilter = .all
    @State private var copiedBanner = false

    private enum LogFilter: String, CaseIterable, Identifiable {
        case all = "Tất cả"
        case errors = "Lỗi"
        case warnings = "Cảnh báo"

        var id: String { rawValue }
    }

    private var filteredEntries: [LogEntry] {
        switch selectedFilter {
        case .all:
            return logger.entries
        case .errors:
            return logger.entries.filter { $0.level == .error }
        case .warnings:
            return logger.entries.filter { $0.level == .warn || $0.level == .error }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Lọc", selection: $selectedFilter) {
                    ForEach(LogFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if filteredEntries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 36))
                            .foregroundStyle(.tertiary)
                        Text("Không có log nào")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(filteredEntries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.level.rawValue)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(levelColor(entry.level).opacity(0.18), in: Capsule())
                                    .foregroundStyle(levelColor(entry.level))

                                Text(entry.category)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)

                                Spacer()

                                Text(entry.formattedTime)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            Text(entry.message)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Log")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .destructive) {
                        logger.clear()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Xóa log")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = logger.exportAllText()
                        copiedBanner = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            copiedBanner = false
                        }
                    } label: {
                        Label(copiedBanner ? "Đã copy" : "Copy", systemImage: copiedBanner ? "checkmark" : "doc.on.doc")
                    }
                }
            }
        }
    }

    private func levelColor(_ level: LogLevel) -> Color {
        switch level {
        case .info: .blue
        case .ok: .green
        case .warn: .orange
        case .error: .red
        }
    }
}
