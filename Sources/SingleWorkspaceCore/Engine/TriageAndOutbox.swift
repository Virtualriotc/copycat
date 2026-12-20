import Foundation

/// Deterministic local triage matcher + word-level style-diff learner.
public enum TriageEngine {
    public static func evaluateBucket(
        title: String,
        sender: String,
        preview: String,
        defaultBucket: InboxBucket,
        rules: [TriageRule]
    ) -> (bucket: InboxBucket, matchedRule: TriageRule?) {
        let haystack = "\(title) \(sender) \(preview)".lowercased()
        for rule in rules {
            let needle = rule.matchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { continue }
            if haystack.contains(needle) {
                return (rule.targetBucket, rule)
            }
        }
        return (defaultBucket, nil)
    }

    /// Computes normalized word-level edit distance ratio (0.0 = sent verbatim, 1.0 = full rewrite).
    public static func editRatio(draft: String, sent: String) -> Double {
        let a = draft.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let b = sent.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if a.isEmpty && b.isEmpty { return 0.0 }
        if a.isEmpty || b.isEmpty { return 1.0 }

        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return min(1.0, Double(prev[b.count]) / Double(max(a.count, b.count)))
    }

    public static func describeEdit(ratio: Double) -> String {
        switch ratio {
        case ..<0.02: "Sent as drafted"
        case ..<0.35: "You changed a few words"
        default: "You rewrote it"
        }
    }
}

/// Fast local Gmail-style smart label suggester + auto-remember rule matcher (<1ms, zero cloud calls).
public enum SmartLabelEngine {
    public struct RuleCandidate: Equatable, Sendable {
        public let matchKind: String
        public let matchValue: String
        public let displayLabel: String

        public init(matchKind: String, matchValue: String, displayLabel: String) {
            self.matchKind = matchKind
            self.matchValue = matchValue
            self.displayLabel = displayLabel
        }
    }

    /// Computes the smartest Gmail-style "Always file future messages from..." pattern for a thread.
    public static func recommendedRule(for row: InboxRowSummary) -> RuleCandidate? {
        if row.source == .orca, let proj = row.projectName, !proj.isEmpty {
            return RuleCandidate(matchKind: "project", matchValue: proj.lowercased(), displayLabel: "project \"\(proj)\"")
        }
        if row.source == .teams, let ch = row.channelOrWorkspace, !ch.isEmpty {
            let kindWord = row.recipientType == "channel" ? "channel" : "chat"
            return RuleCandidate(matchKind: "channel", matchValue: ch.lowercased(), displayLabel: "\(kindWord) \"\(ch)\"")
        }
        if let target = row.recipientTarget, target.contains("@") {
            let cleanEmail = target.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            return RuleCandidate(matchKind: "sender", matchValue: cleanEmail, displayLabel: row.senderName)
        }
        let sender = row.senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sender.isEmpty, sender != "You", sender != "Unknown sender" else { return nil }
        return RuleCandidate(matchKind: "sender", matchValue: sender.lowercased(), displayLabel: sender)
    }

    /// Deterministically checks whether any saved auto-label rule matches an incoming thread.
    public static func matchFolderId(for row: InboxRowSummary, rules: [FolderRule]) -> String? {
        guard !rules.isEmpty else { return nil }
        let senderLower = row.senderName.lowercased()
        let targetLower = (row.recipientTarget ?? "").lowercased()
        let channelLower = (row.channelOrWorkspace ?? "").lowercased()
        let projectLower = (row.projectName ?? "").lowercased()
        let domainLower: String = {
            guard let at = targetLower.firstIndex(of: "@") else { return "" }
            return String(targetLower[targetLower.index(after: at)...])
        }()

        for rule in rules {
            let needle = rule.matchValue.lowercased()
            guard !needle.isEmpty else { continue }
            switch rule.matchKind {
            case "project":
                if !projectLower.isEmpty && projectLower == needle { return rule.folderId }
            case "channel":
                if !channelLower.isEmpty && channelLower == needle { return rule.folderId }
            case "domain":
                if !domainLower.isEmpty && domainLower == needle { return rule.folderId }
            default: // "sender"
                if senderLower == needle || (!targetLower.isEmpty && targetLower == needle) {
                    return rule.folderId
                }
            }
        }
        return nil
    }

    /// Generates 1–3 smart local label suggestions based on topic keywords, project name, or group name.
    public static func suggestLabels(for row: InboxRowSummary, existingFolders: [InboxFolder]) -> [String] {
        let existingLower = Set(existingFolders.map { $0.name.lowercased() })
        let haystack = "\(row.title) \(row.preview) \(row.channelOrWorkspace ?? "") \(row.projectName ?? "")".lowercased()

        let topicMap: [(keywords: [String], label: String)] = [
            (["invoice", "billing", "payment", "pricing", "tarif", "revenue", "budget"], "Finance & Billing"),
            (["compliance", "legal", "gdpr", "dpa", "audit", "contract", "security", "advisory"], "Legal & Security"),
            (["pr ", "build", "deploy", "release", "terraform", "datadog", "migration", "bug", "latency"], "Engineering"),
            (["launch", "roadmap", "q1", "q2", "q3", "q4", "milestone", "rollout"], "Launch"),
            (["hiring", "interview", "candidate", "performance", "evaluation", "onboarding"], "People & HR"),
            (["meeting", "standup", "review", "agenda", "notes", "sync"], "Meetings"),
            (["design", "figma", "ui", "ux", "tokens", "contrast"], "Design")
        ]

        var suggestions: [String] = []
        for entry in topicMap {
            if entry.keywords.contains(where: { haystack.contains($0) }) && !existingLower.contains(entry.label.lowercased()) {
                suggestions.append(entry.label)
                if suggestions.count >= 2 { break }
            }
        }

        if suggestions.count < 2, row.source == .orca, let proj = row.projectName, !proj.isEmpty,
           !existingLower.contains(proj.lowercased()) {
            suggestions.append(proj)
        }
        if suggestions.count < 2, row.source == .teams, let ch = row.channelOrWorkspace, !ch.isEmpty,
           ch.count <= 24, !existingLower.contains(ch.lowercased()) {
            suggestions.append(ch)
        }
        return Array(suggestions.prefix(3))
    }
}

