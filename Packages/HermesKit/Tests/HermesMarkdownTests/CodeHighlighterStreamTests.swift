import Testing
@testable import HermesMarkdown

/// Code tinted in chunks as it streams (`CodeHighlighter.Stream`) gives what tinting the whole
/// text gives, whatever the chunks cut: a word, a string or a comment.
@Suite("Code highlighter stream")
struct CodeHighlighterStreamTests {
    static let samples: [(language: String, code: String)] = [
        ("swift", """
        // Loads the reply.
        let greeting = "Hello, \\(name)" /* inline */
        func load() async throws -> Int {
            return 42 // done
        }
        /* a block
           over two lines */
        let done = true
        """),
        ("python", """
        # Counts words.
        def count(text: str) -> int:
            '''Docstring with "quotes".'''
            return len(text.split()) + 0x1F
        print(count("a b"))  # trailing
        """),
        ("sql", """
        -- latest rows
        SELECT id, name FROM users WHERE name = 'O''Brien' AND id > 10;
        /* done */
        """),
        ("json", """
        {"name": "Hermes", "count": 3, "ok": true, "none": null}
        """),
        ("xml", """
        <svg viewBox="0 0 120 40" xmlns="http://www.w3.org/2000/svg">
          <!-- badge -->
          <rect x="2" y="2" width="116" height="36" rx="8" fill="#1f6feb" />
          <text x="60" y="24" text-anchor="middle">Hermes</text>
        </svg>
        """),
        ("mermaid", """
        flowchart LR
          A[Client] --> B{Gateway}
          B -->|ok| C[Reply]
          B -->|retry| A
        """),
        ("tex", """
        \\begin{aligned}
          \\int_0^{\\infty} e^{-x^2}\\,dx &= \\frac{\\sqrt{\\pi}}{2} \\\\
          E &= mc^2
        \\end{aligned}
        """),
    ]

    @Test(arguments: 0..<samples.count)
    func randomChunksTintAsTheWhole(index: Int) {
        let (language, code) = Self.samples[index]
        var generator = SeededGenerator(seed: UInt64(index) &+ 7)
        var cuts: [Int] = []
        var at = 0
        while at < code.count {
            at = min(code.count, at + Int.random(in: 1...12, using: &generator))
            cuts.append(at)
        }
        Self.expectParity(code, language: language, cuts: cuts)
    }

    @Test func cutsInsideAWordAStringAndACommentTintAsTheWhole() {
        let code = """
        let greeting = "Hello, world" // a comment here
        /* block comment */ func load() {}
        """
        let cuts = [
            "let gree", "let greeting = \"Hel", "let greeting = \"Hello, world\" // a com",
            "let greeting = \"Hello, world\" // a comment here\n/* blo",
            "let greeting = \"Hello, world\" // a comment here\n/* block comment */ fu",
        ].map(\.count) + [code.count]
        Self.expectParity(code, language: "swift", cuts: cuts)
    }

    @Test func grammarLookupIgnoresCaseAndInfoAfterTheLanguage() {
        let code = "let x = \"a\" // b"
        let tinted = CodeHighlighter.tokenize(code, language: "swift")
        #expect(tinted.count > 1)
        #expect(CodeHighlighter.tokenize(code, language: "Swift") == tinted)
        #expect(CodeHighlighter.tokenize(code, language: "swift title=\"App.swift\"") == tinted)
        #expect(CodeHighlighter.tokenize(code, language: "klingon") == [.init(.plain, code)])
        #expect(CodeHighlighter.displayName(for: "PY") == "Python")
        #expect(CodeHighlighter.displayName(for: "klingon") == "Klingon")
        #expect(CodeHighlighter.displayName(for: "") == nil)
    }

    // MARK: Helpers

    private static func expectParity(_ code: String, language: String, cuts: [Int]) {
        var stream = CodeHighlighter.Stream(language: language)
        var final: [CodeHighlighter.Token] = []
        for cut in cuts {
            let prefix = String(code.prefix(cut))
            #expect(stream.continues(prefix, language: language))
            let (new, rest) = stream.advance(to: prefix)
            final += new
            #expect(drawn(final + rest) == drawn(CodeHighlighter.tokenize(prefix, language: language)),
                    "\(language) at \(cut) characters")
        }
    }

    /// Adjacent tokens of one kind merged, which is how they are drawn.
    private static func drawn(_ tokens: [CodeHighlighter.Token]) -> [CodeHighlighter.Token] {
        var result: [CodeHighlighter.Token] = []
        for token in tokens where !token.text.isEmpty {
            if let last = result.last, last.kind == token.kind {
                result[result.count - 1].text += token.text
            } else {
                result.append(token)
            }
        }
        return result
    }
}
