import Foundation

/// Saved prompts you send to agents again and again ("write tests for the
/// files you changed", "review this diff for security issues").
public struct SavedPrompt: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var text: String
    public var id: String { name }
    public init(name: String, text: String) { self.name = name; self.text = text }
}

public enum PromptLibrary {
    public static func url(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let custom = environment["RELAY_PROMPTS"], !custom.isEmpty { return URL(fileURLWithPath: custom) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Relay/prompts.json")
    }

    public static func load(from url: URL) -> [SavedPrompt] {
        guard let data = try? Data(contentsOf: url),
              let prompts = try? JSONDecoder().decode([SavedPrompt].self, from: data) else { return [] }
        return prompts
    }

    /// Adds or replaces a prompt by name (case-insensitive); text capped at 8,000 characters.
    public static func saving(_ prompt: SavedPrompt, into prompts: [SavedPrompt]) throws -> [SavedPrompt] {
        let name = Folders.cleanName(prompt.name)
        guard !name.isEmpty else { throw WorkflowError("The prompt needs a name.") }
        guard !prompt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WorkflowError("The prompt is empty.")
        }
        var list = prompts.filter { $0.name.lowercased() != name.lowercased() }
        list.append(SavedPrompt(name: name, text: String(prompt.text.prefix(8_000))))
        return list.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    public static func save(_ prompts: [SavedPrompt], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(prompts).write(to: url, options: .atomic)
    }

    public static func find(_ name: String, in prompts: [SavedPrompt]) -> SavedPrompt? {
        prompts.first { $0.name.lowercased() == name.lowercased() }
    }
}
