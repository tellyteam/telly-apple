import Foundation

/** A channel, film or series, as the catalogues hold them. */
protocol CatalogueItem: Identifiable, Hashable, Sendable where ID == String {
    var name: String { get }
    /** When the provider added it (epoch seconds; 0 if unknown). */
    var added: Double { get }
}

extension Channel: CatalogueItem {}
extension Series: CatalogueItem {}

/**
 * One of the provider's lists with what's worked out from it, once per update and off the main
 * thread (telly-sync PLAYBACK.md, Lists): screens never sort, de-duplicate or search the whole
 * catalogue while they draw.
 */
struct Catalogue<Item: CatalogueItem>: Sendable {
    let groups: [ItemGroup<Item>]
    let byId: [String: Item]
    /** Every item once (providers list some in several categories). */
    let all: [Item]
    /** [all]'s names folded for searching and filtering, in the same order. */
    let folded: [String]
    /** Newest first, for Home's "Recently added" rows. */
    let newest: [Item]
    /** Different for every update, so screens can tell one list from the next cheaply. */
    let version = UUID()

    private static var newestCount: Int { 24 }

    init(_ groups: [ItemGroup<Item>]) {
        self.groups = groups
        var seen = Set<String>(), all: [Item] = [], byId: [String: Item] = [:]
        for g in groups {
            for item in g.items where seen.insert(item.id).inserted {
                all.append(item)
                byId[item.id] = item
            }
        }
        self.all = all
        self.byId = byId
        folded = all.map { Catalogue.fold($0.name) }
        newest = Self.newest(of: all)
    }

    private static func newest(of items: [Item]) -> [Item] {
        Array(items.filter { $0.added > 0 }.sorted { $0.added > $1.added }.prefix(newestCount))
    }

    /** The newest in the categories called [names]; nil when they hold nothing with a date. Meant for a background thread. */
    func newest(in names: Set<String>) -> [Item]? {
        guard !names.isEmpty else { return nil }
        var seen = Set<String>()
        let found = Self.newest(of: groups.filter { names.contains($0.name) }.flatMap(\.items).filter { seen.insert($0.id).inserted })
        return found.isEmpty ? nil : found
    }

    static func fold(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }

    /** What's typed, as the words to look for: each must be in a name, in any order. */
    static func words(_ query: String) -> [String] { fold(query).split(whereSeparator: \.isWhitespace).map(String.init) }

    /**
     * Names with [query] as typed at the start of a word first, then any others with all its words.
     * Meant for a background thread; stops early if its task is cancelled.
     */
    func search(_ query: String, limit: Int = 40) -> [Item] {
        let words = Self.words(query), typed = words.joined(separator: " "), inside = " " + typed
        guard !words.isEmpty else { return [] }
        var starts: [Item] = [], others: [Item] = []
        for (i, name) in folded.enumerated() {
            if i % 2048 == 0, Task.isCancelled { return [] }
            guard words.allSatisfy({ name.contains($0) }) else { continue }
            if name.hasPrefix(typed) || name.contains(inside) { starts.append(all[i]) } else if others.count < limit { others.append(all[i]) }
            if starts.count >= limit { break }
        }
        return Array((starts + others).prefix(limit))
    }

    /**
     * Items whose names have every word of [query]: from [items] (one category), or from everything when nil,
     * where the names are already folded. Meant for a background thread.
     */
    func filter(_ query: String, in items: [Item]?) -> [Item] {
        let words = Self.words(query)
        guard !words.isEmpty else { return items ?? all }
        guard let items else { return zip(all, folded).filter { name in words.allSatisfy { name.1.contains($0) } }.map(\.0) }
        return items.filter { item in
            let name = Self.fold(item.name)
            return words.allSatisfy { name.contains($0) }
        }
    }
}
