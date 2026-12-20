import CryptoKit
import Foundation

public enum AppUpdateStrategy: Equatable, Sendable {
    case localGitRebuild(repoPath: String)
    case releaseZip(downloadURL: URL, checksumURL: URL?, assetName: String)
    case openBrowser(url: URL)

    public var isOneClickInstallable: Bool {
        switch self {
        case .localGitRebuild, .releaseZip: return true
        case .openBrowser: return false
        }
    }

    public var primaryActionLabel: String {
        switch self {
        case .localGitRebuild, .releaseZip: return "Update & Relaunch"
        case .openBrowser: return "View on GitHub ↗"
        }
    }
}

public struct AppUpdateInfo: Identifiable, Equatable, Sendable {
    /// Stable identifier (release tag like `v0.4.1` or commit SHA) used for "Skip this update".
    public let id: String
    public let badgeLabel: String
    public let title: String
    public let subtitle: String
    public let headlines: [String]
    public let strategy: AppUpdateStrategy
    public let htmlURL: URL

    public init(
        id: String,
        badgeLabel: String,
        title: String,
        subtitle: String,
        headlines: [String],
        strategy: AppUpdateStrategy,
        htmlURL: URL
    ) {
        self.id = id
        self.badgeLabel = badgeLabel
        self.title = title
        self.subtitle = subtitle
        self.headlines = headlines
        self.strategy = strategy
        self.htmlURL = htmlURL
    }
}

public enum AppUpdateProgress: Equatable, Sendable {
    case checking
    case pulling
    case building
    case downloading
    case verifying
    case installing
    case relaunching

    public var label: String {
        switch self {
        case .checking: return "Checking GitHub…"
        case .pulling: return "Pulling latest from GitHub…"
        case .building: return "Building Copycat.app (~35s)…"
        case .downloading: return "Downloading update…"
        case .verifying: return "Verifying SHA-256 checksum…"
        case .installing: return "Installing Copycat.app…"
        case .relaunching: return "Relaunching Copycat…"
        }
    }
}

public enum AppUpdateCheckResult: Equatable, Sendable {
    case available(AppUpdateInfo)
    case upToDate(currentLabel: String)
    case skipped(id: String)
    case failed(String)
}

public enum AppUpdateError: LocalizedError, Equatable, Sendable {
    case dirtyWorkingTree
    case nonMainBranch(String)
    case untrustedDownloadHost
    case checksumMismatch
    case commandFailed(String)
    case invalidBundle

    public var errorDescription: String? {
        switch self {
        case .dirtyWorkingTree:
            return "Your local Copycat repo has uncommitted changes — commit or stash them before auto-updating."
        case .nonMainBranch(let branch):
            return "Your local Copycat repo is on branch '\(branch)' instead of 'main' — switch to main to auto-update."
        case .untrustedDownloadHost:
            return "Blocked update download from an untrusted host."
        case .checksumMismatch:
            return "Downloaded archive failed SHA-256 checksum verification."
        case .commandFailed(let detail):
            return detail
        case .invalidBundle:
            return "Update package did not contain a valid Copycat.app executable."
        }
    }
}

