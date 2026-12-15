// SPDX-License-Identifier: Apache-2.0
import Foundation
import SwiftUI

/// In-app log, so problems can be seen and copied without a Mac.
@MainActor
final class AppLog: ObservableObject {
    static let shared = AppLog()

    struct Entry: Identifiable, Hashable {
        enum Level: String { case info = "I", warn = "W", error = "E" }
        let id = UUID()
        let date: Date
        let level: Level
        let tag: String
        let message: String

        var line: String {
            "\(AppLog.formatter.string(from: date)) \(level.rawValue) [\(tag)] \(message)"
        }
    }

    static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    @Published private(set) var entries: [Entry] = []
    private let maxEntries = 3000

    func add(_ level: Entry.Level, _ tag: String, _ message: String) {
        let entry = Entry(date: Date(), level: level, tag: tag, message: message)
        entries.append(entry)
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
        #if DEBUG
        print(entry.line)
        #endif
    }

    func clear() { entries.removeAll() }

    var text: String { entries.map(\.line).joined(separator: "\n") }
}

/// Thread-safe logging helpers callable from anywhere.
enum Log {
    static func i(_ tag: String, _ message: String) { post(.info, tag, message) }
    static func w(_ tag: String, _ message: String) { post(.warn, tag, message) }
    static func e(_ tag: String, _ message: String) { post(.error, tag, message) }

    private static func post(_ level: AppLog.Entry.Level, _ tag: String, _ message: String) {
        Task { @MainActor in AppLog.shared.add(level, tag, message) }
    }
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
