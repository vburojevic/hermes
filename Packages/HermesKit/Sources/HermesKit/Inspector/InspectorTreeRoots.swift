import Foundation

/// Which project trees a chat's Inspector keeps (docs/inspector.md §3.2). Trees go by the folder
/// they show, while tabs go by id (`files:/path`), so a closed Files tab finds its tree here, and
/// a tree no open tab can show is let go.
public enum InspectorTreeRoots {
    /// The folder a Files tab shows, from its id (`files:/path` → `/path`); nil for other tabs.
    public static func root(ofTab id: String) -> String? {
        guard id.hasPrefix(filesPrefix) else { return nil }
        return String(id.dropFirst(filesPrefix.count))
    }

    /// The trees still needed: every open Files tab's folder, and the working folder while a File
    /// tab in it is open (a wide panel shows the tree beside the file).
    public static func kept(openTabIDs: some Sequence<String>, workingFolder: String?) -> Set<String> {
        var kept = Set<String>()
        for id in openTabIDs {
            if let root = root(ofTab: id) {
                kept.insert(root)
            } else if let workingFolder, id.hasPrefix(filePrefix), isInside(id.dropFirst(filePrefix.count), folder: workingFolder) {
                kept.insert(workingFolder)
            }
        }
        return kept
    }

    private static func isInside(_ path: Substring, folder: String) -> Bool {
        if path == folder { return true }
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        return path.hasPrefix(prefix)
    }

    private static let filesPrefix = "files:"
    private static let filePrefix = "file:"
}
