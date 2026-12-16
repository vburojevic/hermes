"""The check for async closures returning from both a `do` that awaits and its `catch`
(Scripts/check-awaited-result.py, swiftlang/swift#92698): which shapes it refuses, which it leaves
alone, and that comments, strings and regex literals can't fool it.

Each test scans Swift written here, or a throwaway folder, so nothing reads this repository's code.
Standard library only:
    python3 -I -m unittest discover -s Scripts/tests
"""

import contextlib
import importlib.util
import io
import pathlib
import tempfile
import textwrap
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "check-awaited-result.py"
spec = importlib.util.spec_from_file_location("check_awaited_result", SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def lines(source):
    """The lines of the `do`s the check refuses in source."""
    return [finding.line for finding in check.scan_source(textwrap.dedent(source))]


class RefusedShapes(unittest.TestCase):
    def test_a_task_group_child_returning_a_tuple_from_both(self):
        # The shape that crashed the Mac app opening Skills.
        self.assertEqual(lines("""
            func load() async {
                await withTaskGroup(of: (String, Result<[Tool], any Error>).self) { group in
                    for row in rows {
                        group.addTask {
                            do {
                                return (row.connector, .success(try await client.tools(of: row.connector)))
                            } catch {
                                return (row.connector, .failure(error))
                            }
                        }
                    }
                }
            }
            """), [6])

    def test_a_task_returning_from_both(self):
        self.assertEqual(lines("""
            func start() {
                task = Task {
                    do { return try await client.read() } catch { return nil }
                }
            }
            """), [4])

    def test_a_task_handed_to_a_constant(self):
        self.assertEqual(lines("""
            func start() {
                let task = Task { @MainActor in
                    do { return try await client.read() } catch { return nil }
                }
            }
            """), [4])

    def test_an_async_closure_passed_as_an_argument(self):
        self.assertEqual(lines("""
            let reads = await LatestRead(read: { () async -> Int? in
                do { return try await client.count() } catch { return nil }
            })
            """), [3])

    def test_a_closure_assigned_to_a_property(self):
        self.assertEqual(lines("""
            struct Loader {
                var load: () async -> Bool = {
                    do {
                        try await Task.sleep(for: .seconds(1))
                        return true
                    } catch {
                        return false
                    }
                }
            }
            """), [4])

    def test_a_return_inside_an_if_in_the_do(self):
        self.assertEqual(lines("""
            group.addTask {
                do {
                    let value = try await client.read()
                    if value.isEmpty { return (key, nil) }
                    return (key, value)
                } catch {
                    if let failure = error as? Failure { return (key, failure.reason) }
                    throw error
                }
            }
            """), [3])

    def test_the_second_catch_returning(self):
        self.assertEqual(lines("""
            group.addTask {
                do {
                    return try await client.read()
                } catch let error as CancellationError {
                    throw error
                } catch {
                    return nil
                }
            }
            """), [3])

    def test_the_first_of_several_catches_returning(self):
        self.assertEqual(lines("""
            group.addTask {
                do {
                    return try await client.read()
                } catch is CancellationError {
                    return nil
                } catch {
                    throw error
                }
            }
            """), [3])

    def test_typed_throws_on_the_do(self):
        self.assertEqual(lines("""
            Task {
                do throws(ReadError) {
                    return try await client.read()
                } catch {
                    return nil
                }
            }
            """), [3])

    def test_a_closure_after_a_case_label(self):
        self.assertEqual(lines("""
            switch state {
            case .loading: Task { do { return try await read() } catch { return 0 } }
            default: break
            }
            """), [3])

    def test_a_closure_under_a_member_named_like_a_keyword(self):
        # `.async` is a method here, not the start of an async function's body.
        self.assertEqual(lines("""
            runner.async {
                do { return try await read() } catch { return nil }
            }
            """), [3])

    def test_an_await_inside_an_interpolation(self):
        self.assertEqual(lines("""
            Task {
                do { return "Read \\(try await read()) rows" } catch { return "" }
            }
            """), [3])

    def test_each_closure_is_reported(self):
        self.assertEqual(lines("""
            group.addTask {
                do { return try await first() } catch { return nil }
            }
            group.addTask {
                do { return try await second() } catch { return nil }
            }
            """), [3, 6])

    def test_a_trailing_closure_on_the_line_after_a_declaration(self):
        # `var count: Int` ends on its line: `Task {` isn't a computed property's body.
        self.assertEqual(lines("""
            func start() {
                var count: Int
                Task {
                    do { return try await read() } catch { return nil }
                }
            }
            """), [5])

    def test_a_closure_inside_a_named_function(self):
        self.assertEqual(lines("""
            func read() async -> Int? {
                let task = Task { do { return try await client.count() } catch { return nil } }
                return await task.value
            }
            """), [3])


class AllowedShapes(unittest.TestCase):
    def test_result_awaiting(self):
        self.assertEqual(lines("""
            group.addTask {
                (row.connector, await .awaiting { try await client.tools(of: row.connector) })
            }
            """), [])

    def test_result_awaiting_itself(self):
        self.assertEqual(lines("""
            public extension Result where Failure == any Error {
                nonisolated(nonsending) static func awaiting(_ body: () async throws -> Success) async -> Self {
                    let result: Self
                    do { result = .success(try await body()) } catch { result = .failure(error) }
                    return result
                }
            }
            """), [])

    def test_a_value_built_first_and_returned_once(self):
        self.assertEqual(lines("""
            group.addTask {
                let list: Result<ToolList, any Error>
                do { list = .success(try await client.tools(of: row.connector)) } catch { list = .failure(error) }
                return (row.connector, list)
            }
            """), [])

    def test_bare_returns(self):
        self.assertEqual(lines("""
            Task {
                do {
                    try await client.save()
                    return
                } catch {
                    failure = error
                    return
                }
            }
            Task { do { try await client.save(); return } catch { return } }
            """), [])

    def test_a_value_returned_only_from_the_do(self):
        self.assertEqual(lines("""
            Task {
                do { return try await client.read() } catch { failure = error }
                return nil
            }
            """), [])

    def test_a_value_returned_only_from_the_catch(self):
        self.assertEqual(lines("""
            Task {
                do { value = try await client.read() } catch { return nil }
                return value
            }
            """), [])

    def test_a_do_that_does_not_await(self):
        self.assertEqual(lines("""
            Task {
                await client.prepare()
                do { return try decoder.decode(Answer.self, from: data) } catch { return nil }
            }
            """), [])

    def test_a_named_async_function(self):
        # The miscompile needs a task's body; named functions compile right.
        self.assertEqual(lines("""
            private func read() async -> Int? {
                do { return try await client.count() } catch { return nil }
            }
            init() async {
                do { return try await setUp() } catch { return }
            }
            var count: Int? {
                get async {
                    do { return try await client.count() } catch { return nil }
                }
            }
            """), [])

    def test_a_local_function_inside_a_closure(self):
        self.assertEqual(lines("""
            Task {
                func read() async -> Int? {
                    do { return try await client.count() } catch { return nil }
                }
                await use(read())
            }
            """), [])

    def test_sync_closures_returning_inside_the_do_and_catch(self):
        # Those returns leave the inner closures, not the task.
        self.assertEqual(lines("""
            group.addTask {
                do {
                    let rows = try await client.rows()
                    let names = rows.map { row in return row.name }
                    sink(names)
                } catch {
                    let reasons = failures.compactMap { failure -> String? in return failure.reason }
                    sink(reasons)
                }
            }
            """), [])

    def test_an_await_only_inside_a_nested_closure(self):
        self.assertEqual(lines("""
            Task {
                do {
                    later { await client.ping() }
                    return try decode(data)
                } catch {
                    return nil
                }
            }
            """), [])

    def test_words_in_comments_strings_and_regex_literals(self):
        self.assertEqual(lines('''
            func read() async -> String? {
                // Task { do { return try await x } catch { return nil } }
                /* group.addTask { do { return try await x } catch { return y } } */
                let a = "Task { do { return try await x } catch { return nil } }"
                let b = """
                    group.addTask {
                        do { return try await x } catch { return nil }
                    }
                    """
                let c = #"Task { do { return "\\(try await x)" } catch { return "" } }"#
                let d = text.firstMatch(of: /Task \\{ (do) \\{ return/)
                let e = text.firstMatch(of: #/catch \\{ return \\}/#)
                return a + b + c
            }
            '''), [])

    def test_return_in_comments_strings_and_regex_literals_inside_a_catch(self):
        self.assertEqual(lines('''
            Task {
                do { return try await read() } catch {
                    // return nil
                    /* return nil */
                    log("return nil")
                    log(#"return "nil""#)
                    log("""
                        return nil
                        """)
                    log(/return \\w+/)
                    log(#/return nil/#)
                }
                return nil
            }
            '''), [])

    def test_a_statement_after_a_case_label_in_a_function(self):
        self.assertEqual(lines("""
            func read() async -> Int? {
                switch state {
                case .idle: if ready {
                    do { return try await client.count() } catch { return nil }
                }
                default: break
                }
                return nil
            }
            """), [])

    def test_an_interpolation_holding_a_closure_and_braces(self):
        # The braces inside the string mustn't unbalance the code around it.
        self.assertEqual(lines('''
            func read() async -> Int? {
                print("\\(rows.map { "{\\($0)" })")
                do { return try await client.count() } catch { return nil }
            }
            '''), [])


class CommandLine(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.root = pathlib.Path(self.folder.name)

    def write(self, path, source):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(textwrap.dedent(source), encoding="utf-8")

    def run_check(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            status = check.main([str(arg) for arg in args])
        return status, out.getvalue(), err.getvalue()

    def test_a_clean_folder_passes(self):
        self.write("App/Model.swift", """
            Task { (key, await .awaiting { try await read() }) }
            """)
        status, out, _ = self.run_check(self.root)
        self.assertEqual(status, 0)
        self.assertIn("1 Swift files", out)

    def test_a_finding_fails_with_its_file_and_line(self):
        self.write("App/Model.swift", """
            Task {
                do { return try await read() } catch { return nil }
            }
            """)
        status, out, err = self.run_check(self.root)
        self.assertEqual(status, 1)
        self.assertRegex(out, r"App/Model\.swift:3: error: .*swiftlang/swift#92698")
        self.assertIn("1 closure(s)", err)

    def test_build_output_and_other_files_are_skipped(self):
        offending = "Task { do { return try await read() } catch { return nil } }\n"
        self.write("Packages/Kit/.build/checkouts/Dep.swift", offending)
        self.write("build/DerivedData/Generated.swift", offending)
        self.write("App/Notes.txt", offending)
        status, _, _ = self.run_check(self.root)
        self.assertEqual(status, 0)

    def test_a_missing_path_is_an_error(self):
        status, _, err = self.run_check(self.root / "nowhere")
        self.assertEqual(status, 2)
        self.assertIn("nowhere", err)


if __name__ == "__main__":
    unittest.main()