/// 5-second Undo-Safe Transactional Outbox with real delivery verification.
/// Nothing leaves the machine until explicit user trigger AND the grace timer completes uncancelled.
/// Atomically claims dispatch before invoking `performDelivery`, so Undo can never lie after send begins.
public actor OutboxEngine {
    private let database: LocalDatabase
    private let graceIntervalSeconds: Double
    private var pending: [String: PendingDelivery] = [:]

    private struct PendingDelivery {
        let action: OutboxAction
        let performDelivery: @Sendable (OutboxAction) async -> ExternalDeliveryResult
        let onResult: @Sendable (OutboxAction, ExternalDeliveryResult) async -> Void
        var countdown: Task<Void, Never>?
    }

    public init(database: LocalDatabase, graceIntervalSeconds: Double = 5.0) {
        self.database = database
        self.graceIntervalSeconds = graceIntervalSeconds
    }

    public func enqueue(
        id: String = UUID().uuidString,
        threadId: String,
        source: SourceKind,
        targetLabel: String,
        body: String,
        originalDraft: String?,
        performDelivery: @escaping @Sendable (OutboxAction) async -> ExternalDeliveryResult,
        onResult: @escaping @Sendable (OutboxAction, ExternalDeliveryResult) async -> Void
    ) async throws -> OutboxAction {
        let now = Date()
        let action = OutboxAction(
            id: id,
            threadId: threadId,
            source: source,
            targetLabel: targetLabel,
            body: body,
            originalDraft: originalDraft,
            enqueuedAt: now,
            dispatchAfter: now.addingTimeInterval(graceIntervalSeconds),
            status: .pendingGrace
        )
        try await database.saveOutboxAction(action)

        pending[action.id] = PendingDelivery(action: action, performDelivery: performDelivery, onResult: onResult)
        startCountdown(actionId: action.id)
        return action
    }

    private func startCountdown(actionId: String) {
        let delayNs = UInt64(max(0, graceIntervalSeconds) * 1_000_000_000)
        pending[actionId]?.countdown?.cancel()
        pending[actionId]?.countdown = Task {
            try? await Task.sleep(nanoseconds: delayNs)
            // Cancelled by Undo or by a pause while quitting — nothing sent
            guard !Task.isCancelled else { return }
            await deliver(actionId: actionId)
        }
    }

    private func deliver(actionId: String) async {
        // Claim it BEFORE delivery begins, so a late cancel() returns false
        guard let item = pending.removeValue(forKey: actionId) else { return }
        let action = item.action
        try? await database.updateOutboxStatus(id: action.id, status: .sending)

        let delivery = await item.performDelivery(action)
        var completed = action
        completed.status = delivery.delivered ? .dispatched : .failed
        try? await database.updateOutboxStatus(id: action.id, status: completed.status)

        if delivery.delivered, let originalDraft = action.originalDraft, !originalDraft.isEmpty {
            let ratio = TriageEngine.editRatio(draft: originalDraft, sent: action.body)
            let diff = StyleMemoryEntry(
                channel: action.targetLabel,
                dayLabel: "Today",
                summary: TriageEngine.describeEdit(ratio: ratio),
                draftedText: originalDraft,
                sentText: action.body,
                editRatio: ratio
            )
            try? await database.saveStyleDiff(diff)
        }
        await item.onResult(completed, delivery)
    }

    /// Pauses every countdown and returns the messages still waiting, so nothing goes out while the user decides.
    public func pauseAll() -> [OutboxAction] {
        for id in pending.keys {
            pending[id]?.countdown?.cancel()
            pending[id]?.countdown = nil
        }
        return pending.values.map(\.action).sorted { $0.enqueuedAt < $1.enqueuedAt }
    }

    /// Restarts paused countdowns with a full undo window.
    public func resumeAll() {
        for (id, item) in pending where item.countdown == nil {
            startCountdown(actionId: id)
        }
    }

    /// Skips the rest of the countdown. Returns once delivery has finished.
    public func sendNow(actionId: String) async {
        pending[actionId]?.countdown?.cancel()
        await deliver(actionId: actionId)
    }

    public func cancel(actionId: String) async -> Bool {
        guard let item = pending.removeValue(forKey: actionId) else { return false }
        item.countdown?.cancel()
        try? await database.updateOutboxStatus(id: actionId, status: .cancelled)
        return true
    }

    public func pendingCount() -> Int {
        pending.count
    }
}
