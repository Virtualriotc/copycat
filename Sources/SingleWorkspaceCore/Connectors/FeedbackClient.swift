import Foundation

public enum FeedbackCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case bug
    case idea
    case uxPolish

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .bug: return "Bug"
        case .idea: return "Idea"
        case .uxPolish: return "UX Polish"
        }
    }

    public var iconName: String {
        switch self {
        case .bug: return "ladybug"
        case .idea: return "sparkles"
        case .uxPolish: return "wand.and.stars"
        }
    }

    public var titlePrefix: String {
        switch self {
        case .bug: return "[Bug]"
        case .idea: return "[Idea]"
        case .uxPolish: return "[UX]"
        }
    }

    public var placeholder: String {
        switch self {
        case .bug:
            return "What broke, and what did you expect to happen?"
        case .idea:
            return "What would make Copycat 10x better for your workflow?"
        case .uxPolish:
            return "Which screen, shortcut, or detail felt slightly off?"
        }
    }
}

public struct FeedbackDiagnostics: Equatable, Codable, Sendable {
    public let macOSVersion: String
    public let appVersion: String
    public let arch: String
    public let memoryMB: Int
    public let activeScreen: String

    public init(
        macOSVersion: String,
        appVersion: String,
        arch: String,
        memoryMB: Int,
        activeScreen: String
    ) {
        self.macOSVersion = macOSVersion
        self.appVersion = appVersion
        self.arch = arch
        self.memoryMB = memoryMB
        self.activeScreen = activeScreen
    }

    public var compactSummary: String {
        "macOS \(macOSVersion) · Copycat \(appVersion) (\(arch)) · \(memoryMB) MB · \(activeScreen)"
    }

    public var markdownFooter: String {
        """
        ---
        **Diagnostics** *(auto-attached, zero private data)*
        - **App:** Copycat \(appVersion) (\(arch))
        - **OS:** macOS \(macOSVersion)
        - **Memory:** ~\(memoryMB) MB footprint
        - **Screen:** \(activeScreen)
        """
    }
}

public struct FeedbackSubmission: Equatable, Sendable {
    public let category: FeedbackCategory
    public let title: String
    public let body: String
    public let includeDiagnostics: Bool
    public let diagnostics: FeedbackDiagnostics

    public init(
        category: FeedbackCategory,
        title: String,
        body: String,
        includeDiagnostics: Bool,
        diagnostics: FeedbackDiagnostics
    ) {
        self.category = category
        self.title = title
        self.body = body
        self.includeDiagnostics = includeDiagnostics
        self.diagnostics = diagnostics
    }
}

public enum FeedbackDeliveryRoute: Equatable, Sendable {
    case relay(URL)
    case ghCLI(executable: String, targetRepo: String, isPrivateRepo: Bool)
    case githubWebFallback

    public var isPrivate: Bool {
        switch self {
        case .relay: return true
        case .ghCLI(_, _, let isPrivateRepo): return isPrivateRepo
        case .githubWebFallback: return false
        }
    }

    public var badgeLabel: String {
        switch self {
        case .relay: return "Private · maintainers only"
        case .ghCLI(_, _, true): return "Private · via gh CLI"
        case .ghCLI(_, _, false): return "Public GitHub Issue · via gh"
        case .githubWebFallback: return "Public GitHub Issue"
        }
    }

    public var headerSubtitle: String {
        if isPrivate {
            return "Sent privately to the Copycat maintainers — never posted publicly."
        }
        return "Filed publicly on GitHub Issues — avoid including private or company details."
    }

    public var submitButtonLabel: String {
        switch self {
        case .relay: return "Send Privately"
        case .ghCLI(_, _, true): return "Send Privately"
        case .ghCLI(_, _, false): return "File Public Issue"
        case .githubWebFallback: return "Open Public Issue ↗"
        }
    }
}

public enum FeedbackSubmitResult: Equatable, Sendable {
    case submittedDirectly(issueURL: URL?, issueNumber: Int?, isPrivate: Bool)
    case openedInBrowser(url: URL)
    case failed(String)
}

