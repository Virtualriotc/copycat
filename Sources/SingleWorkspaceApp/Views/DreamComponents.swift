import AppKit
import SingleWorkspaceCore
import SwiftUI

private enum CopycatBrandAsset {
    static let markImage: NSImage? = {
        if let url = Bundle.main.url(forResource: "CopycatMark", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        if let url = Bundle.module.url(forResource: "CopycatMark", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return nil
    }()
}

/// Tactile press button style (Emil Kowalski `scale(0.97)` on press, strong ease-out, Reduce Motion aware).
struct DreamPressButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1.0)
            .opacity(configuration.isPressed ? 0.90 : 1.0)
            .animation(reduceMotion ? nil : DreamMotion.micro, value: configuration.isPressed)
    }
}

/// Authentic macOS behind-window translucent sidebar vibrancy (Linear / Apple Mail / Things framing).
struct NativeSidebarVibrancy: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
    }
}

/// Crisp high-contrast vermilion arc spinner (replaces low-contrast native grey mini ProgressView in Dark Mode).
struct CopycatSpinner: View {
    var size: CGFloat = 12
    @Environment(\.dream) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    var body: some View {
        Circle()
            .trim(from: 0.08, to: 0.78)
            .stroke(p.accent, style: StrokeStyle(lineWidth: max(1.4, size * 0.14), lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(rotating ? 360 : 0))
            .onAppear {
                guard !reduceMotion else { return }
                rotating = false
                withAnimation(.linear(duration: 0.72).repeatForever(autoreverses: false)) {
                    rotating = true
                }
            }
            .onDisappear {
                rotating = false
            }
    }
}

/// Geometric cat head shape fallback for CopycatMark.
private struct CopycatHeadShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let cx = rect.midX
        let cy = rect.midY
        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: cx + nx * w, y: cy - ny * h)
        }

        var path = Path()
        path.move(to: pt(0.0, 0.25))
        path.addCurve(to: pt(0.25, 0.46), control1: pt(0.11, 0.25), control2: pt(0.18, 0.40))
        path.addQuadCurve(to: pt(0.37, 0.42), control: pt(0.33, 0.52))
        path.addCurve(to: pt(0.45, 0.04), control1: pt(0.43, 0.30), control2: pt(0.46, 0.18))
        path.addCurve(to: pt(0.0, -0.40), control1: pt(0.45, -0.22), control2: pt(0.26, -0.40))
        path.addCurve(to: pt(-0.45, 0.04), control1: pt(-0.26, -0.40), control2: pt(-0.45, -0.22))
        path.addCurve(to: pt(-0.37, 0.42), control1: pt(-0.46, 0.18), control2: pt(-0.43, 0.30))
        path.addQuadCurve(to: pt(-0.25, 0.46), control: pt(-0.33, 0.52))
        path.addCurve(to: pt(0.0, 0.25), control1: pt(-0.18, 0.40), control2: pt(-0.11, 0.25))
        path.closeSubpath()
        return path
    }
}

/// Quirky Copycat brand mark rendered from the bundled Nano Banana sculptural emblem (with vector fallback).
struct CopycatMark: View {
    var size: CGFloat = 20
    @Environment(\.dream) private var p

