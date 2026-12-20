import Foundation

public struct DiscoveredOrcaSession: Identifiable, Equatable, Sendable {
    public let id: String
    public let projectId: String
    public let projectName: String
    public let worktreeId: String
    public let worktreeName: String
    public let path: String
    public let branch: String?
    public let paneKey: String?
    public let tabTitle: String
    public let harness: AgentHarness
    public let state: AgentRunState
    public let replyState: ReplyState
    public let isUnread: Bool
    public let terminalHandle: String?
    public let isWritable: Bool
    public let prompt: String?
    public let lastAssistantMessage: String?
    public let toolName: String?
    public let toolInput: String?
    public let preview: String
    public let lastActivityAt: Date
    public let workspaceStatus: String?
    public let worktreeComment: String?
    public let stateStartedAt: Date?
    public let linkedIssueLabel: String?
    public let linkedIssueUrl: String?
    public let isPinned: Bool
    public let parentPaneKey: String?
    public let isInterrupted: Bool

    public init(
        id: String,
        projectId: String,
        projectName: String,
        worktreeId: String,
        worktreeName: String,
        path: String,
        branch: String?,
        paneKey: String?,
        tabTitle: String,
        harness: AgentHarness,
        state: AgentRunState,
        replyState: ReplyState,
        isUnread: Bool,
        terminalHandle: String?,
        isWritable: Bool,
        prompt: String?,
        lastAssistantMessage: String?,
        toolName: String?,
        toolInput: String?,
        preview: String,
        lastActivityAt: Date,
        workspaceStatus: String? = nil,
        worktreeComment: String? = nil,
        stateStartedAt: Date? = nil,
        linkedIssueLabel: String? = nil,
        linkedIssueUrl: String? = nil,
        isPinned: Bool = false,
        parentPaneKey: String? = nil,
        isInterrupted: Bool = false
    ) {
        self.id = id
        self.projectId = projectId
        self.projectName = projectName
        self.worktreeId = worktreeId
        self.worktreeName = worktreeName
        self.path = path
        self.branch = branch
        self.paneKey = paneKey
        self.tabTitle = tabTitle
        self.harness = harness
        self.state = state
        self.replyState = replyState
        self.isUnread = isUnread
        self.terminalHandle = terminalHandle
        self.isWritable = isWritable
        self.prompt = prompt
        self.lastAssistantMessage = lastAssistantMessage
        self.toolName = toolName
        self.toolInput = toolInput
        self.preview = preview
        self.lastActivityAt = lastActivityAt
        self.workspaceStatus = workspaceStatus
        self.worktreeComment = worktreeComment
        self.stateStartedAt = stateStartedAt
        self.linkedIssueLabel = linkedIssueLabel
        self.linkedIssueUrl = linkedIssueUrl
        self.isPinned = isPinned
        self.parentPaneKey = parentPaneKey
        self.isInterrupted = isInterrupted
    }
}

public struct OrcaDiscoverySnapshot: Equatable, Sendable {
    public let cliAvailable: Bool
    public let runtimeRunning: Bool
    public let projects: [OrcaProjectGroup]
    public let sessions: [DiscoveredOrcaSession]
    public let gates: [OrcaDecisionGate]
    public let automations: [OrcaAutomationSummary]
    public let errorMessage: String?

    public init(
        cliAvailable: Bool,
        runtimeRunning: Bool,
        projects: [OrcaProjectGroup],
        sessions: [DiscoveredOrcaSession],
        gates: [OrcaDecisionGate] = [],
        automations: [OrcaAutomationSummary] = [],
        errorMessage: String? = nil
    ) {
        self.cliAvailable = cliAvailable
        self.runtimeRunning = runtimeRunning
        self.projects = projects
        self.sessions = sessions
        self.gates = gates
        self.automations = automations
        self.errorMessage = errorMessage
    }
}