/// Zero-bloat, privacy-safe in-app feedback dispatcher targeting `Virtualriotc/copycat` GitHub Issues.
/// Delivery ladder:
/// 1. Optional HTTPS relay endpoint (zero GitHub account required; secrets stay server-side).
/// 2. Local authenticated `gh` CLI (`gh issue create`, ~1s direct submit with no browser popup).
/// 3. Pre-filled GitHub Issue URL fallback (always available, zero setup).
public actor FeedbackClient {
    public static let repoSlug = AppUpdater.repoSlug
    public static let clientHeaderName = "X-Copycat-Client"
    public static let clientHeaderValue = "copycat-macos"
    private static let ghCandidates = [
        "/opt/homebrew/bin/gh",
        "/usr/local/bin/gh",
        "/usr/bin/gh"
    ]

    private let session: URLSession
    private var cachedGHAuth: (path: String?, checkedAt: Date)?

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 25
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - Pure Unit-Testable Helpers

    public static func isTrustedRelayURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return false }
        if scheme == "https" { return true }
        if scheme == "http" && (host == "localhost" || host == "127.0.0.1") { return true }
        return false
    }

    /// Produces a crisp GitHub Issue title even when the user leaves the optional title field blank.
    public static func resolvedTitle(explicitTitle: String, body: String, category: FeedbackCategory) -> String {
        let trimmedExplicit = explicitTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSubject: String
        if !trimmedExplicit.isEmpty {
            rawSubject = trimmedExplicit
        } else {
            let firstLine = body
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? "User feedback"
            if firstLine.count <= 72 {
                rawSubject = firstLine
            } else {
                let prefix = String(firstLine.prefix(69)).trimmingCharacters(in: .whitespaces)
                rawSubject = "\(prefix)…"
            }
        }
        if rawSubject.hasPrefix("[") {
            return rawSubject
        }
        return "\(category.titlePrefix) \(rawSubject)"
    }

    public static func buildIssueBody(_ submission: FeedbackSubmission) -> String {
        let trimmedBody = submission.body.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [String] = [
            "**Category:** \(submission.category.label)",
            trimmedBody
        ]
        if submission.includeDiagnostics {
            sections.append(submission.diagnostics.markdownFooter)
        }
        return sections.joined(separator: "\n\n")
    }

    public static func buildPreFilledGitHubIssueURL(
        _ submission: FeedbackSubmission,
        repoSlug: String = repoSlug
    ) -> URL? {
        let title = resolvedTitle(explicitTitle: submission.title, body: submission.body, category: submission.category)
        var body = buildIssueBody(submission)
        // Keep query length safely under browser/NSWorkspace URL limits
        if body.count > 4_000 {
            body = String(body.prefix(3_980)) + "\n\n*(truncated for URL length)*"
        }
        var comps = URLComponents(string: "https://github.com/\(repoSlug)/issues/new")
        comps?.queryItems = [
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "body", value: body)
        ]
        return comps?.url
    }

    public static func parseIssueURLAndNumber(from output: String) -> (url: URL, number: Int?)? {
        for token in output.components(separatedBy: .whitespacesAndNewlines) {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,;()[]<>\"'"))
            guard cleaned.hasPrefix("https://github.com/"),
                  cleaned.contains("/issues/"),
                  let url = SafeURL.httpURL(from: cleaned) else { continue }
            let num = Int(url.lastPathComponent)
            return (url, num)
        }
        return nil
    }

    // MARK: - Route Detection & Submission

    public func detectBestRoute(
        configuredRelayURL: String? = nil,
        configuredPrivateRepo: String? = nil
    ) async -> FeedbackDeliveryRoute {
        if let raw = configuredRelayURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let url = URL(string: raw),
           Self.isTrustedRelayURL(url) {
            return .relay(url)
        }
        if let ghPath = await authenticatedGHPath() {
            if let priv = configuredPrivateRepo?.trimmingCharacters(in: .whitespacesAndNewlines),
               priv.contains("/"), !priv.isEmpty {
                return .ghCLI(executable: ghPath, targetRepo: priv, isPrivateRepo: true)
            }
            return .ghCLI(executable: ghPath, targetRepo: Self.repoSlug, isPrivateRepo: false)
        }
        return .githubWebFallback
    }

    public func submit(_ submission: FeedbackSubmission, route: FeedbackDeliveryRoute) async -> FeedbackSubmitResult {
        let trimmedBody = submission.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = submission.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty || !trimmedTitle.isEmpty else {
            return .failed("Write a short note before sending feedback.")
        }

        let title = Self.resolvedTitle(explicitTitle: trimmedTitle, body: trimmedBody, category: submission.category)
        let body = Self.buildIssueBody(submission)

        switch route {
        case .relay(let relayURL):
            return await submitViaRelay(url: relayURL, category: submission.category, title: title, body: body)

        case .ghCLI(let ghPath, let targetRepo, let isPrivateRepo):
            return await submitViaGHCLI(executable: ghPath, repoSlug: targetRepo, isPrivate: isPrivateRepo, title: title, body: body)

        case .githubWebFallback:
            guard let url = Self.buildPreFilledGitHubIssueURL(submission) else {
                return .failed("Could not construct GitHub Issue URL.")
            }
            return .openedInBrowser(url: url)
        }
    }

    // MARK: - Private Delivery Implementations

    public static func buildRelayRequest(
        url: URL,
        category: FeedbackCategory,
        title: String,
        body: String
    ) -> URLRequest? {
        guard isTrustedRelayURL(url) else { return nil }
        let payload: [String: Any] = [
            "category": category.rawValue,
            "title": title,
            "body": body
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Copycat-Feedback/1.1", forHTTPHeaderField: "User-Agent")
        req.setValue(clientHeaderValue, forHTTPHeaderField: clientHeaderName)
        req.httpBody = jsonData
        return req
    }

    private func submitViaRelay(url: URL, category: FeedbackCategory, title: String, body: String) async -> FeedbackSubmitResult {
        guard Self.isTrustedRelayURL(url) else {
            return .failed("Feedback relay URL must use HTTPS.")
        }
        guard let req = Self.buildRelayRequest(url: url, category: category, title: title, body: body) else {
            return .failed("Could not encode feedback payload.")
        }

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return .failed("Invalid response from feedback server.")
            }
            if http.statusCode == 429 {
                return .failed("Too many feedback notes sent recently — please try again in a few minutes.")
            }
            guard (200..<300).contains(http.statusCode) else {
                let errMsg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
                return .failed(errMsg ?? "Feedback server returned HTTP \(http.statusCode).")
            }
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let issueNum = obj?["number"] as? Int
            // Never expose a private inbox URL to clients; only return the safe receipt number.
            return .submittedDirectly(issueURL: nil, issueNumber: issueNum, isPrivate: true)
        } catch {
            return .failed("Couldn't reach feedback server: \(error.localizedDescription)")
        }
    }

    private func submitViaGHCLI(executable: String, repoSlug: String, isPrivate: Bool, title: String, body: String) async -> FeedbackSubmitResult {
        let res = await runProcess(
            executable: executable,
            arguments: ["issue", "create", "--repo", repoSlug, "--title", title, "--body", body],
            timeout: 25
        )
        guard res.exitCode == 0 else {
            let detail = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(detail.isEmpty ? "gh issue create failed (exit \(res.exitCode))." : String(detail.prefix(180)))
        }
        let parsed = Self.parseIssueURLAndNumber(from: res.stdout)
        return .submittedDirectly(issueURL: parsed?.url, issueNumber: parsed?.number, isPrivate: isPrivate)
    }

    private func authenticatedGHPath() async -> String? {
        if let cached = cachedGHAuth, Date().timeIntervalSince(cached.checkedAt) < 600 {
            return cached.path
        }
        let fm = FileManager.default
        guard let bin = Self.ghCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            cachedGHAuth = (nil, Date())
            return nil
        }
        let check = await runProcess(executable: bin, arguments: ["auth", "status"], timeout: 5)
        let resolved = check.exitCode == 0 ? bin : nil
        cachedGHAuth = (resolved, Date())
        return resolved
    }

    private func runProcess(executable: String, arguments: [String], timeout: Double) async -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        return await withCheckedContinuation { continuation in
            let box = FeedbackProcessBox(continuation)
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                if process.isRunning { process.terminate() }
                try? outPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForReading.close()
                box.resumeOnce(code: -2, out: "", err: "Timed out")
            }
            timer.resume()

            do {
                try process.run()
                try? outPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()
                DispatchQueue.global(qos: .utility).async {
                    let group = DispatchGroup()
                    let collector = FeedbackPipeCollector()

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let d = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                        try? outPipe.fileHandleForReading.close()
                        collector.setOut(d)
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let d = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                        try? errPipe.fileHandleForReading.close()
                        collector.setErr(d)
                        group.leave()
                    }
                    group.wait()
                    process.waitUntilExit()
                    timer.cancel()
                    let (outData, errData) = collector.take()
                    box.resumeOnce(
                        code: process.terminationStatus,
                        out: String(decoding: outData, as: UTF8.self),
                        err: String(decoding: errData, as: UTF8.self)
                    )
                }
            } catch {
                timer.cancel()
                box.resumeOnce(code: -1, out: "", err: error.localizedDescription)
            }
        }
    }
}

private final class FeedbackProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let continuation: CheckedContinuation<(exitCode: Int32, stdout: String, stderr: String), Never>

    init(_ continuation: CheckedContinuation<(exitCode: Int32, stdout: String, stderr: String), Never>) {
        self.continuation = continuation
    }

    func resumeOnce(code: Int32, out: String, err: String) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        continuation.resume(returning: (code, out, err))
    }
}

private final class FeedbackPipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()

    func setOut(_ d: Data) {
        lock.lock()
        out = d
        lock.unlock()
    }

    func setErr(_ d: Data) {
        lock.lock()
        err = d
        lock.unlock()
    }

    func take() -> (Data, Data) {
        lock.lock()
        defer { lock.unlock() }
        return (out, err)
    }
}