    var body: some View {
        if let nsImg = CopycatBrandAsset.markImage {
            Image(nsImage: nsImg)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .strokeBorder(p.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08), lineWidth: 0.75)
                )
                .accessibilityHidden(true)
        } else {
            CopycatHeadShape()
                .fill(p.accent.gradient)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

/// 20-22pt rounded source tile with consistent stroke and color vocabulary.
struct SourceTile: View {
    let source: SourceKind
    var harness: AgentHarness? = nil
    var size: CGFloat = 22
    @Environment(\.dream) private var p

    private var iconName: String {
        switch source {
        case .orca:
            switch harness {
            case .claude: "sparkle"
            case .codex: "terminal"
            case .antigravity: "cpu"
            case .opencode: "chevron.left.forwardslash.chevron.right"
            default: "waveform.path.ecg"
            }
        case .teams: "bubble.left.and.text.bubble.right.fill"
        case .outlook: "envelope.fill"
        case .whatsapp: "phone.bubble.fill"
        case .gmail: "envelope.open.fill"
        }
    }

    private var glyphColor: Color {
        switch source {
        case .orca:
            harness == .claude ? p.brandClaude : p.brandOrca
        case .teams: p.brandTeams
        case .outlook: p.brandOutlook
        case .whatsapp: p.brandWhatsApp
        case .gmail: p.brandGmail
        }
    }

    var body: some View {
        Image(systemName: iconName)
            .font(.system(size: size * 0.52, weight: .medium))
            .foregroundStyle(glyphColor)
            .frame(width: size, height: size)
            .background(p.appBg)
            .clipShape(RoundedRectangle(cornerRadius: max(4, size * 0.27), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: max(4, size * 0.27), style: .continuous)
                    .strokeBorder(p.line, lineWidth: 1)
            )
    }
}

/// Semantic agent status glyph (properly resets pulse when state transitions).
struct StatusGlyph: View {
    let state: AgentRunState
    var size: CGFloat = 11
    @Environment(\.dream) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        ZStack {
            switch state {
            case .waiting:
                Circle().fill(p.accent)
            case .working:
                Circle().strokeBorder(p.accent, lineWidth: 1.5)
                HalfCircleRight()
                    .fill(p.accent)
                    .padding(1.5)
                    .opacity(breathing ? 0.38 : 1.0)
                    .onAppear {
                        breathing = false
                        guard !reduceMotion else { return }
                        withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                            breathing = true
                        }
                    }
            case .blocked:
                Circle().strokeBorder(p.accent, lineWidth: 1.5)
            case .later:
                Circle().stroke(p.faint, style: StrokeStyle(lineWidth: 1.4, dash: [2.2, 2.0]))
            case .queued:
                Circle().strokeBorder(p.faint, lineWidth: 1.4)
            case .done:
                Circle().fill(p.faint)
            }
        }
        .frame(width: size, height: size)
        .id(state)
    }
}

private struct HalfCircleRight: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.midY),
            radius: min(rect.width, rect.height) / 2,
            startAngle: .degrees(-90),
            endAngle: .degrees(90),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

/// Crisp inline mono keycap (`⌘K`, `E`, `L`, `Z`, `ESC`).
struct KeycapBadge: View {
    let key: String
    var highlighted: Bool = false
    @Environment(\.dream) private var p

    var body: some View {
        Text(key)
            .font(DreamFont.mono(10, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(highlighted ? p.primaryButtonFg : p.dim)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(highlighted ? p.primaryButtonBg : p.wash)
            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(highlighted ? p.primaryButtonBg : p.lineStrong, lineWidth: 1)
            )
    }
}

/// Deterministic subtle architectural initials avatar.
struct AvatarCircle: View {
    let name: String
    var isUser: Bool = false
    var size: CGFloat = 22
    var tint: Color? = nil
    @Environment(\.dream) private var p

    private static let lightGrounds: [Color] = [
        Color(hex: 0xE2E6F3),
        Color(hex: 0xDCEAE5),
        Color(hex: 0xF1E4DA),
        Color(hex: 0xEAE4F2),
        Color(hex: 0xDCE7EE),
        Color(hex: 0xECE7DC)
    ]

    private static let darkGrounds: [Color] = [
        Color(hex: 0x2B3040),
        Color(hex: 0x263532),
        Color(hex: 0x3A302B),
        Color(hex: 0x332D3D),
        Color(hex: 0x27333A),
        Color(hex: 0x36332B)
    ]

    private var initials: String {
        let parts = name.split(separator: " ")
        if parts.count >= 2 {
            return "\(parts[0].prefix(1))\(parts[1].prefix(1))".uppercased()
        }
        return String(name.prefix(2)).uppercased()
    }

    private var bg: Color {
        if isUser { return p.isDark ? p.dim : Color(hex: 0x3B3D44) }
        if let tint { return tint.opacity(p.isDark ? 0.22 : 0.14) }
        let hash = abs(name.lowercased().unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) })
        let grounds = p.isDark ? Self.darkGrounds : Self.lightGrounds
        return grounds[hash % grounds.count]
    }

    private var fg: Color {
        if isUser { return p.isDark ? p.appBg : .white }
        if let tint { return tint }
        return p.text
    }

    var body: some View {
        Text(initials)
            .font(DreamFont.mono(size * 0.38, weight: .medium))
            .foregroundStyle(fg)
            .frame(width: size, height: size)
            .background(bg)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(tint?.opacity(p.isDark ? 0.32 : 0.22) ?? p.line, lineWidth: 1))
    }
}