/// Pure native, zero-bloat GitHub updater for Copycat (`Virtualriotc/copycat`).
/// Uses ETag-cached `URLSession` checks (0 MB idle overhead) and supports both:
/// 1. Local git clone fast-forward pull + `./scripts/bundle-app.sh` rebuild, and
/// 2. Prebuilt GitHub Release `.zip` download + SHA-256 verification + atomic swap.
public actor AppUpdater {
    public static let repoSlug = "Virtualriotc/copycat"
    public static let repoWebURL = URL(string: "https://github.com/\(repoSlug)")!
    public static let releasesWebURL = URL(string: "https://github.com/\(repoSlug)/releases")!

    private let session: URLSession
    private var releaseETag: String?
    private var cachedReleaseData: Data?
    private var mainCommitETag: String?
    private var cachedMainCommitData: Data?

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 120
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - Pure Unit-Testable Helpers

    public static func currentArch() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "arm64"
        #endif
    }

    /// Semantic version comparison (`"v0.4.1"` > `"0.4.0"`). Ignores leading `v` and pre-release/build metadata.
    public static func isNewerSemVer(_ candidate: String, than current: String) -> Bool {
        func parts(_ raw: String) -> [Int] {
            var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.hasPrefix("v") || clean.hasPrefix("V") {
                clean.removeFirst()
            }
            if let cut = clean.firstIndex(where: { $0 == "-" || $0 == "+" }) {
                clean = String(clean[..<cut])
            }
            return clean.split(separator: ".").map { Int($0) ?? 0 }
        }
        let a = parts(candidate)
        let b = parts(current)
        let count = max(a.count, b.count)
        guard count > 0 else { return false }
        for idx in 0..<count {
            let av = idx < a.count ? a[idx] : 0
            let bv = idx < b.count ? b[idx] : 0
            if av != bv { return av > bv }
        }
        return false
    }

    /// Strictly allows HTTPS downloads from official GitHub release hosts only.
    public static func isTrustedGitHubDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        if host == "github.com" || host == "api.github.com" || host == "codeload.github.com" {
            return true
        }
        return host.hasSuffix(".githubusercontent.com")
    }

    /// Parses `shasum -a 256` output (`<64-hex>  <filename>`) for an exact asset filename.
    public static func parseSHA256Sums(_ text: String, forAsset assetName: String) -> String? {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let pieces = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard pieces.count == 2 else { continue }
            let hash = String(pieces[0]).lowercased()
            let file = String(pieces[1]).trimmingCharacters(in: CharacterSet(charactersIn: "* "))
            if hash.count == 64,
               hash.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }),
               (file == assetName || URL(fileURLWithPath: file).lastPathComponent == assetName) {
                return hash
            }
        }
        return nil
    }

    /// Detects a valid local Copycat git checkout either directly containing `Copycat.app` or from a saved path.
    public static func detectLocalGitRepo(bundleURL: URL, savedRepoPath: String? = nil) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if bundleURL.pathExtension.lowercased() == "app" {
            candidates.append(bundleURL.deletingLastPathComponent().path)
        }
        if let saved = savedRepoPath?.trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty {
            candidates.append(saved)
        }
        for dir in candidates {
            let gitEntry = (dir as NSString).appendingPathComponent(".git")
            let bundler = (dir as NSString).appendingPathComponent("scripts/bundle-app.sh")
            let pkg = (dir as NSString).appendingPathComponent("Package.swift")
            if fm.fileExists(atPath: gitEntry) && fm.isExecutableFile(atPath: bundler) && fm.fileExists(atPath: pkg) {
                return dir
            }
        }
        return nil
    }

    public struct ParsedRelease: Equatable, Sendable {
        public let tag: String
        public let notes: [String]
        public let htmlURL: URL
        public let zipURL: URL?
        public let zipName: String?
        public let checksumURL: URL?
    }

    public static func parseLatestReleaseResponse(data: Data, arch: String = currentArch()) -> ParsedRelease? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["draft"] as? Bool) != true,
              (json["prerelease"] as? Bool) != true,
              let tag = (json["tag_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tag.isEmpty else {
            return nil
        }
        let htmlURL = (json["html_url"] as? String).flatMap(SafeURL.httpURL(from:)) ?? releasesWebURL
        let rawBody = (json["body"] as? String) ?? ""
        let notes = rawBody
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("---") }
            .map { line -> String in
                var s = line
                for prefix in ["- ", "* ", "• "] where s.hasPrefix(prefix) {
                    s = String(s.dropFirst(prefix.count))
                }
                return s.trimmingCharacters(in: .whitespaces)
            }
            .filter { !$0.isEmpty }

        let assets = json["assets"] as? [[String: Any]] ?? []
        var bestZip: (url: URL, name: String, score: Int)?
        var checksumURL: URL?

        for asset in assets {
            guard let name = asset["name"] as? String,
                  let dlStr = asset["browser_download_url"] as? String,
                  let dlURL = URL(string: dlStr),
                  isTrustedGitHubDownloadURL(dlURL) else { continue }
            let lower = name.lowercased()
            if lower == "sha256sums.txt" || lower.hasSuffix("sha256sums.txt") {
                checksumURL = dlURL
            } else if lower.hasSuffix(".zip") && lower.contains("copycat") {
                var score = 1
                if lower.contains(arch.lowercased()) { score += 5 }
                if lower.contains("macos") { score += 2 }
                if bestZip == nil || score > bestZip!.score {
                    bestZip = (dlURL, name, score)
                }
            }
        }

        return ParsedRelease(
            tag: tag,
            notes: Array(notes.prefix(4)),
            htmlURL: htmlURL,
            zipURL: bestZip?.url,
            zipName: bestZip?.name,
            checksumURL: checksumURL
        )
    }

    public struct ParsedCompare: Equatable, Sendable {
        public let status: String
        public let aheadBy: Int
        public let latestSHA: String
        public let headlines: [String]
        public let htmlURL: URL
    }

    public static func parseCompareResponse(data: Data, fallbackURL: URL = repoWebURL) -> ParsedCompare? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = json["status"] as? String,
              let aheadBy = json["ahead_by"] as? Int else {
            return nil
        }
        let htmlURL = (json["html_url"] as? String).flatMap(SafeURL.httpURL(from:)) ?? fallbackURL
        let commits = json["commits"] as? [[String: Any]] ?? []
        let latestSHA = (commits.last?["sha"] as? String) ?? ""
        let headlines = commits.reversed().compactMap { entry -> String? in
            guard let commitObj = entry["commit"] as? [String: Any],
                  let msg = commitObj["message"] as? String else { return nil }
            let firstLine = msg.components(separatedBy: .newlines).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return firstLine.isEmpty ? nil : firstLine
        }
        return ParsedCompare(
            status: status,
            aheadBy: aheadBy,
            latestSHA: latestSHA,
            headlines: Array(headlines.prefix(4)),
            htmlURL: htmlURL
        )
    }

    // MARK: - Live GitHub Check (ETag-Cached, Zero Idle Overhead)

    public func checkForUpdates(
        currentVersion: String,
        currentCommit: String?,
        bundleURL: URL,
        savedRepoPath: String?,
        skippedId: String?,
        force: Bool
    ) async -> AppUpdateCheckResult {
        let arch = Self.currentArch()
        let localRepoPath = Self.detectLocalGitRepo(bundleURL: bundleURL, savedRepoPath: savedRepoPath)
        let runningInsideLocalRepo = localRepoPath != nil
            && bundleURL.pathExtension.lowercased() == "app"
            && bundleURL.deletingLastPathComponent().path == localRepoPath

        let shortLocal = currentCommit.map { String($0.prefix(7)) }
        let currentLabel = shortLocal.map { "\(currentVersion) · \($0)" } ?? currentVersion

        // 1. Check latest GitHub Release (works for both DMG/ZIP users and local builders)
        var newerRelease: ParsedRelease?
        if let releaseData = await fetchGitHubJSON(
            urlString: "https://api.github.com/repos/\(Self.repoSlug)/releases/latest",
            etag: force ? nil : releaseETag,
            cached: cachedReleaseData
        ) {
            releaseETag = releaseData.etag ?? releaseETag
            cachedReleaseData = releaseData.data
            if let parsed = Self.parseLatestReleaseResponse(data: releaseData.data, arch: arch),
               Self.isNewerSemVer(parsed.tag, than: currentVersion) {
                newerRelease = parsed
            }
        }

        // 2. Check `main` branch head (catches continuous improvements pushed between tagged releases!)
        var mainUpdate: (sha: String, aheadBy: Int, headlines: [String], htmlURL: URL)?
        var mainCheckError: String?
        if let mainData = await fetchGitHubJSON(
            urlString: "https://api.github.com/repos/\(Self.repoSlug)/commits/main",
            etag: force ? nil : mainCommitETag,
            cached: cachedMainCommitData
        ) {
            mainCommitETag = mainData.etag ?? mainCommitETag
            cachedMainCommitData = mainData.data
            if let json = try? JSONSerialization.jsonObject(with: mainData.data) as? [String: Any],
               let remoteSHA = json["sha"] as? String, !remoteSHA.isEmpty {
                let commitObj = json["commit"] as? [String: Any]
                let firstLine = (commitObj?["message"] as? String)?
                    .components(separatedBy: .newlines).first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Latest updates on main"
                let commitHTML = (json["html_url"] as? String).flatMap(SafeURL.httpURL(from:)) ?? Self.repoWebURL

                if let currentCommit, !currentCommit.isEmpty {
                    if currentCommit.lowercased() != remoteSHA.lowercased() {
                        // Compare local build commit -> main so local ahead-of-origin dev builds never false-trigger!
                        if let cmpResp = await fetchGitHubJSON(
                            urlString: "https://api.github.com/repos/\(Self.repoSlug)/compare/\(currentCommit)...main",
                            etag: nil,
                            cached: nil
                        ), let cmp = Self.parseCompareResponse(data: cmpResp.data, fallbackURL: commitHTML) {
                            if cmp.aheadBy > 0 && (cmp.status == "ahead" || cmp.status == "diverged") {
                                let sha = cmp.latestSHA.isEmpty ? remoteSHA : cmp.latestSHA
                                let lines = cmp.headlines.isEmpty ? [firstLine] : cmp.headlines
                                mainUpdate = (sha, cmp.aheadBy, lines, cmp.htmlURL)
                            }
                        }
                    }
                } else if localRepoPath != nil {
                    // Older local build before CopycatBuildCommit existed -> check local git HEAD vs remoteSHA
                    if let localHead = await readLocalGitHead(repoPath: localRepoPath!),
                       localHead.lowercased() != remoteSHA.lowercased() {
                        if let cmpResp = await fetchGitHubJSON(
                            urlString: "https://api.github.com/repos/\(Self.repoSlug)/compare/\(localHead)...main",
                            etag: nil,
                            cached: nil
                        ), let cmp = Self.parseCompareResponse(data: cmpResp.data, fallbackURL: commitHTML),
                           cmp.aheadBy > 0 && (cmp.status == "ahead" || cmp.status == "diverged") {
                            mainUpdate = (remoteSHA, cmp.aheadBy, cmp.headlines.isEmpty ? [firstLine] : cmp.headlines, cmp.htmlURL)
                        }
                    }
                }
            }
        } else {
            mainCheckError = "Could not reach GitHub to check for updates"
        }

        // 3. Pick the best actionable update for this installation
        let chosen: AppUpdateInfo? = {
            // Prebuilt app outside a git repo: prefer fast verified GitHub Release ZIP when available
            if !runningInsideLocalRepo, let rel = newerRelease, let zipURL = rel.zipURL, let zipName = rel.zipName {
                return AppUpdateInfo(
                    id: rel.tag,
                    badgeLabel: rel.tag,
                    title: "Copycat \(rel.tag) is ready",
                    subtitle: "Downloads verified release archive and relaunches cleanly.",
                    headlines: rel.notes.isEmpty ? ["Latest Copycat release from GitHub"] : rel.notes,
                    strategy: .releaseZip(downloadURL: zipURL, checksumURL: rel.checksumURL, assetName: zipName),
                    htmlURL: rel.htmlURL
                )
            }

            // Local git clone (e.g. `<repo>/Copycat.app` or remembered clone): 1-click pull & rebuild directly from `main`
            if let repoPath = localRepoPath, let main = mainUpdate {
                let shortSHA = String(main.sha.prefix(7))
                let countWord = main.aheadBy == 1 ? "1 new update" : "\(main.aheadBy) new updates"
                return AppUpdateInfo(
                    id: main.sha,
                    badgeLabel: "\(countWord) · \(shortSHA)",
                    title: "Update available on main",
                    subtitle: "Pulls origin/main (fast-forward), rebuilds Copycat.app, and relaunches.",
                    headlines: main.headlines,
                    strategy: .localGitRebuild(repoPath: repoPath),
                    htmlURL: main.htmlURL
                )
            }

            // Tagged release with ZIP even if local repo matched main
            if let rel = newerRelease {
                let strategy: AppUpdateStrategy = {
                    if let zipURL = rel.zipURL, let zipName = rel.zipName {
                        return .releaseZip(downloadURL: zipURL, checksumURL: rel.checksumURL, assetName: zipName)
                    }
                    return .openBrowser(url: rel.htmlURL)
                }()
                return AppUpdateInfo(
                    id: rel.tag,
                    badgeLabel: rel.tag,
                    title: "Copycat \(rel.tag) is ready",
                    subtitle: strategy.isOneClickInstallable
                        ? "Downloads verified release archive and relaunches cleanly."
                        : "Open GitHub Releases to download the latest build.",
                    headlines: rel.notes.isEmpty ? ["Latest Copycat release from GitHub"] : rel.notes,
                    strategy: strategy,
                    htmlURL: rel.htmlURL
                )
            }

            // Non-clone build with newer commits on main (no release ZIP yet): show honest browser link
            if let main = mainUpdate {
                let shortSHA = String(main.sha.prefix(7))
                let countWord = main.aheadBy == 1 ? "1 new update" : "\(main.aheadBy) new updates"
                return AppUpdateInfo(
                    id: main.sha,
                    badgeLabel: "\(countWord) · \(shortSHA)",
                    title: "Newer build on GitHub",
                    subtitle: "View the latest changes on GitHub or pull in your local clone.",
                    headlines: main.headlines,
                    strategy: .openBrowser(url: main.htmlURL),
                    htmlURL: main.htmlURL
                )
            }

            return nil
        }()

        if let chosen {
            if !force, let skippedId, skippedId == chosen.id {
                return .skipped(id: chosen.id)
            }
            return .available(chosen)
        }

        if let mainCheckError, newerRelease == nil {
            return .failed(mainCheckError)
        }
        return .upToDate(currentLabel: currentLabel)
    }

    // MARK: - Safe 1-Click Install & Relaunch

    public func installUpdate(
        _ update: AppUpdateInfo,
        currentBundleURL: URL,
        onProgress: @escaping @Sendable (AppUpdateProgress) async -> Void
    ) async -> Result<URL, AppUpdateError> {
        switch update.strategy {
        case .openBrowser:
            return .failure(.commandFailed("Open GitHub to download this update."))

        case .localGitRebuild(let repoPath):
            return await installViaLocalGitRebuild(
                repoPath: repoPath,
                currentBundleURL: currentBundleURL,
                onProgress: onProgress
            )

        case .releaseZip(let downloadURL, let checksumURL, let assetName):
            return await installViaReleaseZip(
                downloadURL: downloadURL,
                checksumURL: checksumURL,
                assetName: assetName,
                currentBundleURL: currentBundleURL,
                onProgress: onProgress
            )
        }
    }

    /// Spawns a detached helper process to relaunch `appURL` right after the current Copycat instance exits cleanly.
    public static func scheduleDetachedRelaunch(of appURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Pass path strictly as positional argument $1 (never shell-interpolated).
        proc.arguments = ["-c", "sleep 0.7 && open -n \"$1\"", "_", appURL.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
    }

    // MARK: - Private Install Paths

    private func installViaLocalGitRebuild(
        repoPath: String,
        currentBundleURL: URL,
        onProgress: @escaping @Sendable (AppUpdateProgress) async -> Void
    ) async -> Result<URL, AppUpdateError> {
        let gitBin = "/usr/bin/git"
        // 1. Verify current branch is `main`
        let branchRes = await runCommand(executable: gitBin, arguments: ["-C", repoPath, "rev-parse", "--abbrev-ref", "HEAD"], timeout: 10)
        let branch = branchRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard branchRes.exitCode == 0, branch == "main" else {
            return .failure(.nonMainBranch(branch.isEmpty ? "detached" : branch))
        }

        // 2. Verify working tree has zero uncommitted changes (never clobber local work)
        let statusRes = await runCommand(executable: gitBin, arguments: ["-C", repoPath, "status", "--porcelain"], timeout: 10)
        guard statusRes.exitCode == 0,
              statusRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.dirtyWorkingTree)
        }

        // 3. Fast-forward pull origin/main
        await onProgress(.pulling)
        let pullRes = await runCommand(executable: gitBin, arguments: ["-C", repoPath, "pull", "--ff-only", "origin", "main"], timeout: 60)
        guard pullRes.exitCode == 0 else {
            let msg = pullRes.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.commandFailed(msg.isEmpty ? "git pull --ff-only failed" : "git pull failed: \(msg.prefix(160))"))
        }

        // 4. Rebuild Copycat.app cleanly
        await onProgress(.building)
        let bundleScript = (repoPath as NSString).appendingPathComponent("scripts/bundle-app.sh")
        let buildRes = await runCommand(executable: "/bin/bash", arguments: [bundleScript], timeout: 360)
        guard buildRes.exitCode == 0 else {
            let msg = (buildRes.stderr.isEmpty ? buildRes.stdout : buildRes.stderr)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = msg.components(separatedBy: .newlines).suffix(2).joined(separator: " ")
            return .failure(.commandFailed(tail.isEmpty ? "Release build failed" : "Build failed: \(tail.prefix(180))"))
        }

        let builtAppURL = URL(fileURLWithPath: repoPath).appendingPathComponent("Copycat.app")
        let builtExec = builtAppURL.appendingPathComponent("Contents/MacOS/Copycat").path
        guard FileManager.default.isExecutableFile(atPath: builtExec) else {
            return .failure(.invalidBundle)
        }

        // 5. If the user launched from `/Applications/Copycat.app` (outside the git clone), copy the fresh bundle there atomically!
        let targetURL: URL
        if currentBundleURL.pathExtension.lowercased() == "app",
           currentBundleURL.standardizedFileURL != builtAppURL.standardizedFileURL {
            await onProgress(.installing)
            let tempCopy = FileManager.default.temporaryDirectory
                .appendingPathComponent("copycat-update-\(UUID().uuidString)")
                .appendingPathComponent("Copycat.app")
            do {
                try FileManager.default.createDirectory(at: tempCopy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: builtAppURL, to: tempCopy)
                _ = try FileManager.default.replaceItemAt(currentBundleURL, withItemAt: tempCopy)
                try? FileManager.default.removeItem(at: tempCopy.deletingLastPathComponent())
                targetURL = currentBundleURL
            } catch {
                try? FileManager.default.removeItem(at: tempCopy.deletingLastPathComponent())
                return .failure(.commandFailed("Built successfully, but could not replace \(currentBundleURL.path): \(error.localizedDescription)"))
            }
        } else {
            targetURL = builtAppURL
        }

        await onProgress(.relaunching)
        return .success(targetURL)
    }

    private func installViaReleaseZip(
        downloadURL: URL,
        checksumURL: URL?,
        assetName: String,
        currentBundleURL: URL,
        onProgress: @escaping @Sendable (AppUpdateProgress) async -> Void
    ) async -> Result<URL, AppUpdateError> {
        guard Self.isTrustedGitHubDownloadURL(downloadURL) else {
            return .failure(.untrustedDownloadHost)
        }
        guard currentBundleURL.pathExtension.lowercased() == "app" else {
            return .failure(.invalidBundle)
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("copycat-release-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            await onProgress(.downloading)

            var dlReq = URLRequest(url: downloadURL)
            dlReq.setValue("Copycat-Updater/1.0", forHTTPHeaderField: "User-Agent")
            let (tmpFile, response) = try await session.download(for: dlReq)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let finalURL = http.url, Self.isTrustedGitHubDownloadURL(finalURL) else {
                return .failure(.commandFailed("Download failed from GitHub Releases"))
            }

            let zipPath = stagingDir.appendingPathComponent(assetName)
            try FileManager.default.moveItem(at: tmpFile, to: zipPath)

            // Verify SHA-256 against SHA256SUMS.txt whenever present on the release
            if let checksumURL, Self.isTrustedGitHubDownloadURL(checksumURL) {
                await onProgress(.verifying)
                var sumReq = URLRequest(url: checksumURL)
                sumReq.setValue("Copycat-Updater/1.0", forHTTPHeaderField: "User-Agent")
                let (sumData, sumResp) = try await session.data(for: sumReq)
                if let sumHTTP = sumResp as? HTTPURLResponse,
                   (200..<300).contains(sumHTTP.statusCode),
                   let sumText = String(data: sumData, encoding: .utf8),
                   let expected = Self.parseSHA256Sums(sumText, forAsset: assetName) {
                    let actual = try Self.sha256Hex(ofFileAt: zipPath)
                    guard actual == expected else {
                        return .failure(.checksumMismatch)
                    }
                }
            }

            await onProgress(.installing)
            let extractDir = stagingDir.appendingPathComponent("extracted")
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            let unzipRes = await runCommand(
                executable: "/usr/bin/ditto",
                arguments: ["-x", "-k", zipPath.path, extractDir.path],
                timeout: 60
            )
            guard unzipRes.exitCode == 0 else {
                return .failure(.commandFailed("Could not unpack release archive"))
            }

            let unpackedApp = extractDir.appendingPathComponent("Copycat.app")
            let unpackedExec = unpackedApp.appendingPathComponent("Contents/MacOS/Copycat").path
            guard FileManager.default.isExecutableFile(atPath: unpackedExec) else {
                return .failure(.invalidBundle)
            }

            _ = try FileManager.default.replaceItemAt(currentBundleURL, withItemAt: unpackedApp)
            await onProgress(.relaunching)
            return .success(currentBundleURL)
        } catch {
            return .failure(.commandFailed("Update install failed: \(error.localizedDescription)"))
        }
    }

    private static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func fetchGitHubJSON(
        urlString: String,
        etag: String?,
        cached: Data?
    ) async -> (data: Data, etag: String?)? {
        guard let url = URL(string: urlString), Self.isTrustedGitHubDownloadURL(url) else { return nil }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Copycat-Updater/1.0", forHTTPHeaderField: "User-Agent")
        if let etag, cached != nil {
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse else {
            return nil
        }
        if http.statusCode == 304, let cached {
            return (cached, etag)
        }
        guard (200..<300).contains(http.statusCode) else { return nil }
        let nextETag = http.value(forHTTPHeaderField: "ETag")
        return (data, nextETag)
    }

    private func readLocalGitHead(repoPath: String) async -> String? {
        let res = await runCommand(executable: "/usr/bin/git", arguments: ["-C", repoPath, "rev-parse", "HEAD"], timeout: 5)
        guard res.exitCode == 0 else { return nil }
        let sha = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.count >= 7 ? sha : nil
    }

    private func runCommand(executable: String, arguments: [String], timeout: Double) async -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        let defaultPath = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(existing):\(defaultPath)"
        } else {
            env["PATH"] = defaultPath
        }
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe

        return await withCheckedContinuation { continuation in
            let box = UpdaterProcessBox(continuation)
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                if process.isRunning { process.terminate() }
                try? outPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForReading.close()
                box.resumeOnce(code: -2, out: "", err: "Command timed out")
            }
            timer.resume()

            do {
                try process.run()
                try? outPipe.fileHandleForWriting.close()
                try? errPipe.fileHandleForWriting.close()
                DispatchQueue.global(qos: .utility).async {
                    let group = DispatchGroup()
                    let collector = UpdaterPipeCollector()

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                        try? outPipe.fileHandleForReading.close()
                        collector.setStdout(data)
                        group.leave()
                    }

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let data = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                        try? errPipe.fileHandleForReading.close()
                        collector.setStderr(data)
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

private final class UpdaterProcessBox: @unchecked Sendable {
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

private final class UpdaterPipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()

    func setStdout(_ data: Data) {
        lock.lock()
        stdoutData = data
        lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock()
        stderrData = data
        lock.unlock()
    }

    func take() -> (Data, Data) {
        lock.lock()
        defer { lock.unlock() }
        return (stdoutData, stderrData)
    }
}
