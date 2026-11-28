import Foundation

/// Errors from the on-device OMR pipeline (bridge, models, vocabulary, reader).
nonisolated enum OMRError: Error, LocalizedError, Sendable {
    case bridge(String)
    case modelStore(String)
    case vocabulary(String)
    case reader(String)

    var errorDescription: String? {
        switch self {
        case .bridge(let message):
            return message
        case .modelStore(let message):
            return message
        case .vocabulary(let message):
            return message
        case .reader(let message):
            return message
        }
    }
}
