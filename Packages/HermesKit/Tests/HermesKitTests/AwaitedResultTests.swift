import Foundation
import Testing
import HermesKit

/// `Result.awaiting` keeps each task's answer whole at -O, where an async closure returning from
/// both a `do` that awaits and its `catch` lost the first element of its tuple (swiftlang/swift#92698)
/// and crashed the Mac app opening Skills. These pass at -Onone either way; run them with
/// `swift test -c release -Xswiftc -enable-testing --filter AwaitedResultTests` to check the optimized shape.
struct AwaitedResultTests {
    struct Refused: Error, Equatable {
        let connector: String
    }

    /// Answers after a real suspension, as a network read does, or throws for every third name.
    static func tools(of connector: String, index: Int) async throws -> [String] {
        try await Task.sleep(for: .milliseconds(index % 4))
        if index % 3 == 0 { throw Refused(connector: connector) }
        return ["\(connector).search", "\(connector).read"]
    }

    @Test func aValueComesBackAsSuccess() async throws {
        let result = await Result.awaiting { try await Self.tools(of: "github-connector", index: 1) }
        #expect(try result.get() == ["github-connector.search", "github-connector.read"])
    }

    @Test func aThrownErrorComesBackAsFailure() async {
        let result = await Result.awaiting { try await Self.tools(of: "linear-connector", index: 3) }
        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(result)")
            return
        }
        #expect(error as? Refused == Refused(connector: "linear-connector"))
    }

    /// The shape Skills loads its connectors' tools with: one child per connector, each answering
    /// with its key and its result. Every key comes back as written, next to its own answer.
    @Test func aTaskGroupGetsEveryKeyWithItsOwnAnswer() async {
        // Keys longer than 15 bytes live on the heap, so a key nobody wrote can't read as valid.
        let connectors = (0..<200).map { "connector-with-a-long-name-\($0)" }
        let answers = await withTaskGroup(of: (String, Result<[String], any Error>).self) { group in
            for (index, connector) in connectors.enumerated() {
                group.addTask {
                    (connector, await .awaiting { try await Self.tools(of: connector, index: index) })
                }
            }
            var answers: [String: Result<[String], any Error>] = [:]
            for await (connector, result) in group { answers[connector] = result }
            return answers
        }
        #expect(answers.count == connectors.count)
        for (index, connector) in connectors.enumerated() {
            switch answers[connector] {
            case .success(let tools)?:
                #expect(index % 3 != 0)
                #expect(tools == ["\(connector).search", "\(connector).read"])
            case .failure(let error)?:
                #expect(index % 3 == 0)
                #expect(error as? Refused == Refused(connector: connector))
            case nil:
                Issue.record("No answer for \(connector)")
            }
        }
    }

    /// A cancelled read answers with the cancellation instead of a value, as `LatestRead` expects.
    @Test func cancellationComesBackAsFailure() async {
        let task = Task { await Result<Int, any Error>.awaiting {
            try await Task.sleep(for: .seconds(30))
            return 1
        } }
        task.cancel()
        guard case .failure(let error) = await task.value else {
            Issue.record("Expected the cancellation")
            return
        }
        #expect(error is CancellationError)
    }
}