/// Small circular icon button with tactile press + hover affordance.
struct CircleActionButton: View {
    let icon: String
    let tooltip: String
    var isActive: Bool = false
    var activeColor: Color? = nil
    var hoverColor: Color? = nil
    let action: () -> Void
    @Environment(\.dream) private var p
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isActive ? (activeColor ?? p.accent) : (hovered ? (hoverColor ?? p.text) : p.dim))
                .frame(width: 27, height: 27)
                .background(hovered ? p.washStrong : (isActive ? p.wash : Color.clear))
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(hovered ? p.lineStrong : p.line, lineWidth: 1))
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.94))
        .onHover { isHovering in
            withAnimation(DreamMotion.micro) { hovered = isHovering }
        }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}

/// Rich message prose renderer supporting:
/// - Clickable Markdown & bare HTTP(S) URLs (opening in default browser)
/// - Inline Markdown (**bold**, *italic*, `code`)
/// - Fenced code blocks (` ```lang ... ``` `) with 1-click Copy button
/// - Collapsible Outlook quoted-reply chains (`On ... wrote:` / `-----Original Message-----`)
struct RichMessageBodyView: View {
    let rawText: String
    var fontSize: CGFloat = 13.5
    var lineSpacing: CGFloat = 4.8
    var collapseQuotes: Bool = false

    @Environment(\.dream) private var p
    @State private var showQuoted = false

    private enum Block: Identifiable {
        case prose(id: Int, text: String)
        case code(id: Int, language: String?, code: String)

        var id: Int {
            switch self {
            case .prose(let id, _), .code(let id, _, _): id
            }
        }
    }

