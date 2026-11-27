import Foundation

/// Picks the few things the assistant remembers that matter for one message, so the prompt
/// stays short enough for a small on-device model. Matching is by shared words; nothing leaves
/// the device and nothing here is sent anywhere but the local model's prompt.
enum KnowledgeRetriever {
    private static let stopWords: Set<String> = [
        "the", "and", "for", "are", "but", "not", "you", "your", "with", "that", "this", "from",
        "have", "has", "had", "was", "were", "will", "what", "when", "who", "how", "can", "could",
        "would", "should", "about", "into", "than", "then", "them", "they", "their", "there", "its",
        "his", "her", "she", "him", "our", "out", "any", "all", "get", "got", "please", "tell",
    ]

    static func words(in text: String) -> Set<String> {
        let separators = CharacterSet.alphanumerics.inverted
        return Set(
            text.lowercased()
                .components(separatedBy: separators)
                .filter { $0.count >= 3 && !stopWords.contains($0) }
        )
    }

    /// The entries that share the most words with `query`, best first. Entries sharing none are
    /// left out, so an unrelated question gets no personal notes at all.
    static func relevant(
        to query: String,
        in entries: [MemoryEntry],
        limit: Int = 4,
        characterBudget: Int = 900
    ) -> [MemoryEntry] {
        let queryWords = words(in: query)
        guard !queryWords.isEmpty else { return [] }

        let scored: [(entry: MemoryEntry, score: Int)] = entries.compactMap { entry in
            // A person's name matching counts for more than a word in a note.
            let titleHits = words(in: entry.title).intersection(queryWords).count * 3
            let detailHits = words(in: entry.detail).intersection(queryWords).count
            let categoryHits = words(in: entry.category.title).intersection(queryWords).count
            let score = titleHits + detailHits + categoryHits
            return score > 0 ? (entry, score) : nil
        }
        let ranked = scored.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.entry.updatedAt > $1.entry.updatedAt
        }

        var chosen: [MemoryEntry] = []
        var used = 0
        for item in ranked.prefix(limit) {
            let length = item.entry.title.count + item.entry.detail.count
            if used + length > characterBudget && !chosen.isEmpty { break }
            chosen.append(item.entry)
            used += length
        }
        return chosen
    }
}
