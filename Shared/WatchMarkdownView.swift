import SwiftUI

struct MessageContent {
    enum Part {
        case text(MarkdownBlock, AttributedString?)
        case image(Int)
    }
    private(set) var images: [ThreadImage]
    private(set) var parts: [Part] = []

    init(_ markdown: String, attachments: [ThreadImage], isExpanded: Bool) {
        images = attachments
        // Represent multiple uploads with one tile. Swiping reveals the rest.
        if !images.isEmpty { parts.append(.image(0)) }
        for block in MarkdownBlock.parse(markdown, maxBlocks: isExpanded ? 250 : 4) {
            let raw: String
            switch block {
            case .code:
                parts.append(.text(block, nil))
                continue
            case .heading(_, let text), .paragraph(let text), .bullet(let text), .numbered(_, let text):
                raw = text
            }
            guard raw.contains("![") else {
                parts.append(.text(block, nil))
                continue
            }

            // Foundation understands escaping, encoded paths, linked images and inline code.
            let attributed = Self.inlineAttributed(raw)
            var start = attributed.startIndex
            var previous: URL?
            for run in attributed.runs {
                guard let url = run.imageURL else { previous = nil; continue }
                let alt = String(attributed[run.range].characters).replacingOccurrences(of: "\u{FFFC}", with: "")
                guard let image = ThreadImage.markdown(url, alt: alt) else { continue }
                if start < run.range.lowerBound {
                    appendText(block, attributed[start..<run.range.lowerBound])
                }
                if previous != url {
                    parts.append(.image(images.count))
                    images.append(image)
                }
                previous = url
                start = run.range.upperBound
            }
            if start < attributed.endIndex { appendText(block, attributed[start...]) }
        }
    }

    private mutating func appendText(_ block: MarkdownBlock, _ slice: AttributedSubstring) {
        guard let first = slice.characters.firstIndex(where: { !$0.isWhitespace }),
              let last = slice.characters.lastIndex(where: { !$0.isWhitespace }) else { return }
        var text = AttributedString(slice[first...last])
        // Unsupported images show only their alt text, with no external load.
        text.imageURL = nil
        parts.append(.text(block, text))
    }

    static func inlineAttributed(_ raw: String) -> AttributedString {
        let cleaned = Self.cleanLinksForWatch(raw)
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if var attr = try? AttributedString(markdown: cleaned, options: options) {
            // Ensure inline links are tinted T3 blue rather than default system blue.
            for run in attr.runs where run.link != nil {
                attr[run.range].foregroundColor = T3Theme.primary
            }
            return attr
        }
        return AttributedString(cleaned)
    }

    /// Simplifies local file:// markdown links like `[Models.swift](/abs/path)` to `Models.swift`
    /// so watchOS doesn't try to open desktop file paths.
    static func cleanLinksForWatch(_ text: String) -> String {
        guard text.contains("](") else { return text }
        var result = text
        let pattern = #"(?<!!)\[([^\]]+)\]\((file://[^)]+|/[^)]+)\)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "`$1`")
        }
        return result
    }
}

/// Lightweight native SwiftUI Markdown renderer tuned for watchOS readability and speed.
struct WatchMarkdownView<Preview: View>: View {
    let markdown: String
    let attachments: [ThreadImage]
    let isExpanded: Bool
    let onToggle: () -> Void
    @ViewBuilder let preview: ([ThreadImage], Int) -> Preview

    private let textColor = T3Theme.foreground