    var body: some View {
        let split = collapseQuotes ? Self.splitQuotedReply(rawText) : (main: rawText, quoted: nil)
        let mainBlocks = Self.parseBlocks(split.main)

        VStack(alignment: .leading, spacing: 10) {
            ForEach(mainBlocks) { block in
                switch block {
                case .prose(_, let text):
                    Text(Self.attributedProse(text, linkColor: p.accentText))
                        .font(DreamFont.sans(fontSize))
                        .lineSpacing(lineSpacing)
                        .foregroundStyle(p.text.opacity(0.93))
                        .tint(p.accentText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code(_, let lang, let code):
                    CodeBlockCard(language: lang, code: code)
                }
            }

            if let quoted = split.quoted, !quoted.isEmpty {
                Button {
                    withAnimation(DreamMotion.snappy) { showQuoted.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10, weight: .bold))
                        Text(showQuoted ? "Hide quoted text" : "Show quoted text")
                            .font(DreamFont.sans(11.5, weight: .medium))
                    }
                    .foregroundStyle(p.dim)
                    .padding(.horizontal, 9)
                    .frame(height: 23)
                    .background(p.wash)
                    .clipShape(Capsule())
                }
                .buttonStyle(DreamPressButtonStyle())

                if showQuoted {
                    Text(quoted)
                        .font(DreamFont.sans(12.5))
                        .lineSpacing(4)
                        .foregroundStyle(p.faint)
                        .textSelection(.enabled)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(p.appSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.lineSubtle, lineWidth: 1))
                }
            }
        }
    }

    private static let quotedReplyRegexes: [NSRegularExpression] = [
        "(?m)^-{3,}\\s*Original Message\\s*-{3,}",
        "(?m)^On\\s.+wrote:\\s*$",
        "(?m)^From:\\s+.+\\n{1,2}(?:Sent|Date):\\s+.+",
        "(?m)^Von:\\s+.+\\n{1,2}(?:Gesendet|Datum):\\s+.+"
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static func splitQuotedReply(_ text: String) -> (main: String, quoted: String?) {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var earliest: String.Index? = nil
        for regex in quotedReplyRegexes {
            if let match = regex.firstMatch(in: text, range: fullRange),
               let r = Range(match.range, in: text) {
                if earliest == nil || r.lowerBound < earliest! {
                    earliest = r.lowerBound
                }
            }
        }
        guard let cut = earliest, cut > text.startIndex else {
            return (text, nil)
        }
        let mainPart = String(text[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        let quotedPart = String(text[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mainPart.isEmpty else { return (text, nil) }
        return (mainPart, quotedPart)
    }

    private static func parseBlocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        let lines = text.components(separatedBy: .newlines)
        var proseLines: [String] = []
        var codeLines: [String] = []
        var codeLang: String? = nil
        var inCode = false
        var idx = 0

        func flushProse() {
            let joined = proseLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.prose(id: idx, text: joined))
                idx += 1
            }
            proseLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Ignore single-line triple-backtick inline spans like ```let x = 1``` so they don't swallow the rest of the message.
            let isSingleLineInlineFence = !inCode && trimmed.count > 3 && trimmed.hasPrefix("```") && trimmed.hasSuffix("```")
            if trimmed.hasPrefix("```") && !isSingleLineInlineFence {
                if inCode {
                    blocks.append(.code(id: idx, language: codeLang, code: codeLines.joined(separator: "\n")))
                    idx += 1
                    codeLines.removeAll(keepingCapacity: true)
                    codeLang = nil
                    inCode = false
                } else {
                    flushProse()
                    let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    codeLang = lang.isEmpty ? nil : lang
                    inCode = true
                }
            } else if inCode {
                codeLines.append(line)
            } else {
                proseLines.append(line)
            }
        }
        if inCode && !codeLines.isEmpty {
            blocks.append(.code(id: idx, language: codeLang, code: codeLines.joined(separator: "\n")))
        } else {
            flushProse()
        }
        return blocks
    }

    private static let linkDetector: NSDataDetector? = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    private static func attributedProse(_ text: String, linkColor: Color) -> AttributedString {
        // Parse inline markdown (bold, italic, inline code, [label](url)) while preserving single newlines
        var attr: AttributedString
        if let parsed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace,
                failurePolicy: .returnPartiallyParsedIfPossible
            )
        ) {
            attr = parsed
        } else {
            attr = AttributedString(text)
        }

        // Auto-link ONLY explicit bare http(s):// URLs outside inline code runs
        // (never turn filenames like README.md, deploy.sh, or Copycat.app into external http:// links).
        let plain = String(attr.characters)
        if let detector = Self.linkDetector, plain.contains("://") {
            let ns = plain as NSString
            let matches = detector.matches(in: plain, range: NSRange(location: 0, length: ns.length))
            for m in matches {
                guard let url = m.url, (url.scheme == "https" || url.scheme == "http"),
                      let strRange = Range(m.range, in: plain),
                      let lower = AttributedString.Index(strRange.lowerBound, within: attr),
                      let upper = AttributedString.Index(strRange.upperBound, within: attr) else {
                    continue
                }
                let matchedLower = plain[strRange].lowercased()
                guard matchedLower.hasPrefix("https://") || matchedLower.hasPrefix("http://") else {
                    continue
                }
                let touchesInlineCode = attr[lower..<upper].runs.contains {
                    $0.inlinePresentationIntent?.contains(.code) == true
                }
                if !touchesInlineCode && attr[lower..<upper].link == nil {
                    attr[lower..<upper].link = url
                }
            }
        }

        // Strip any untrusted Markdown link schemes (file://, smb://, ssh://, etc.) and style safe links cleanly
        for run in attr.runs {
            guard let link = run.link else { continue }
            if SafeURL.isAllowedProseLink(link) {
                attr[run.range].foregroundColor = linkColor
                attr[run.range].underlineStyle = .single
            } else {
                attr[run.range].link = nil
            }
        }
        return attr
    }
}

private struct CodeBlockCard: View {
    let language: String?
    let code: String
    @Environment(\.dream) private var p
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language?.uppercased() ?? "CODE")
                    .font(DreamFont.mono(9.5, weight: .medium))
                    .tracking(0.7)
                    .foregroundStyle(Color(hex: 0x969BA4))
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        await MainActor.run { copied = false }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5))
                        Text(copied ? "Copied" : "Copy")
                            .font(DreamFont.sans(11))
                    }
                    .foregroundStyle(copied ? Color(hex: 0x7BC47F) : Color(hex: 0xC1C5CC))
                }
                .buttonStyle(DreamPressButtonStyle())
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Color(hex: 0x1D1F24))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(DreamFont.mono(11.5))
                    .lineSpacing(4)
                    .foregroundStyle(Color(hex: 0xEDEEF0))
                    .textSelection(.enabled)
                    .padding(12)
            }
            .background(Color(hex: 0x15171B))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.line, lineWidth: 1))
    }
}
