import Foundation

/// Orders sessions so the ones an agent opened sit right under it.
public enum TreeOrder {
    /// Depth-first: each item is followed by its children (in their
    /// original order). An item whose parent is missing becomes a root;
    /// a parent loop is broken at the item first seen.
    public static func order<ID: Hashable>(_ ids: [ID], parent: (ID) -> ID?) -> [(id: ID, depth: Int)] {
        let present = Set(ids)
        var children: [ID: [ID]] = [:]
        var roots: [ID] = []
        for id in ids {
            if let p = parent(id), p != id, present.contains(p) { children[p, default: []].append(id) } else { roots.append(id) }
        }
        var result: [(ID, Int)] = []
        var visited = Set<ID>()
        func visit(_ id: ID, _ depth: Int) {
            guard visited.insert(id).inserted else { return }
            result.append((id, depth))
            for child in children[id] ?? [] { visit(child, depth + 1) }
        }
        for root in roots { visit(root, 0) }
        // Anything left is in a loop: show it at the top level.
        for id in ids where !visited.contains(id) { visit(id, 0) }
        return result.map { (id: $0.0, depth: $0.1) }
    }
}
