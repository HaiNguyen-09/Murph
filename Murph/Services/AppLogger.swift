import Foundation
import Combine

enum LogLevel: String, CaseIterable, Identifiable {
    case info = "INFO"
    case ok = "OK"
    case warn = "WARN"
    case error = "ERROR"

    var id: String { rawValue }
}

struct LogEntry: Identifiable, Hashable {
    let id = UUID()
    let timestamp: Date
    let level: LogLevel
    let category: String
    let message: String

    private static let formatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    var formattedTime: String {
        Self.formatter.string(from: timestamp)
    }

    var formattedLine: String {
        "[\(formattedTime)] [\(level.rawValue)] [\(category)] \(message)"
    }
}

@MainActor
final class AppLogger: ObservableObject {
    static let shared = AppLogger()

    @Published private(set) var entries: [LogEntry] = []
    private let maxEntries = 400

    private init() {
        entries.append(LogEntry(timestamp: Date(), level: .info, category: "App", message: "Murph v2.3 sẵn sàng (Guest • FFmpeg 9.1.1 • No JIT)."))
    }

    func append(level: LogLevel, category: String, message: String) {
        let entry = LogEntry(timestamp: Date(), level: level, category: category, message: message)
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries.removeLast(entries.count - maxEntries)
        }
    }

    func clear() {
        entries.removeAll()
    }

    func exportAllText() -> String {
        entries.reversed().map(\.formattedLine).joined(separator: "\n")
    }

    nonisolated static func info(_ category: String, _ message: String) {
        Task { @MainActor in
            shared.append(level: .info, category: category, message: message)
        }
    }

    nonisolated static func ok(_ category: String, _ message: String) {
        Task { @MainActor in
            shared.append(level: .ok, category: category, message: message)
        }
    }

    nonisolated static func warn(_ category: String, _ message: String) {
        Task { @MainActor in
            shared.append(level: .warn, category: category, message: message)
        }
    }

    nonisolated static func error(_ category: String, _ message: String) {
        Task { @MainActor in
            shared.append(level: .error, category: category, message: message)
        }
    }
}
