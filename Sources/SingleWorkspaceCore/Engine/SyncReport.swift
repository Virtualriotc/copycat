import Foundation

/// How the latest sync of one source went.
public enum SourceSyncOutcome: Equatable, Sendable {
    case notConnected
    /// Installed but closed, which is normal for Orca.
    case notRunning
    case updated
    /// Some items could not be loaded. Their stored copies are kept.
    case incomplete(String)
    case failed(String)
}

/// One honest sentence about a whole sync.
public struct SyncReport: Equatable, Sendable {
    public let message: String
    public let hasProblem: Bool

    public init(_ outcomes: [SourceKind: SourceSyncOutcome]) {
        let names: [(SourceKind, String)] = [(.teams, "Teams"), (.outlook, "Outlook"), (.orca, "Orca")]
        var updated: [String] = []
        var idle: [String] = []
        // Sources that failed for the same reason share one sentence.
        var problems: [(verb: String, reason: String, names: [String])] = []

        func addProblem(_ verb: String, _ reason: String, _ name: String) {
            if let index = problems.firstIndex(where: { $0.verb == verb && $0.reason == reason }) {
                problems[index].names.append(name)
            } else {
                problems.append((verb, reason, [name]))
            }
        }

        for (source, name) in names {
            switch outcomes[source] {
            case .updated: updated.append(name)
            case .notRunning: idle.append(name)
            case .incomplete(let reason): addProblem("only partly synced", reason, name)
            case .failed(let reason): addProblem("didn't sync", reason, name)
            case .notConnected, nil: break
            }
        }

        hasProblem = !problems.isEmpty
        var sentences = problems.map { problem in
            let reason = problem.reason.trimmingCharacters(in: CharacterSet(charactersIn: ". \n"))
            return "\(Self.list(problem.names)) \(problem.verb): \(reason)"
        }
        if !updated.isEmpty { sentences.append("Synced \(Self.list(updated))") }
        if !idle.isEmpty { sentences.append("\(Self.list(idle)) isn't running") }
        message = sentences.isEmpty
            ? "Nothing to sync yet. Connect Teams, Outlook or Orca in Connections"
            : sentences.joined(separator: ". ")
    }

    private static func list(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}
