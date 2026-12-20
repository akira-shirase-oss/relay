import Foundation

/// Which uncommitted files one agent turn changed.
///
/// `git status` at the end of a turn shows the whole working tree, which is
/// not one agent's work: two agents often share a folder, and files were
/// already changed before the turn began. Crediting all of it to whoever
/// finished last put one agent's files in another's Review item and warned
/// that both "also edited" files only one had touched.
public enum TurnAttribution {
    /// Size and modification time of each changed file ("gone" once deleted):
    /// a turn that writes a file changes its fingerprint.
    public static func fingerprints(root: String, files: [FileChange]) -> [String: String] {
        var result: [String: String] = [:]
        for file in files {
            let path = (root as NSString).appendingPathComponent(file.path)
            if let attributes = try? FileManager.default.attributesOfItem(atPath: path) {
                let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
                let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
                result[file.path] = "\(size):\(modified)"
            } else {
                result[file.path] = "gone"
            }
        }
        return result
    }

    /// Paths (relative to the repository) that are new or different since
    /// the turn began, less those other sessions reported editing meanwhile.
    /// Without a starting snapshot every changed file counts, as before.
    ///
    /// When another agent worked in the repository during the turn
    /// (`shared`) and this one reports its edits (`reportedByMe`, Claude's
    /// edit hook), only those count: the rest is more likely the other's,
    /// which may finish later and report nothing (Codex). Files this agent
    /// made with a shell command in such a turn are then left out.
    public static func changed(before: [String: String]?, after: [String: String],
                               editedByOthers: Set<String> = [], reportedByMe: Set<String> = [],
                               shared: Bool = false) -> Set<String> {
        let changed = Set(after.filter { before?[$0.key] != $0.value }.keys).subtracting(editedByOthers)
        return shared && !reportedByMe.isEmpty ? changed.intersection(reportedByMe) : changed
    }

    /// `paths` (absolute, as the collision guard keeps them) inside `root`,
    /// relative to it.
    public static func relative(_ paths: some Sequence<String>, to root: String) -> Set<String> {
        let base = PermissionPolicy.canonical(root) + "/"
        return Set(paths.map(PermissionPolicy.canonical).filter { $0.hasPrefix(base) }.map { String($0.dropFirst(base.count)) })
    }

    /// The files a session's Review item lists: what it changed this turn and
    /// in its earlier turns, while still uncommitted (with current counts).
    public static func reviewFiles(current: [FileChange], thisTurn: Set<String>, earlier: Set<String>) -> [FileChange] {
        current.filter { thisTurn.contains($0.path) || earlier.contains($0.path) }
    }
}
