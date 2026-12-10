#if DEBUG
import Foundation

/// Debug-only launch flags that open one screen in one state (`docs/development.md`).
enum DebugLaunch {
    /// `-HERMES_PROBLEM <size>[:<id>]`: the error views on their own page, at one size with one
    /// sample problem, so each can be checked against the design without breaking a gateway.
    struct ProblemPage: Equatable {
        enum Size: String, CaseIterable {
            case card, screen, banner, row, toast, all
        }

        var size: Size
        /// A sample's id (`conn.dns`, `key.rejected`…); nil takes the size's usual one.
        var id: String?
    }

    static var problem: ProblemPage? {
        problemPage(UserDefaults.standard.string(forKey: "HERMES_PROBLEM"))
    }

    static func problemPage(_ value: String?) -> ProblemPage? {
        guard let value, !value.isEmpty else { return nil }
        let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
        guard let size = ProblemPage.Size(rawValue: parts[0].lowercased()) else { return nil }
        return ProblemPage(size: size, id: parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil)
    }
}
#endif
