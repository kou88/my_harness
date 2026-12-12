import Testing
@testable import MyHarnessAIDomain

@Suite struct AIMarkdownContentTests {
    @Test func parsesGFMTableAndKeepsSurroundingMarkdown() {
        let source = """
        ## 比較

        | 順位 | モデル | サイズ |
        | ---: | :---: | --- |
        | 1位 | **Qwen** | 約50GB |
        | 2位 | `gpt-oss` | 約61GB |

        続きです。
        """

        #expect(AIMarkdownContent.parse(source).map(\.kind) == [
            .markdown("## 比較"),
            .table(.init(
                headers: ["順位", "モデル", "サイズ"],
                alignments: [.trailing, .center, .leading],
                rows: [
                    ["1位", "**Qwen**", "約50GB"],
                    ["2位", "`gpt-oss`", "約61GB"],
                ]
            )),
            .markdown("続きです。"),
        ])
    }

    @Test func supportsTablesWithoutOuterPipes() {
        #expect(AIMarkdownContent.parse("名前 | 値\n--- | ---:\nA | 10").map(\.kind) == [
            .table(.init(headers: ["名前", "値"], alignments: [.leading, .trailing], rows: [["A", "10"]]))
        ])
    }

    @Test func escapedAndInlineCodePipesStayInsideCells() {
        #expect(AIMarkdownContent.parse("| 式 | 説明 |\n| --- | --- |\n| A \\| B | ``x | `y` `` |").map(\.kind) == [
            .table(.init(headers: ["式", "説明"], alignments: [.leading, .leading], rows: [["A | B", "``x | `y` ``"]]))
        ])
    }

    @Test func invalidDelimiterRemainsMarkdown() {
        let source = "順位 | モデル\n-- | ---\n1位 | Qwen"
        #expect(AIMarkdownContent.parse(source).map(\.kind) == [.markdown(source)])
    }

    @Test func shortRowsArePaddedAndExtraCellsFollowGFM() {
        let parts = AIMarkdownContent.parse("| A | B |\n| --- | --- |\n| 1 |\n| 2 | 3 | 4 |")
        #expect(parts.map(\.kind) == [
            .table(.init(headers: ["A", "B"], alignments: [.leading, .leading], rows: [["1", ""], ["2", "3"]]))
        ])
    }

    @Test func proseWithPipesDoesNotBecomeATable() {
        let source = "■ CODING 1位 | Qwen | 約50GB | 2位 | gpt-oss | 約61GB"
        #expect(AIMarkdownContent.parse(source).map(\.kind) == [.markdown(source)])
    }
}

@Suite struct AIImageMarkdownTests {
    private func parse(_ text: String) -> [AIMarkdownContent.Part.Kind] {
        AIMarkdownContent.parse(text, embedsImages: true).map(\.kind)
    }

    @Test func rendersMultipleImagesInOrderFromAnyPublicHost() throws {
        let source = """
        **比較**![鳥](https://images.example.com/a_(2).jpg?w=640&v=3 "写真")
        ![](<https://cdn.example.net/other>)
        最後の行
        """
        let parts = parse(source)
        try #require(parts.count == 4)
        #expect(parts[0] == .markdown("**比較**"))
        guard case .image(let first) = parts[1], case .remote(let url) = first.source,
              case .image(let second) = parts[2] else {
            Issue.record("Expected two images")
            return
        }
        #expect(first.alt == "鳥")
        #expect(url.absoluteString == "https://images.example.com/a_(2).jpg?w=640&v=3")
        #expect(second.alt.isEmpty)
        #expect(parts[3] == .markdown("最後の行"))
        #expect(AIMarkdownContent.parse(source).map(\.kind) == [.markdown(source)])
    }

    @Test func supportsHermesInlineImageData() {
        guard case .image(let image) = parse("![図](data:image/png;base64,YWJj)").first else {
            Issue.record("Expected embedded image")
            return
        }
        #expect(image.source == .base64("YWJj"))
    }

    @Test func acceptsLargeEmbeddedPayloadUpToLimit() {
        let payload = String(repeating: "A", count: 400_000)
        guard case .image(let image) = parse("![図](data:image/png;base64,\(payload))").first else {
            Issue.record("Large inline payload was not recognized")
            return
        }
        #expect(image.source == .base64(payload))
        let tooLarge = "data:image/png;base64," + String(repeating: "A", count: 7_000_000)
        #expect(AIMarkdownContent.ImageEmbed(alt: "", destination: tooLarge[...]) == nil)
    }

    @Test func leavesCodeLinksAndUnfinishedImagesAlone() {
        let image = "![例](https://images.example.com/a.jpg)"
        for line in ["`\(image)`", "``code ` \(image)``", "    \(image)", "\\\(image)",
                     "`未完了 \(image)", String(image.dropLast()), String(image.dropFirst())] {
            #expect(parse(line) == [.markdown(line)])
        }
        #expect(parse("`\(image)`\n\(image)").count == 2)
        let fragments = AIMessageContent.parse("```md\n\(image)\n```\n\(image)")
        #expect(fragments.first?.kind == .code(language: "md", text: image + "\n"))
        #expect(fragments.last?.kind == .text(image))
    }

    @Test func doesNotFetchPrivateOrUnsupportedDestinations() {
        for url in ["http://example.com", "file:///a", "https://user@example.com/a",
                    "https://example.com:8443/a", "https://localhost", "https://server",
                    "https://printer.local", "https://127.0.0.1/a", "https://[::1]/a",
                    "data:text/html;base64,YWJj", "data:image/svg+xml;base64,YWJj"] {
            let line = "![](\(url))"
            #expect(parse(line) == [.markdown(line)])
        }
    }

    @Test func tableCellsUseSameParserWithoutSplittingTables() throws {
        let parts = parse("写真 | 名称\n--- | ---\n![猫](https://cdn.example.com/cat) | 猫")
        try #require(parts.count == 1)
        guard case .table(let table) = parts[0],
              case .image(let image) = AIMarkdownContent.fragments(table.rows[0][0], embedsImages: true).first?.kind else {
            Issue.record("Expected an image in the first cell")
            return
        }
        #expect(image.alt == "猫")
    }
}