/// Pure native Swift bridge to the running local Orca CLI (`orca`).
/// Queries `repo list`, `worktree ps`, `terminal list/read/send/switch` with zero idle sidecars.
/// Never fabricates dummy agents or fake send confirmations.
public actor OrcaBridge {
    private let cliCandidates: [String]
    private let commandTimeoutSeconds: Double
    private let worktreeTimeoutSeconds: Double
    private var wasRuntimeRunning: Bool = false
    private var cachedProjects: [OrcaProjectGroup] = []
    private var cachedGates: [OrcaDecisionGate] = []
    private var cachedAutomations: [OrcaAutomationSummary] = []
    private var lastSlowListFetchAt: Date?
    private let slowListTTLSeconds: TimeInterval = 60

    public func invalidateDiscoveryCache() {
        lastSlowListFetchAt = nil
    }

    /// - Parameter worktreeTimeoutSeconds: creating a worktree checks out files and runs setup hooks, so it gets far longer than a query.
    public init(commandTimeoutSeconds: Double = 5.0, worktreeTimeoutSeconds: Double = 120.0, cliPath: String? = nil) {
        var candidates: [String] = []
        if let cliPath, !cliPath.isEmpty {
            candidates.append(cliPath)
        }
        if let envCmd = ProcessInfo.processInfo.environment["ORCA_CLI_COMMAND"], !envCmd.isEmpty {
            candidates.append(envCmd)
        }
        candidates.append(contentsOf: [
            "/usr/local/bin/orca",
            "/opt/homebrew/bin/orca",
            "/Applications/Orca.app/Contents/Resources/bin/orca",
            "/Applications/Orca.app/Contents/MacOS/orca"
        ])
        self.cliCandidates = candidates
        self.commandTimeoutSeconds = commandTimeoutSeconds
        self.worktreeTimeoutSeconds = worktreeTimeoutSeconds
    }

    public func resolvedCLIPath() -> String? {
        let fm = FileManager.default
        for path in cliCandidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    /// Queries Orca's live repos, worktree agents, and terminal handles with adaptive polling:
    /// - When Orca is closed, probes `worktree ps` alone instead of booting 5 concurrent Electron/Node CLIs.
    /// - When Orca is running, caches slow-changing lists (`repo`, `gate-list`, `automations`) for 60s.
    public func discoverLiveSnapshot(forceRefreshSlowLists: Bool = false) async -> OrcaDiscoverySnapshot {
        guard let cli = resolvedCLIPath() else {
            wasRuntimeRunning = false
            return OrcaDiscoverySnapshot(
                cliAvailable: false,
                runtimeRunning: false,
                projects: [],
                sessions: [],
                errorMessage: "Orca CLI not found. Install Orca to connect live coding agents."
            )
        }

        let psOut: ProcessOutput
        let termOut: ProcessOutput
        var needSlowRefresh = forceRefreshSlowLists
            || lastSlowListFetchAt == nil
            || Date().timeIntervalSince(lastSlowListFetchAt!) >= slowListTTLSeconds

        var reposOut: ProcessOutput?
        var gatesOut: ProcessOutput?
        var autoOut: ProcessOutput?

        if !wasRuntimeRunning {
            // Probe Orca daemon with a single lightweight call first so closed Orca never spawns 5 Node/Electron VMs.
            psOut = await runProcess(executable: cli, arguments: ["worktree", "ps", "--json"])
            guard let probeJSON = Self.extractJSONObject(from: psOut.stdout),
                  (probeJSON["ok"] as? Bool) == true else {
                let errDetail = Self.extractErrorMessage(from: psOut.stdout) ?? "Orca app is not running"
                wasRuntimeRunning = false
                lastSlowListFetchAt = nil
                return OrcaDiscoverySnapshot(
                    cliAvailable: true,
                    runtimeRunning: false,
                    projects: [],
                    sessions: [],
                    errorMessage: errDetail
                )
            }
            needSlowRefresh = true
            async let tRes = runProcess(executable: cli, arguments: ["terminal", "list", "--json"])
            async let rRes = runProcess(executable: cli, arguments: ["repo", "list", "--json"])
            async let gRes = runProcess(executable: cli, arguments: ["orchestration", "gate-list", "--json"])
            async let aRes = runProcess(executable: cli, arguments: ["automations", "list", "--json"])
            let (t, r, g, a) = await (tRes, rRes, gRes, aRes)
            termOut = t
            reposOut = r
            gatesOut = g
            autoOut = a
        } else if needSlowRefresh {
            async let pRes = runProcess(executable: cli, arguments: ["worktree", "ps", "--json"])
            async let tRes = runProcess(executable: cli, arguments: ["terminal", "list", "--json"])
            async let rRes = runProcess(executable: cli, arguments: ["repo", "list", "--json"])
            async let gRes = runProcess(executable: cli, arguments: ["orchestration", "gate-list", "--json"])
            async let aRes = runProcess(executable: cli, arguments: ["automations", "list", "--json"])
            let (p, t, r, g, a) = await (pRes, tRes, rRes, gRes, aRes)
            psOut = p
            termOut = t
            reposOut = r
            gatesOut = g
            autoOut = a
        } else {
            async let pRes = runProcess(executable: cli, arguments: ["worktree", "ps", "--json"])
            async let tRes = runProcess(executable: cli, arguments: ["terminal", "list", "--json"])
            let (p, t) = await (pRes, tRes)
            psOut = p
            termOut = t
        }

        guard let psJSON = Self.extractJSONObject(from: psOut.stdout),
              (psJSON["ok"] as? Bool) == true,
              let psResult = psJSON["result"] as? [String: Any] else {
            let errDetail = Self.extractErrorMessage(from: psOut.stdout) ?? "Orca app is not running"
            wasRuntimeRunning = false
            lastSlowListFetchAt = nil
            return OrcaDiscoverySnapshot(
                cliAvailable: true,
                runtimeRunning: false,
                projects: [],
                sessions: [],
                errorMessage: errDetail
            )
        }

        wasRuntimeRunning = true
        if needSlowRefresh, let reposOut, let gatesOut, let autoOut {
            cachedProjects = Self.parseProjects(from: reposOut.stdout)
            cachedGates = Self.parseDecisionGates(from: gatesOut.stdout)
            cachedAutomations = Self.parseAutomations(from: autoOut.stdout)
            lastSlowListFetchAt = Date()
        }

        let terminalMeta = Self.parseTerminalIndex(from: termOut.stdout)
        let sessions = Self.parseSessions(
            worktrees: psResult["worktrees"] as? [[String: Any]] ?? [],
            terminalIndex: terminalMeta
        )

        return OrcaDiscoverySnapshot(
            cliAvailable: true,
            runtimeRunning: true,
            projects: cachedProjects,
            sessions: sessions,
            gates: cachedGates,
            automations: cachedAutomations,
            errorMessage: nil
        )
    }

    /// Reads bounded, cleaned terminal tail lines for an agent on demand (never called in bulk loops).
    public func readTerminal(handle: String, limit: Int = 80) async -> String? {
        guard let cli = resolvedCLIPath(), !handle.isEmpty else { return nil }
        let res = await runProcess(
            executable: cli,
            arguments: ["terminal", "read", "--terminal", handle, "--limit", "\(limit)", "--json"]
        )
        guard res.exitCode == 0,
              let json = Self.extractJSONObject(from: res.stdout),
              (json["ok"] as? Bool) == true,
              let result = json["result"] as? [String: Any],
              let terminal = result["terminal"] as? [String: Any],
              let tail = terminal["tail"] as? [String] else {
            return nil
        }
        let cleaned = Self.cleanTerminalTail(tail)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Sends a real message straight into the target live Orca terminal. Never fakes success.
    public func sendReply(terminalHandle: String?, sessionName: String, text: String) async -> ExternalDeliveryResult {
        guard let cli = resolvedCLIPath() else {
            return ExternalDeliveryResult(delivered: false, message: "Orca CLI not found on this Mac")
        }
        guard let handle = terminalHandle, !handle.isEmpty else {
            return ExternalDeliveryResult(delivered: false, message: "No live Orca terminal attached to \(sessionName)")
        }

        let res = await runProcess(
            executable: cli,
            arguments: ["terminal", "send", "--terminal", handle, "--text", text, "--enter", "--json"]
        )
        if res.exitCode == 0,
           let json = Self.extractJSONObject(from: res.stdout),
           (json["ok"] as? Bool) == true {
            return ExternalDeliveryResult(delivered: true, message: "Sent to \(sessionName) in Orca")
        }
        let err = Self.extractErrorMessage(from: res.stdout) ?? "Orca terminal did not accept input"
        return ExternalDeliveryResult(delivered: false, message: err)
    }

    /// Sends an interrupt signal (`⌃C`) to a running Orca agent terminal.
    public func interruptTerminal(terminalHandle: String?, sessionName: String) async -> ExternalDeliveryResult {
        guard let cli = resolvedCLIPath() else {
            return ExternalDeliveryResult(delivered: false, message: "Orca CLI not found on this Mac")
        }
        guard let handle = terminalHandle, !handle.isEmpty else {
            return ExternalDeliveryResult(delivered: false, message: "No live Orca terminal attached to \(sessionName)")
        }
        let res = await runProcess(
            executable: cli,
            arguments: ["terminal", "send", "--terminal", handle, "--interrupt", "--json"]
        )
        if res.exitCode == 0,
           let json = Self.extractJSONObject(from: res.stdout),
           (json["ok"] as? Bool) == true {
            return ExternalDeliveryResult(delivered: true, message: "Interrupted \(sessionName)")
        }
        let err = Self.extractErrorMessage(from: res.stdout) ?? "Could not interrupt \(sessionName)"
        return ExternalDeliveryResult(delivered: false, message: err)
    }

    /// Switches directly to the exact agent tab inside Orca.
    public func focusTerminal(handle: String?) async -> Bool {
        guard let cli = resolvedCLIPath() else { return false }
        if let handle, !handle.isEmpty {
            let res = await runProcess(executable: cli, arguments: ["terminal", "switch", "--terminal", handle, "--json"])
            if res.exitCode == 0,
               let json = Self.extractJSONObject(from: res.stdout),
               (json["ok"] as? Bool) == true {
                _ = await runProcess(executable: "/usr/bin/open", arguments: ["-a", "Orca"])
                return true
            }
        }
        let appURL = URL(fileURLWithPath: "/Applications/Orca.app")
        guard FileManager.default.fileExists(atPath: appURL.path) else { return false }
        let res = await runProcess(executable: "/usr/bin/open", arguments: ["-a", "Orca"])
        return res.exitCode == 0
    }

    /// Updates an Orca worktree's board status (`todo`/`in-progress`/`in-review`/`completed`) and/or checkpoint comment.
    public func setWorktreeMetadata(
        worktreeId: String,
        workspaceStatus: String? = nil,
        comment: String? = nil
    ) async -> ExternalDeliveryResult {
        guard let cli = resolvedCLIPath() else {
            return ExternalDeliveryResult(delivered: false, message: "Orca CLI not found on this Mac")
        }
        guard !worktreeId.isEmpty else {
            return ExternalDeliveryResult(delivered: false, message: "Missing Orca worktree identifier")
        }
        var args = ["worktree", "set", "--worktree", "id:\(worktreeId)"]
        if let status = workspaceStatus?.trimmingCharacters(in: .whitespacesAndNewlines), !status.isEmpty {
            args.append(contentsOf: ["--workspace-status", status])
        }
        if let comment {
            args.append(contentsOf: ["--comment", comment])
        }
        args.append("--json")

        let res = await runProcess(executable: cli, arguments: args)
        if res.exitCode == 0,
           let json = Self.extractJSONObject(from: res.stdout),
           (json["ok"] as? Bool) == true {
            return ExternalDeliveryResult(delivered: true, message: "Updated worktree in Orca")
        }
        return ExternalDeliveryResult(
            delivered: false,
            message: Self.extractErrorMessage(from: res.stdout) ?? "Could not update worktree in Orca"
        )
    }

    /// Opens all git-changed files in Orca's native diff viewer for the given worktree.
    public func openChangedDiffInOrca(worktreeId: String?) async -> Bool {
        guard let cli = resolvedCLIPath(), let worktreeId, !worktreeId.isEmpty else { return false }
        let res = await runProcess(
            executable: cli,
            arguments: ["file", "open-changed", "--mode", "diff", "--worktree", "id:\(worktreeId)", "--json"]
        )
        if res.exitCode == 0,
           let json = Self.extractJSONObject(from: res.stdout),
           (json["ok"] as? Bool) == true {
            _ = await runProcess(executable: "/usr/bin/open", arguments: ["-a", "Orca"])
            return true
        }
        return false
    }

    public static func sanitizeWorktreeSlug(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Creates a brand-new isolated Orca worktree and launches the selected coding agent (`claude`, `codex`, `gemini`, `grok`) in it.
    public func createWorktreeAgent(
        repoId: String,
        name: String,
        agent: OrcaSpawnAgentChoice,
        prompt: String,
        comment: String? = nil
    ) async -> (result: ExternalDeliveryResult, worktreeId: String?, slug: String) {
        let slug = Self.sanitizeWorktreeSlug(name)
        guard let cli = resolvedCLIPath() else {
            return (ExternalDeliveryResult(delivered: false, message: "Orca CLI not found on this Mac"), nil, slug)
        }
        guard !slug.isEmpty else {
            return (ExternalDeliveryResult(delivered: false, message: "Enter a short task name for the new worktree"), nil, slug)
        }
        var args = [
            "worktree", "create",
            "--name", slug,
            "--repo", "id:\(repoId)",
            "--no-parent",
            "--agent", agent.rawValue
        ]
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrompt.isEmpty {
            args.append(contentsOf: ["--prompt", trimmedPrompt])
        }
        if let comment, !comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(contentsOf: ["--comment", comment])
        }
        args.append("--json")

        // Creating a worktree checks out files and runs setup hooks, so use the dedicated worktree timeout.
        let res = await runProcess(executable: cli, arguments: args, timeoutSeconds: worktreeTimeoutSeconds)
        if res.exitCode == Self.timedOutExitCode {
            return (
                ExternalDeliveryResult(
                    delivered: false,
                    message: "Orca took too long to create \"\(slug)\". Check Orca before trying again, it may already exist"
                ),
                nil,
                slug
            )
        }
        if res.exitCode == 0,
           let json = Self.extractJSONObject(from: res.stdout),
           (json["ok"] as? Bool) == true {
            let wtId = ((json["result"] as? [String: Any])?["worktree"] as? [String: Any])?["id"] as? String
            return (ExternalDeliveryResult(delivered: true, message: "Launched \(agent.label) in new worktree \"\(slug)\""), wtId, slug)
        }
        return (
            ExternalDeliveryResult(
                delivered: false,
                message: Self.extractErrorMessage(from: res.stdout) ?? "Could not create Orca worktree"
            ),
            nil,
            slug
        )
    }

    /// Resolves a pending Orca orchestration decision gate with the user's explicit decision text.
    public func resolveDecisionGate(gateId: String, resolution: String) async -> ExternalDeliveryResult {
        guard let cli = resolvedCLIPath() else {
            return ExternalDeliveryResult(delivered: false, message: "Orca CLI not found on this Mac")
        }
        let res = await runProcess(
            executable: cli,
            arguments: ["orchestration", "gate-resolve", "--id", gateId, "--resolution", resolution, "--json"]
        )
        if res.exitCode == 0,
           let json = Self.extractJSONObject(from: res.stdout),
           (json["ok"] as? Bool) == true {
            return ExternalDeliveryResult(delivered: true, message: "Decision gate resolved in Orca")
        }
        return ExternalDeliveryResult(
            delivered: false,
            message: Self.extractErrorMessage(from: res.stdout) ?? "Could not resolve decision gate"
        )
    }

    /// Triggers a scheduled Orca automation immediately on explicit user request.
    public func runAutomation(id: String, name: String) async -> ExternalDeliveryResult {
        guard let cli = resolvedCLIPath() else {
            return ExternalDeliveryResult(delivered: false, message: "Orca CLI not found on this Mac")
        }
        let res = await runProcess(executable: cli, arguments: ["automations", "run", id, "--json"])
        if res.exitCode == 0,
           let json = Self.extractJSONObject(from: res.stdout),
           (json["ok"] as? Bool) == true {
            return ExternalDeliveryResult(delivered: true, message: "Started automation \"\(name)\"")
        }
        return ExternalDeliveryResult(
            delivered: false,
            message: Self.extractErrorMessage(from: res.stdout) ?? "Could not start automation"
        )
    }

    /// Loads bounded on-demand git status + unified diff for a local Orca worktree path.
    /// Zero background polling, strict size caps (<= 40 files, <= 12 KB per file excerpt) for <50 MB RAM.
    public func loadWorktreeDiff(path: String, branch: String?) async -> OrcaWorktreeDiffSnapshot {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, FileManager.default.fileExists(atPath: trimmedPath) else {
            return OrcaWorktreeDiffSnapshot(
                worktreePath: trimmedPath,
                branch: branch,
                files: [],
                totalAdditions: 0,
                totalDeletions: 0,
                errorMessage: "Worktree directory not available locally."
            )
        }
        let gitBin = "/usr/bin/git"
        guard FileManager.default.isExecutableFile(atPath: gitBin) else {
            return OrcaWorktreeDiffSnapshot(
                worktreePath: trimmedPath,
                branch: branch,
                files: [],
                totalAdditions: 0,
                totalDeletions: 0,
                errorMessage: "git binary not found."
            )
        }

        // Disable core.quotepath so Unicode/German filenames stay verbatim, and hard-cap diff stdout at 512 KB for <50 MB RAM.
        async let statusRes = runProcess(
            executable: gitBin,
            arguments: ["-C", trimmedPath, "-c", "core.quotepath=false", "status", "--porcelain=v1", "-uall"],
            maxOutputBytes: 262_144
        )
        async let unstagedRes = runProcess(
            executable: gitBin,
            arguments: ["-C", trimmedPath, "-c", "core.quotepath=false", "diff", "--no-color", "--unified=3"],
            maxOutputBytes: 524_288
        )
        async let stagedRes = runProcess(
            executable: gitBin,
            arguments: ["-C", trimmedPath, "-c", "core.quotepath=false", "diff", "--cached", "--no-color", "--unified=3"],
            maxOutputBytes: 524_288
        )

        let (statusOut, unstagedOut, stagedOut) = await (statusRes, unstagedRes, stagedRes)
        if statusOut.exitCode != 0 && !statusOut.wasTruncated {
            return OrcaWorktreeDiffSnapshot(
                worktreePath: trimmedPath,
                branch: branch,
                files: [],
                totalAdditions: 0,
                totalDeletions: 0,
                errorMessage: "Not a readable git worktree."
            )
        }

        let combinedDiff = [stagedOut.stdout, unstagedOut.stdout]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        return Self.parseGitStatusAndDiff(
            statusOutput: statusOut.stdout,
            diffOutput: combinedDiff,
            worktreePath: trimmedPath,
            branch: branch
        )
    }

    /// Pure unit-testable parser turning `git status --porcelain` + unified `git diff` into bounded `OrcaWorktreeDiffSnapshot`.
    public static func parseGitStatusAndDiff(
        statusOutput: String,
        diffOutput: String,
        worktreePath: String,
        branch: String?,
        maxFiles: Int = 40,
        maxExcerptChars: Int = 10_000
    ) -> OrcaWorktreeDiffSnapshot {
        // Split unified diff into per-file sections keyed by relative path
        var diffByPath: [String: (additions: Int, deletions: Int, excerpt: String)] = [:]
        let rawSections = diffOutput.components(separatedBy: "\ndiff --git ")
        for (idx, rawSec) in rawSections.enumerated() {
            let section = idx == 0
                ? (rawSec.hasPrefix("diff --git ") ? String(rawSec.dropFirst("diff --git ".count)) : "")
                : rawSec
            guard !section.isEmpty else { continue }
            let lines = section.components(separatedBy: "\n")
            guard let header = lines.first else { continue }
            // Header looks like: `a/path/to/file b/path/to/file` or quoted `"a/Übersicht File.swift" "b/Übersicht File.swift"`
            let path: String
            if let quotedB = header.range(of: " \"b/") {
                path = String(header[quotedB.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            } else if let bRange = header.range(of: " b/") {
                path = String(header[bRange.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            } else {
                continue
            }

            var adds = 0
            var dels = 0
            var excerptLines: [String] = []
            var chars = 0
            var inHunk = false
            for line in lines.dropFirst() {
                if line.hasPrefix("@@ ") {
                    inHunk = true
                }
                if inHunk {
                    if line.hasPrefix("+") && !line.hasPrefix("+++") { adds += 1 }
                    else if line.hasPrefix("-") && !line.hasPrefix("---") { dels += 1 }
                    if chars < maxExcerptChars {
                        excerptLines.append(line)
                        chars += line.count + 1
                    }
                }
            }
            if chars >= maxExcerptChars {
                excerptLines.append("… (diff truncated for low-RAM preview — open in Orca for full file)")
            }
            let existing = diffByPath[path]
            let mergedExcerpt = [existing?.excerpt, excerptLines.joined(separator: "\n")]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            diffByPath[path] = (
                additions: (existing?.additions ?? 0) + adds,
                deletions: (existing?.deletions ?? 0) + dels,
                excerpt: String(mergedExcerpt.prefix(maxExcerptChars + 120))
            )
        }

        var files: [OrcaChangedFile] = []
        var totalAdds = 0
        var totalDels = 0
        var totalParsed = 0

        for rawLine in statusOutput.components(separatedBy: .newlines) {
            guard rawLine.count >= 4 else { continue }
            let xy = String(rawLine.prefix(2))
            let rawPath = String(rawLine.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawPath.isEmpty else { continue }
            // Handle rename syntax `old -> new`
            let cleanPath: String
            if let arrow = rawPath.range(of: " -> ") {
                cleanPath = String(rawPath[arrow.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            } else {
                cleanPath = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }

            totalParsed += 1
            if files.count >= maxFiles { continue }

            let code: String
            if xy == "??" { code = "?" }
            else if xy.contains("D") { code = "D" }
            else if xy.contains("A") { code = "A" }
            else if xy.contains("R") { code = "R" }
            else { code = "M" }

            let info = diffByPath[cleanPath]
            let adds = info?.additions ?? 0
            let dels = info?.deletions ?? 0
            totalAdds += adds
            totalDels += dels

            let excerpt: String
            if let ex = info?.excerpt, !ex.isEmpty {
                excerpt = ex
            } else if code == "?" {
                excerpt = "New untracked file in worktree (`\(cleanPath)`)."
            } else {
                excerpt = "File changed (`\(code)`). Open in Orca to inspect binary or full diff."
            }

            files.append(OrcaChangedFile(
                path: cleanPath,
                statusCode: code,
                additions: adds,
                deletions: dels,
                diffExcerpt: excerpt
            ))
        }

        return OrcaWorktreeDiffSnapshot(
            worktreePath: worktreePath,
            branch: branch,
            files: files,
            totalAdditions: totalAdds,
            totalDeletions: totalDels,
            truncatedFilesCount: max(0, totalParsed - files.count)
        )
    }

    public static func parseDecisionGates(from stdout: String) -> [OrcaDecisionGate] {
        guard let json = extractJSONObject(from: stdout),
              (json["ok"] as? Bool) == true,
              let result = json["result"] as? [String: Any],
              let rawGates = result["gates"] as? [[String: Any]] else {
            return []
        }
        return rawGates.compactMap { g in
            guard let id = g["id"] as? String else { return nil }
            let status = (g["status"] as? String ?? "pending").lowercased()
            guard status == "pending" || status == "open" || status == "waiting" else { return nil }
            let title = cleanText(g["title"] as? String) ?? cleanText(g["summary"] as? String) ?? "Decision gate"
            let prompt = cleanText(g["prompt"] as? String) ?? cleanText(g["question"] as? String) ?? cleanText(g["description"] as? String) ?? title
            return OrcaDecisionGate(
                id: id,
                title: title,
                prompt: prompt,
                taskId: g["taskId"] as? String,
                worktreeId: g["worktreeId"] as? String,
                status: status
            )
        }
    }

    public static func parseAutomations(from stdout: String) -> [OrcaAutomationSummary] {
        guard let json = extractJSONObject(from: stdout),
              (json["ok"] as? Bool) == true,
              let result = json["result"] as? [String: Any],
              let list = result["automations"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { a in
            guard let id = a["id"] as? String,
                  let name = cleanText(a["name"] as? String) else { return nil }
            let schedule = cleanText(a["schedule"] as? String) ?? cleanText(a["trigger"] as? String) ?? "scheduled"
            let provider = cleanText(a["provider"] as? String) ?? "agent"
            let enabled = (a["enabled"] as? Bool) ?? true
            let lastStatus = cleanText(a["lastRunStatus"] as? String)
            return OrcaAutomationSummary(
                id: id,
                name: name,
                schedule: schedule,
                provider: provider,
                enabled: enabled,
                lastRunStatus: lastStatus
            )
        }
    }

    // MARK: - Pure Parsers & Signal Classifiers (Unit-Testable Without Spawning Processes)

    public struct TerminalLookupEntry: Sendable {
        public let handle: String
        public let paneKey: String
        public let tabTitle: String?
        public let terminalTitle: String?
        public let writable: Bool
        public let connected: Bool
        public let lastOutputAt: Date?
    }

    public static func parseProjects(from stdout: String) -> [OrcaProjectGroup] {
        guard let json = extractJSONObject(from: stdout),
              let result = json["result"] as? [String: Any],
              let repos = result["repos"] as? [[String: Any]] else {
            return []
        }
        return repos.compactMap { repo in
            guard let id = repo["id"] as? String,
                  let name = repo["displayName"] as? String else { return nil }
            let path = (repo["path"] as? String) ?? ""
            let addedMs = (repo["addedAt"] as? Double) ?? 0
            return OrcaProjectGroup(
                id: id,
                name: name,
                path: path,
                addedAt: Date(timeIntervalSince1970: addedMs / 1000.0)
            )
        }
    }

    public static func parseTerminalIndex(from stdout: String) -> [String: TerminalLookupEntry] {
        guard let json = extractJSONObject(from: stdout),
              let result = json["result"] as? [String: Any] else {
            return [:]
        }

        var tabTitlesById: [String: String] = [:]
        let layouts = (result["visualLayouts"] as? [[String: Any]])
            ?? (result["worktreeLayouts"] as? [[String: Any]])
            ?? []
        for layout in layouts {
            if let root = layout["root"] as? [String: Any] {
                collectTabTitles(node: root, into: &tabTitlesById)
            }
        }

        var byPaneKey: [String: TerminalLookupEntry] = [:]
        if let terminals = result["terminals"] as? [[String: Any]] {
            for term in terminals {
                guard let handle = term["handle"] as? String,
                      let tabId = term["tabId"] as? String,
                      let leafId = term["leafId"] as? String else { continue }
                let paneKey = "\(tabId):\(leafId)"
                let termTitle = term["title"] as? String
                let customTabTitle = tabTitlesById[tabId]
                let writable = (term["writable"] as? Bool) ?? true
                let connected = (term["connected"] as? Bool) ?? true
                let lastOutMs = term["lastOutputAt"] as? Double
                byPaneKey[paneKey] = TerminalLookupEntry(
                    handle: handle,
                    paneKey: paneKey,
                    tabTitle: customTabTitle,
                    terminalTitle: termTitle,
                    writable: writable,
                    connected: connected,
                    lastOutputAt: lastOutMs.map { Date(timeIntervalSince1970: $0 / 1000.0) }
                )
            }
        }
        return byPaneKey
    }

    private static func collectTabTitles(node: [String: Any], into map: inout [String: String]) {
        if let tabs = node["tabs"] as? [[String: Any]] {
            for tab in tabs {
                if let tabId = tab["tabId"] as? String, let title = tab["title"] as? String, !title.isEmpty {
                    map[tabId] = title
                }
                if let panes = tab["panes"] as? [String: Any] {
                    collectTabTitles(node: panes, into: &map)
                }
            }
        }
        if let children = node["children"] as? [[String: Any]] {
            for child in children {
                collectTabTitles(node: child, into: &map)
            }
        }
        if let first = node["first"] as? [String: Any] {
            collectTabTitles(node: first, into: &map)
        }
        if let second = node["second"] as? [String: Any] {
            collectTabTitles(node: second, into: &map)
        }
    }

    /// Smart attention classifier: prevents completed/acknowledgment agents ("All clear", "Done.")
    /// from flooding the Inbox `Needs reply` tab while reliably surfacing genuine questions, approvals, or unread alerts.
    public static func assistantNeedsReply(_ message: String?) -> Bool {
        guard let raw = message?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        // Strip URLs before checking for `?` query strings
        let withoutURLs = raw.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
        if withoutURLs.contains("?") {
            return true
        }
        let lower = withoutURLs.lowercased()
        let actionPhrases = [
            "want me to",
            "should i",
            "would you like",
            "do you want",
            "ready to merge",
            "ready to push",
            "ready to send",
            "ready for your",
            "go-ahead",
            "waiting on your",
            "waiting for your",
            "need your input",
            "needs your approval",
            "please confirm",
            "please approve",
            "please review",
            "let me know",
            "your call",
            "which option",
            "which approach",
            "confirm before"
        ]
        return actionPhrases.contains { lower.contains($0) }
    }

    private static let terminalEscapeRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "\u{001B}\\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\\\)|\u{001B}\\[[0-9;?]*[ -/]*[@-~]|\u{001B}[@-Z\\\\-_]"
    )

    /// Strips ANSI CSI/OSC escape codes, ASCII divider walls (`────`), and CLI status-bar chrome from raw terminal tail lines.
    public static func cleanTerminalTail(_ lines: [String]) -> String {
        let boxChars = CharacterSet(charactersIn: "─━═┌┐└┘├┤┬┴┼╭╮╰╯│┃┆┇┈┉┄┅-=~_ ")
        let chromeSnippets = [
            "press ctrl+c",
            "esc to interrupt",
            "? for shortcuts",
            "shift+tab to",
            "bypass permissions",
            "context left"
        ]

        var result: [String] = []
        var previousBlank = false

        for raw in lines {
            let noCR = raw.replacingOccurrences(of: "\r", with: "")
            let stripped: String
            if let regex = terminalEscapeRegex {
                let range = NSRange(location: 0, length: (noCR as NSString).length)
                stripped = regex.stringByReplacingMatches(in: noCR, range: range, withTemplate: "")
            } else {
                stripped = noCR
            }
            let trimmed = stripped.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                if !previousBlank && !result.isEmpty {
                    result.append("")
                    previousBlank = true
                }
                continue
            }

            // Skip pure divider/box-border lines (`────────`, `┌────────┐`)
            if trimmed.unicodeScalars.allSatisfy({ boxChars.contains($0) }) {
                continue
            }

            // Skip noisy footer status lines
            let lower = trimmed.lowercased()
            if chromeSnippets.contains(where: { lower.contains($0) }) {
                continue
            }

            var lineOut = stripped
            while let last = lineOut.last, last.isWhitespace {
                lineOut.removeLast()
            }
            result.append(lineOut)
            previousBlank = false
        }

        while result.last == "" { result.removeLast() }
        return result.joined(separator: "\n")
    }

    public static func parseSessions(
        worktrees: [[String: Any]],
        terminalIndex: [String: TerminalLookupEntry],
        now: Date = Date()
    ) -> [DiscoveredOrcaSession] {
        var sessions: [DiscoveredOrcaSession] = []
        let recentWindowSeconds: TimeInterval = 24 * 3600

        for wt in worktrees {
            let isArchived = (wt["isArchived"] as? Bool) ?? false
            if isArchived { continue }

            let agents = wt["agents"] as? [[String: Any]] ?? []
            guard !agents.isEmpty else { continue }

            let repoId = (wt["repoId"] as? String) ?? "unknown"
            let repoName = (wt["repo"] as? String) ?? "Orca"
            let worktreeId = (wt["worktreeId"] as? String) ?? repoId
            let worktreeName = (wt["displayName"] as? String) ?? "main"
            let path = (wt["path"] as? String) ?? ""
            let rawBranch = wt["branch"] as? String
            let branch = rawBranch?
                .replacingOccurrences(of: "refs/heads/", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let workspaceStatus = cleanText(wt["workspaceStatus"] as? String)
            let worktreeComment = cleanText(wt["comment"] as? String)
            let isPinned = (wt["isPinned"] as? Bool) ?? false
            let (linkedLabel, linkedUrl) = Self.extractLinkedWorkItem(from: wt)

            for agent in agents {
                guard let paneKey = agent["paneKey"] as? String else { continue }
                let termEntry = terminalIndex[paneKey]
                let harness = AgentHarness.fromOrcaAgentType(agent["agentType"] as? String)
                let rawState = (agent["state"] as? String ?? "done").lowercased()
                let prompt = cleanText(agent["prompt"] as? String)
                let lastAssistant = cleanText(agent["lastAssistantMessage"] as? String)
                let toolName = cleanText(agent["toolName"] as? String)
                let toolInput = cleanText(agent["toolInput"] as? String)
                let parentPaneKey = cleanText(agent["parentPaneKey"] as? String)
                let isInterrupted = (agent["interrupted"] as? Bool) ?? false

                let stateStartedMs = agent["stateStartedAt"] as? Double
                let stateStartedAt = stateStartedMs.map { Date(timeIntervalSince1970: $0 / 1000.0) }
                let updatedMs = (agent["updatedAt"] as? Double)
                    ?? stateStartedMs
                    ?? (wt["lastActivityAt"] as? Double)
                    ?? (now.timeIntervalSince1970 * 1000.0)
                let updatedAt = Date(timeIntervalSince1970: updatedMs / 1000.0)
                let isRecent = now.timeIntervalSince(updatedAt) <= recentWindowSeconds

                let agentUnread = (agent["unread"] as? Bool) ?? false

                let runState: AgentRunState
                let replyState: ReplyState
                switch rawState {
                case "working", "running":
                    runState = .working
                    replyState = .working
                case "permission", "blocked", "needs_approval":
                    runState = .blocked
                    replyState = .needsYourReply
                default:
                    // Never broadcast worktree-level `unread` onto old sibling tabs in the same repo;
                    // only flag Needs reply when THIS agent is unread/recent AND genuinely asks for input.
                    if isRecent && (agentUnread || assistantNeedsReply(lastAssistant)) {
                        runState = .waiting
                        replyState = .needsYourReply
                    } else {
                        runState = .done
                        replyState = .none
                    }
                }

                let title = resolveSessionTitle(
                    customTabTitle: termEntry?.tabTitle,
                    terminalTitle: termEntry?.terminalTitle,
                    taskTitle: agent["taskTitle"] as? String,
                    displayName: agent["displayName"] as? String,
                    prompt: prompt,
                    lastAssistantMessage: lastAssistant,
                    fallbackWorktree: worktreeName
                )

                let preview: String
                if runState == .working, let toolName {
                    if let toolInput, !toolInput.isEmpty {
                        preview = "Running \(toolName): \(cleanPreviewText(toolInput, maxLength: 90))"
                    } else {
                        preview = "Running \(toolName)…"
                    }
                } else if let lastAssistant, !lastAssistant.isEmpty {
                    preview = cleanPreviewText(lastAssistant, maxLength: 140)
                } else if let prompt, !prompt.isEmpty {
                    preview = "You: \(cleanPreviewText(prompt, maxLength: 130))"
                } else {
                    preview = "\(harness.displayName) in \(worktreeName)"
                }

                let formattedPrompt = prompt.map { $0.count >= 198 ? ($0 + "…") : $0 }

                sessions.append(DiscoveredOrcaSession(
                    id: "orca-pane-\(paneKey)",
                    projectId: repoId,
                    projectName: repoName,
                    worktreeId: worktreeId,
                    worktreeName: worktreeName,
                    path: path,
                    branch: (branch?.isEmpty == false) ? branch : nil,
                    paneKey: paneKey,
                    tabTitle: title,
                    harness: harness,
                    state: runState,
                    replyState: replyState,
                    isUnread: agentUnread || (runState == .blocked),
                    terminalHandle: termEntry?.handle,
                    isWritable: termEntry?.writable ?? false,
                    prompt: formattedPrompt,
                    lastAssistantMessage: lastAssistant,
                    toolName: toolName,
                    toolInput: toolInput,
                    preview: preview,
                    lastActivityAt: updatedAt,
                    workspaceStatus: workspaceStatus,
                    worktreeComment: worktreeComment,
                    stateStartedAt: stateStartedAt,
                    linkedIssueLabel: linkedLabel,
                    linkedIssueUrl: linkedUrl,
                    isPinned: isPinned,
                    parentPaneKey: parentPaneKey,
                    isInterrupted: isInterrupted
                ))
            }
        }

        return sessions.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            let lhsRank = lhs.state == .working || lhs.state == .blocked ? 2 : (lhs.replyState == .needsYourReply ? 1 : 0)
            let rhsRank = rhs.state == .working || rhs.state == .blocked ? 2 : (rhs.replyState == .needsYourReply ? 1 : 0)
            if lhsRank != rhsRank { return lhsRank > rhsRank }
            return lhs.lastActivityAt > rhs.lastActivityAt
        }
    }

    private static func extractLinkedWorkItem(from wt: [String: Any]) -> (String?, String?) {
        if let pr = wt["linkedPR"] as? [String: Any] {
            let num = (pr["number"] as? Int).map { "PR #\($0)" } ?? cleanText(pr["title"] as? String)
            return (num, cleanText(pr["url"] as? String))
        }
        if let linear = wt["linkedLinearIssue"] as? [String: Any] {
            let id = cleanText(linear["identifier"] as? String) ?? cleanText(linear["id"] as? String)
            return (id, cleanText(linear["url"] as? String))
        }
        if let linearStr = cleanText(wt["linkedLinearIssue"] as? String) {
            return (linearStr, linearStr.hasPrefix("http") ? linearStr : nil)
        }
        if let issue = wt["linkedIssue"] as? [String: Any] {
            let num = (issue["number"] as? Int).map { "#\($0)" } ?? cleanText(issue["title"] as? String)
            return (num, cleanText(issue["url"] as? String))
        }
        if let issueNum = wt["linkedIssue"] as? Int {
            return ("#\(issueNum)", nil)
        }
        if let mr = wt["linkedGitLabMR"] as? [String: Any] {
            let num = (mr["iid"] as? Int).map { "MR !\($0)" } ?? cleanText(mr["title"] as? String)
            return (num, cleanText(mr["url"] as? String))
        }
        return (nil, nil)
    }

    public static func resolveSessionTitle(
        customTabTitle: String?,
        terminalTitle: String?,
        taskTitle: String?,
        displayName: String?,
        prompt: String?,
        lastAssistantMessage: String? = nil,
        fallbackWorktree: String
    ) -> String {
        let candidates = [taskTitle, displayName, customTabTitle, terminalTitle]
        for raw in candidates {
            guard let cleaned = cleanSessionTitle(raw), !cleaned.isEmpty else { continue }
            let lower = cleaned.lowercased()
            if lower.hasPrefix("terminal ") || lower == "zsh" || lower == "bash" || lower == "fish" { continue }
            return cleaned
        }
        if let prompt {
            let collapsed = cleanPreviewText(prompt, maxLength: 56)
            if collapsed.count >= 12 {
                return collapsed
            }
        }
        if let lastAssistantMessage {
            let collapsed = cleanPreviewText(lastAssistantMessage, maxLength: 56)
            if !collapsed.isEmpty { return collapsed }
        }
        return fallbackWorktree
    }

    private static func cleanSessionTitle(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        s = s.replacingOccurrences(of: "^⚑\\s*\\d+\\s*needs you\\s*·\\s*", with: "", options: .regularExpression)
        for prefix in ["Antigravity CLI · ", "Antigravity CLI - ", "✳ ", "● ", "• ", "Claude Code · "] {
            if s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // Strip unmatched trailing bracket artifacts (e.g. truncated markdown link titles like "Vercel]")
        if s.hasSuffix("]") && !s.contains("[") {
            s = String(s.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s.isEmpty ? nil : s
    }

    private static func cleanText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Strips markdown noise (backticks, bold markers, markdown links, bare URLs, stray brackets) for clean 1-line previews.
    public static func cleanPreviewText(_ text: String, maxLength: Int) -> String {
        var s = text
        // Convert markdown links `[label](url)` -> `label`
        s = s.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]+\\)", with: "$1", options: .regularExpression)
        // Remove bare long URLs
        s = s.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
        // Strip inline markdown tokens
        s = s
            .replacingOccurrences(of: "```", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "### ", with: "")
            .replacingOccurrences(of: "## ", with: "")
            .replacingOccurrences(of: "# ", with: "")
        // Collapse whitespace
        var collapsed = s
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        // Strip unmatched trailing bracket fragments (e.g. from truncated markdown links)
        if collapsed.hasSuffix("]") && !collapsed.contains("[") {
            collapsed = String(collapsed.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if collapsed.count <= maxLength { return collapsed }
        return String(collapsed.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    public static func extractJSONObject(from output: String) -> [String: Any]? {
        guard let braceIdx = output.firstIndex(of: "{") else { return nil }
        let jsonSlice = String(output[braceIdx...])
        guard let data = jsonSlice.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }

    private static func extractErrorMessage(from output: String) -> String? {
        guard let json = extractJSONObject(from: output) else { return nil }
        if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
            return msg
        }
        if let msg = json["message"] as? String { return msg }
        return nil
    }

    private static let timedOutExitCode: Int32 = -2

    private typealias ProcessOutput = (exitCode: Int32, stdout: String, wasTruncated: Bool)

    private func runProcess(
        executable: String,
        arguments: [String],
        timeoutSeconds: Double? = nil,
        maxOutputBytes: Int? = nil
    ) async -> ProcessOutput {
        let effectiveTimeout = timeoutSeconds ?? self.commandTimeoutSeconds
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        if env["PATH"] == nil {
            env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
        }
        process.environment = env

        let outPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        let lifecycle = ProcessLifecycleGuard(process: process, reader: outPipe.fileHandleForReading)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let box = ProcessResumeBox(continuation)

                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + effectiveTimeout)
                timer.setEventHandler {
                    lifecycle.terminateAndClosePipe(escalateToKill: true)
                    box.resumeOnce(code: Self.timedOutExitCode, output: "", wasTruncated: false)
                }
                timer.resume()

                do {
                    try process.run()
                    try? outPipe.fileHandleForWriting.close()
                    if lifecycle.didCancelEarly {
                        timer.cancel()
                        lifecycle.terminateAndClosePipe(escalateToKill: true)
                        box.resumeOnce(code: Self.timedOutExitCode, output: "", wasTruncated: false)
                        return
                    }
                    // Drain stdout concurrently with optional byte cap so multi-MB diffs never bloat RAM.
                    DispatchQueue.global(qos: .utility).async {
                        let reader = outPipe.fileHandleForReading
                        var collected = Data()
                        var wasTruncated = false
                        if let cap = maxOutputBytes {
                            while collected.count < cap {
                                let chunk = (try? reader.read(upToCount: min(32_768, cap - collected.count))) ?? Data()
                                if chunk.isEmpty { break }
                                collected.append(chunk)
                            }
                            if collected.count >= cap {
                                wasTruncated = true
                                lifecycle.terminateAndClosePipe(escalateToKill: true)
                            }
                        } else {
                            collected = (try? reader.readToEnd()) ?? Data()
                        }
                        lifecycle.closeReader()
                        if !lifecycle.wasTerminated {
                            process.waitUntilExit()
                        }
                        timer.cancel()
                        let output = String(decoding: collected, as: UTF8.self)
                        let code: Int32 = lifecycle.wasTerminated && !wasTruncated
                            ? Self.timedOutExitCode
                            : (process.isRunning ? 0 : process.terminationStatus)
                        box.resumeOnce(code: code, output: output, wasTruncated: wasTruncated)
                    }
                } catch {
                    timer.cancel()
                    lifecycle.closeReader()
                    box.resumeOnce(code: -1, output: "", wasTruncated: false)
                }
            }
        } onCancel: {
            lifecycle.terminateAndClosePipe(escalateToKill: true)
        }
    }
}

private final class ProcessLifecycleGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private let reader: FileHandle
    private var readerClosed = false
    private var terminated = false

    init(process: Process, reader: FileHandle) {
        self.process = process
        self.reader = reader
    }

    var didCancelEarly: Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    var wasTerminated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    func closeReader() {
        lock.lock()
        let shouldClose = !readerClosed
        readerClosed = true
        lock.unlock()
        if shouldClose {
            try? reader.close()
        }
    }

    func terminateAndClosePipe(escalateToKill: Bool) {
        lock.lock()
        let firstTerminate = !terminated
        terminated = true
        let shouldClose = !readerClosed
        readerClosed = true
        let pid = process.isRunning ? process.processIdentifier : 0
        lock.unlock()

        if shouldClose {
            try? reader.close()
        }
        if firstTerminate && pid > 0 {
            process.terminate()
            if escalateToKill {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) { [process] in
                    if process.isRunning {
                        kill(pid, SIGKILL)
                    }
                }
            }
        }
    }
}

private final class ProcessResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<(exitCode: Int32, stdout: String, wasTruncated: Bool), Never>

    init(_ continuation: CheckedContinuation<(exitCode: Int32, stdout: String, wasTruncated: Bool), Never>) {
        self.continuation = continuation
    }

    func resumeOnce(code: Int32, output: String, wasTruncated: Bool) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        continuation.resume(returning: (code, output, wasTruncated))
    }
}
