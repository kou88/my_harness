import Foundation

/// Splits selectable prose around tables and optional assistant image embeds.
enum AIMarkdownContent {
    enum Alignment: Equatable, Sendable {
        case leading
        case center
        case trailing
    }

    struct Table: Equatable, Sendable {
        let headers: [String]
        let alignments: [Alignment]
        let rows: [[String]]
    }

    struct ImageEmbed: Equatable, Sendable {
        enum Source: Hashable, Sendable {
            case remote(URL)
            case base64(String)
        }

        let alt: String
        let source: Source

        static let byteLimit = 5 * 1024 * 1024
        static let mimeTypes: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/gif", "image/avif", "image/heic"]

        init?(alt: String, destination: Substring) {
            self.alt = alt
            if destination.hasPrefix("data:") {
                guard let separator = destination.range(of: ";base64,"),
                      Self.mimeTypes.contains(String(destination[..<separator.lowerBound].dropFirst("data:".count))) else { return nil }
                let payload = destination[separator.upperBound...]
                guard !payload.isEmpty, payload.utf8.count <= (Self.byteLimit + 2) / 3 * 4 else { return nil }
                source = .base64(String(payload))
            } else {
                guard destination.utf8.count <= 8192,
                      let url = URL(string: String(destination)),
                      url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
                      url.port == nil || url.port == 443,
                      let host = url.host()?.lowercased(), host.contains("."),
                      let tld = host.split(separator: ".").last, tld.allSatisfy(\.isLetter),
                      !["localhost", "local", "internal", "lan", "home", "arpa", "onion"].contains(tld),
                      !host.hasSuffix("."), !host.contains(":") else { return nil }
                source = .remote(url)
            }
        }
    }

