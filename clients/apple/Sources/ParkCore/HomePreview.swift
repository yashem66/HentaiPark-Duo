import CryptoKit
import Foundation

/// Only the fields drawn by a homepage card participate in the UI comparison.
/// In particular, a cached card cannot seed details or resume pagination.
public struct HomePreviewCard: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let cover: String?
    public let coverAspect: Double?
    public let coverBlurred: Bool

    public init(_ work: SiteWork) {
        id = work.id
        title = work.title
        cover = work.cover
        coverAspect = work.coverAspect
        coverBlurred = work.coverBlurred == true
    }
}

public struct HomePreview: Sendable {
    public let cards: [HomePreviewCard]
    fileprivate let source: String
    fileprivate let identity: String
    fileprivate let version: UUID
}

/// Serializes atomic replacements and invalidation across windows. A response
/// that started before a clear or a newer request cannot refill the cache.
actor HomePreviewStore {
    static let shared: HomePreviewStore = {
        // Old preferences lacked a session partition, so they cannot be migrated.
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("hentai-park.home-preview.") {
            defaults.removeObject(forKey: key)
        }
        return HomePreviewStore()
    }()
    private var versions = [String: UUID]()
    private let limit = 1024 * 1024
    private let budget = 32 * 1024 * 1024
    private let files = FileManager.default
    private let folder: URL?

    init(cache: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first) {
        folder = cache?.appendingPathComponent("park_cache/home_metadata", isDirectory: true)
    }

    private struct Row: Codable, Equatable {
        let card: HomePreviewCard
        let tags: [String]
        let authors: [String]
    }

    private struct Record: Codable, Equatable {
        let identity: String
        let rows: [Row]
    }

    private func file(_ source: String) -> URL? {
        let key = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder?.appendingPathComponent("entry-" + key + ".json")
    }

    func begin(_ source: String) -> UUID {
        let version = UUID()
        versions[source] = version
        return version
    }

    func invalidate(_ source: String) {
        versions[source] = nil
        if let url = file(source) { try? files.removeItem(at: url) }
    }

    func clear() {
        versions.removeAll()
        guard let folder, let entries = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for url in entries where url.lastPathComponent.hasPrefix("entry-") { try? files.removeItem(at: url) }
    }

    private func record(_ url: URL) -> Record? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit,
              let data = try? Data(contentsOf: url),
              let result = try? JSONDecoder().decode(Record.self, from: data), result.rows.count <= 40 else { return nil }
        return result
    }

    func read(_ source: String, version: UUID, identity: String?, settings: URL) throws -> HomePreview? {
        guard versions[source] == version, !Task.isCancelled, let url = file(source) else { return nil }
        guard let identity else { invalidate(source); return nil }
        var cards = [HomePreviewCard]()
        if let saved = record(url), saved.identity == identity {
            let rules: String
            do { rules = try String(contentsOf: settings, encoding: .utf8) }
            catch CocoaError.fileReadNoSuchFile { rules = "{}" }
            let filter = try ContentFilter(settingsJson: rules)
            for row in saved.rows where filter.workMatch(source: source, id: row.card.id, title: row.card.title,
                                                        tags: row.tags, authors: row.authors) == nil {
                cards.append(row.card)
            }
        } else if files.fileExists(atPath: url.path) {
            try? files.removeItem(at: url)
        }
        return HomePreview(cards: cards, source: source, identity: identity, version: version)
    }

    func save(_ preview: HomePreview, works: [SiteWork]) throws {
        guard versions[preview.source] == preview.version, !Task.isCancelled,
              let folder, let url = file(preview.source) else { return }
        let rows = works.prefix(40).map { Row(card: HomePreviewCard($0), tags: $0.tags ?? [], authors: $0.authors ?? []) }
        let value = Record(identity: preview.identity, rows: rows)
        guard !rows.isEmpty else { try? files.removeItem(at: url); return }
        guard record(url) != value else { return }
        let data = try JSONEncoder().encode(value)
        guard data.count <= limit else { try? files.removeItem(at: url); return }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let entries = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        var sizes = [(url: URL, size: Int, date: Date)]()
        for item in entries where item.lastPathComponent.hasPrefix("entry-") {
            guard let values = try? item.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            sizes.append((item, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast))
        }
        var total = sizes.reduce(0) { $0 + $1.size }
        if total > budget {
            for item in sizes.sorted(by: { $0.date < $1.date }) {
                guard total > budget else { break }
                try files.removeItem(at: item.url)
                total -= item.size
            }
        }
    }
}

extension ProgressSession {
    public func homePreview(_ library: SourceLibrary, site: InstalledSite, locale: String) async -> HomePreview? {
        let root = directory
        let version = await HomePreviewStore.shared.begin(site.key)
        do {
            let scope = try await run { store, request in
                try library.service(directory: root, request: request)
                    .homeFeedIdentity(store: store, source: site.key, request: request)
            }
            // Mandatory-login sites have no locally verifiable identity.
            let identity = scope.map { $0 + "|" + (site.entryFeed?.key ?? "") + "|" + locale }
            return try await HomePreviewStore.shared.read(site.key, version: version, identity: identity,
                                                         settings: root.appendingPathComponent("park/settings.json"))
        } catch { return nil }
    }

    public func saveHomePreview(_ preview: HomePreview, works: [SiteWork]) async {
        try? await HomePreviewStore.shared.save(preview, works: works)
    }
}