    var body: some View {
        let content = MessageContent(markdown, attachments: attachments, isExpanded: isExpanded)
        if content.images.isEmpty {
            // Keep individual paragraphs readable when SwiftUI groups a button label.
            blocks(count: content.parts.count) {
                ForEach(Array(content.parts.enumerated()), id: \.offset) { _, part in
                    if case .text(let block, let attributed) = part {
                        blockView(block, attributed: attributed)
                            .accessibilityAction(named: Text(isExpanded ? "Collapse message" : "Expand message"), onToggle)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggle)
        } else {
            blocks(count: content.parts.count) {
                ForEach(Array(content.parts.enumerated()), id: \.offset) { _, part in
                    switch part {
                    case .text(let block, let attributed):
                        Button(action: onToggle) {
                            blockView(block, attributed: attributed)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    case .image(let index):
                        preview(content.images, index)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // Offscreen lazy stacks estimate their height again during refreshes. Measure
    // short messages up front so those estimates cannot move controls below them.
    @ViewBuilder
    private func blocks<Content: View>(count: Int, @ViewBuilder content: () -> Content) -> some View {
        if count <= 16 {
            VStack(alignment: .leading, spacing: 5, content: content)
        } else {
            LazyVStack(alignment: .leading, spacing: 5, content: content)
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, attributed: AttributedString?) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(attributed ?? MessageContent.inlineAttributed(text))
                .font(level <= 2 ? .footnote.weight(.bold) : .caption.weight(.bold))
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)

        case .paragraph(let text):
            Text(attributed ?? MessageContent.inlineAttributed(text))
                .font(.footnote)
                .foregroundStyle(textColor.opacity(0.92))
                .lineLimit(isExpanded ? nil : 5)
                .fixedSize(horizontal: false, vertical: true)

        case .bullet(let text):
            HStack(alignment: .top, spacing: 5) {
                Text("•")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(T3Theme.secondary)
                Text(attributed ?? MessageContent.inlineAttributed(text))
                    .font(.footnote)
                    .foregroundStyle(textColor.opacity(0.92))
                    .lineLimit(isExpanded ? nil : 4)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .numbered(let prefix, let text):
            HStack(alignment: .top, spacing: 4) {
                Text(prefix)
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(T3Theme.secondary)
                Text(attributed ?? MessageContent.inlineAttributed(text))
                    .font(.footnote)
                    .foregroundStyle(textColor.opacity(0.92))
                    .lineLimit(isExpanded ? nil : 4)
                    .fixedSize(horizontal: false, vertical: true)
            }

        case .code(let content):
            Text(content)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(T3Theme.foreground.opacity(0.9))
                .lineLimit(isExpanded ? nil : 6)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(T3Theme.screen, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(T3Theme.borderSubtle, lineWidth: 1)
                )
        }
    }
}

enum MarkdownBlock: Equatable {
    case heading(Int, String)
    case paragraph(String)
    case bullet(String)
    case numbered(String, String)
    case code(String)

    static func parse(_ input: String, maxBlocks: Int = 40) -> [MarkdownBlock] {
        let lines = input.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var blocks: [MarkdownBlock] = []
        var paragraphLines: [String] = []
        var inCodeFence = false
        var codeLines: [String] = []

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let joined = paragraphLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            paragraphLines.removeAll(keepingCapacity: true)
            if !joined.isEmpty {
                blocks.append(.paragraph(joined))
            }
        }

        for rawLine in lines {
            if blocks.count >= maxBlocks { break }
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                if inCodeFence {
                    let code = codeLines.joined(separator: "\n")
                    codeLines.removeAll(keepingCapacity: true)
                    inCodeFence = false
                    if !code.isEmpty {
                        blocks.append(.code(code))
                    }
                } else {
                    flushParagraph()
                    inCodeFence = true
                }
                continue
            }

            if inCodeFence {
                codeLines.append(line)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            // Headings: #, ##, ###
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                if hashes.count >= 1 && hashes.count <= 4 {
                    let rest = trimmed.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
                    if !rest.isEmpty {
                        flushParagraph()
                        blocks.append(.heading(hashes.count, rest))
                        continue
                    }
                }
            }

            // Bullet list: - item or * item
            if (trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ")) && trimmed.count > 2 {
                flushParagraph()
                let content = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !content.isEmpty {
                    blocks.append(.bullet(content))
                }
                continue
            }

            // Numbered list: 1. item
            if let dotIndex = trimmed.firstIndex(of: "."),
               dotIndex > trimmed.startIndex,
               trimmed.distance(from: trimmed.startIndex, to: dotIndex) <= 3,
               trimmed[..<dotIndex].allSatisfy(\.isNumber) {
                let afterDot = trimmed.index(after: dotIndex)
                if afterDot < trimmed.endIndex && trimmed[afterDot] == " " {
                    flushParagraph()
                    let prefix = String(trimmed[...dotIndex])
                    let content = String(trimmed[trimmed.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
                    if !content.isEmpty {
                        blocks.append(.numbered(prefix, content))
                    }
                    continue
                }
            }

            paragraphLines.append(trimmed)
        }

        if inCodeFence && !codeLines.isEmpty && blocks.count < maxBlocks {
            blocks.append(.code(codeLines.joined(separator: "\n")))
        } else if blocks.count < maxBlocks {
            flushParagraph()
        }

        return blocks
    }
}
