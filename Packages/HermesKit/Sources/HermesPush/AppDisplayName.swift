import Foundation

public enum AppDisplayName {
    public static let current = name(in: .main)

    /// Debug and extension bundles can have their own label, separate from the name used in copy.
    public static func name(in bundle: Bundle) -> String {
        for key in ["HermesAppDisplayName", "CFBundleDisplayName"] {
            if let name = bundle.object(forInfoDictionaryKey: key) as? String, !name.isEmpty {
                return name
            }
        }
        return "Hermes"
    }
}
