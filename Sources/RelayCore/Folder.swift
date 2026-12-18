import Foundation

/// A sidebar folder that groups sessions. It may be linked to a directory
/// on disk: sessions started in the folder open there.
public struct Folder: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var directory: String?
    public var isExpanded: Bool

    public init(id: UUID = UUID(), name: String, directory: String? = nil, isExpanded: Bool = true) {
        self.id = id
        self.name = name
        self.directory = directory
        self.isExpanded = isExpanded
    }
}

public enum Folders {
    /// A clean display name: trimmed, single-line, at most 40 characters.
    public static func cleanName(_ raw: String) -> String {
        let oneLine = raw.components(separatedBy: .newlines).joined(separator: " ")
        return String(oneLine.trimmingCharacters(in: .whitespaces).prefix(40))
    }

    /// The name for a new folder: `requested` (or the directory's name), made
    /// unique against `existing` by adding " 2", " 3"…
    public static func newName(requested: String?, directory: String?, existing: [Folder]) -> String {
        var base = cleanName(requested ?? "")
        if base.isEmpty, let directory { base = cleanName(URL(fileURLWithPath: directory).lastPathComponent) }
        if base.isEmpty { base = "Folder" }
        let taken = Set(existing.map { $0.name.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        var n = 2
        while taken.contains("\(base) \(n)".lowercased()) { n += 1 }
        return "\(base) \(n)"
    }

    /// Finds a folder by name (case-insensitive) or by id prefix.
    public static func find(_ key: String, in folders: [Folder]) -> Folder? {
        let lower = key.lowercased()
        return folders.first { $0.name.lowercased() == lower }
            ?? folders.first { lower.count >= 4 && $0.id.uuidString.lowercased().hasPrefix(lower) }
    }

    public static func encode(_ folders: [Folder]) -> Data? { try? JSONEncoder().encode(folders) }

    public static func decode(_ data: Data?) -> [Folder] {
        guard let data, let folders = try? JSONDecoder().decode([Folder].self, from: data) else { return [] }
        return folders
    }
}