    struct Part: Identifiable, Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case markdown(String)
            case table(Table)
            case image(ImageEmbed)
        }

        let id: Int
        let kind: Kind
    }

    static func parse(_ source: String, embedsImages: Bool = false) -> [Part] {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var parts: [Part] = []
        var markdownLines: [String] = []
        var index = 0

        func append(_ kind: Part.Kind) {
            parts.append(Part(id: parts.count, kind: kind))
        }

        func flushMarkdown() {
            guard !markdownLines.isEmpty else { return }
            let markdown = markdownLines.joined(separator: "\n")
                .trimmingCharacters(in: .newlines)
            if !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                for part in fragments(markdown, embedsImages: embedsImages) { append(part.kind) }
            }
            markdownLines.removeAll(keepingCapacity: true)
        }

        while index < lines.count {
            if let parsed = table(in: lines, at: index) {
                flushMarkdown()
                append(.table(parsed.table))
                index = parsed.nextIndex
            } else {
                markdownLines.append(lines[index])
                index += 1
            }
        }
        flushMarkdown()
        return parts
    }

    // Fenced code is separated upstream. Consume escapes and backtick runs
    // before image syntax so even an unfinished streamed code span stays inert.
    private static let tokenPattern = try! NSRegularExpression(
        pattern: #"""
        ^(?:\x20{4}|\t).* | \\. | (`+) |
        !\[((?:\\.|[^\]\\\r\n]){0,512})\]\([\x20\t]*
        (
            data:image/[a-z]+;base64,[A-Za-z0-9+/=]+
            | <?(?:[^\s()<>]++|\([^()\s]*\))++>?
        )
        (?:[\x20\t]+(?:"[^"\r\n]*"|'[^'\r\n]*'))?[\x20\t]*\)
        """#,
        options: [.allowCommentsAndWhitespace, .anchorsMatchLines]
    )

    static func fragments(_ text: String, embedsImages: Bool) -> [Part] {
        let original = [Part(id: 0, kind: .markdown(text))]
        guard embedsImages, text.contains("![") else { return original }
        var result: [Part] = []
        var cursor = text.startIndex
        var codeTicks = 0

        func appendText(until end: String.Index) {
            let prose = text[cursor..<end].trimmingCharacters(in: .newlines)
            if !prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(Part(id: result.count, kind: .markdown(prose)))
            }
        }

        for token in tokenPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let ticks = token.range(at: 1).length
            if ticks > 0 {
                if codeTicks == 0 { codeTicks = ticks }
                else if codeTicks == ticks { codeTicks = 0 }
                continue
            }
            guard codeTicks == 0, let alt = Range(token.range(at: 2), in: text),
                  let destination = Range(token.range(at: 3), in: text),
                  let range = Range(token.range, in: text) else { continue }
            var link = text[destination]
            if link.hasPrefix("<"), link.hasSuffix(">") { link = link.dropFirst().dropLast() }
            guard let image = ImageEmbed(alt: String(text[alt]), destination: link) else { continue }
            appendText(until: range.lowerBound)
            result.append(Part(id: result.count, kind: .image(image)))
            cursor = range.upperBound
        }
        guard !result.isEmpty else { return original }
        appendText(until: text.endIndex)
        return result
    }

    private static func table(in lines: [String], at index: Int) -> (table: Table, nextIndex: Int)? {
        guard index + 1 < lines.count,
              let headers = splitRow(lines[index]),
              headers.count >= 2,
              headers.contains(where: { !$0.isEmpty }),
              let delimiter = splitRow(lines[index + 1]),
              delimiter.count == headers.count else {
            return nil
        }

        let alignments = delimiter.compactMap(alignment(from:))
        guard alignments.count == headers.count else { return nil }

        var rows: [[String]] = []
        var nextIndex = index + 2
        while nextIndex < lines.count {
            let line = lines[nextIndex]
            guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let cells = splitRow(line) else {
                break
            }
            rows.append(normalize(cells, columnCount: headers.count))
            nextIndex += 1
        }

        return (Table(headers: headers, alignments: alignments, rows: rows), nextIndex)
    }

    /// Splits only structural pipes. Escaped pipes and pipes inside inline code stay in the cell.
    private static func splitRow(_ line: String) -> [String]? {
        let source = line.trimmingCharacters(in: .whitespaces)
        guard source.contains("|") else { return nil }

        var cells: [String] = []
        var cell = ""
        var foundSeparator = false
        var inlineCodeFenceLength: Int?
        var index = source.startIndex

        while index < source.endIndex {
            let character = source[index]
            let next = source.index(after: index)

            if character == "\\", next < source.endIndex, source[next] == "|" {
                cell.append("|")
                index = source.index(after: next)
                continue
            }
            if character == "\\", next < source.endIndex, source[next] == "`" {
                cell.append(character)
                cell.append(source[next])
                index = source.index(after: next)
                continue
            }
            if character == "`" {
                let end = source[next...].firstIndex(where: { $0 != "`" }) ?? source.endIndex
                let length = source.distance(from: index, to: end)
                cell.append(contentsOf: source[index..<end])
                if inlineCodeFenceLength == nil {
                    inlineCodeFenceLength = length
                } else if inlineCodeFenceLength == length {
                    inlineCodeFenceLength = nil
                }
                index = end
                continue
            }
            if character == "|", inlineCodeFenceLength == nil {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
                foundSeparator = true
                index = next
                continue
            }

            cell.append(character)
            index = next
        }

        guard foundSeparator else { return nil }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        if source.first == "|" { cells.removeFirst() }
        if cell.isEmpty, source.last == "|" { cells.removeLast() }
        return cells
    }

    private static func alignment(from source: String) -> Alignment? {
        var marker = source.trimmingCharacters(in: .whitespaces)
        let leadingColon = marker.first == ":"
        let trailingColon = marker.last == ":"
        if leadingColon { marker.removeFirst() }
        if trailingColon, !marker.isEmpty { marker.removeLast() }
        guard marker.count >= 3, marker.allSatisfy({ $0 == "-" }) else { return nil }
        if leadingColon && trailingColon { return .center }
        if trailingColon { return .trailing }
        return .leading
    }

    private static func normalize(_ cells: [String], columnCount: Int) -> [String] {
        if cells.count == columnCount { return cells }
        if cells.count < columnCount {
            return cells + Array(repeating: "", count: columnCount - cells.count)
        }
        // GFM ignores body cells beyond the number declared by the header.
        return Array(cells.prefix(columnCount))
    }
}
