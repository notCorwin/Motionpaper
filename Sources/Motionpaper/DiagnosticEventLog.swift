import Foundation

struct DiagnosticEvent: Equatable, Sendable {
    enum Category: String, Equatable, Sendable {
        case app
        case playback
        case power
        case system
        case login
        case diagnostics
    }

    let timestamp: Date
    let category: Category
    let message: String
}

@MainActor
final class DiagnosticEventLog {
    private let maxEntries: Int
    private var storage: [DiagnosticEvent] = []

    init(maxEntries: Int = 50) {
        precondition(maxEntries > 0, "maxEntries must be positive")
        self.maxEntries = maxEntries
    }

    var events: [DiagnosticEvent] { storage }

    func record(_ category: DiagnosticEvent.Category, _ message: String, at timestamp: Date = Date()) {
        storage.append(DiagnosticEvent(timestamp: timestamp, category: category, message: message))
        if storage.count > maxEntries {
            storage.removeFirst(storage.count - maxEntries)
        }
    }
}
