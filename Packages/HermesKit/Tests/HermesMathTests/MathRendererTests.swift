import CoreGraphics
import HermesMath
import Testing

@MainActor
struct MathRendererTests {
    @Test func drawsADisplayFormula() throws {
        let formula = try #require(MathRenderer.render(#"\frac{a}{b} + \sqrt{x^2 + 1}"#, fontSize: 20))
        #expect(formula.size.width > 20)
        #expect(formula.size.height > 20)
        #expect(formula.ascent > 0)
    }

    @Test func largerTypeDrawsLarger() throws {
        let small = try #require(MathRenderer.render("E = mc^2", fontSize: 16))
        let large = try #require(MathRenderer.render("E = mc^2", fontSize: 32))
        #expect(large.size.width > small.size.width * 1.5)
    }

    @Test func refusesWhatItCannotRead() {
        #expect(MathRenderer.render(#"\frac{a}{"#, fontSize: 20) == nil)
        #expect(MathRenderer.render(#"\notacommand{x}"#, fontSize: 20) == nil)
        #expect(MathRenderer.render("   ", fontSize: 20) == nil)
        #expect(MathRenderer.render("x", fontSize: 0) == nil)
        #expect(!MathRenderer.parses(#"\left( x"#))
        #expect(MathRenderer.parses(#"\sum_{i=1}^{n} i"#))
    }

    @Test func refusesHugeSources() {
        let long = String(repeating: "x+", count: MathRenderer.maxSource)
        #expect(MathRenderer.render(long, fontSize: 20) == nil)
    }
}

@MainActor
struct MathRendererFailureTests {
    @Test func aFormulaItCannotReadIsTypesetOnce() {
        // Unique per run, so an earlier test's entry doesn't answer it.
        let broken = #"\frac{a}{"# + " \(Int.random(in: 1_000_000...9_999_999))"
        let before = MathRenderer.typesetCount
        #expect(MathRenderer.render(broken, fontSize: 20) == nil)
        #expect(MathRenderer.typesetCount == before + 1)
        #expect(MathRenderer.render(broken, fontSize: 20) == nil)
        #expect(MathRenderer.typesetCount == before + 1)
        // Another size is another formula, typeset on its own.
        #expect(MathRenderer.render(broken, fontSize: 24) == nil)
        #expect(MathRenderer.typesetCount == before + 2)
    }

    @Test func aDrawnFormulaIsTypesetOnce() throws {
        let source = "x_{\(Int.random(in: 1_000...9_999))} + y"
        let before = MathRenderer.typesetCount
        let first = try #require(MathRenderer.render(source, fontSize: 18))
        let second = try #require(MathRenderer.render(source, fontSize: 18))
        #expect(first.image === second.image)
        #expect(MathRenderer.typesetCount == before + 1)
    }
}
