import Foundation
import CryptoKit

/// Reading data only. Requests, headers, tokens and subscription URLs are not stored.
actor ReadingCache {
    static let shared = ReadingCache(directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("ForumReading-v1"))
    @TaskLocal static var forceNetwork = false
    enum Kind: String {
        case document, image
        var lifetime: TimeInterval { self == .image ? 7 * 86400 : 300 }
    }
    struct Key {
        let kind: Kind
        let name: String
        let generation: Int
    }
    private final class Entry {
        let data: Data
        let date: Date
        init(_ data: Data, _ date: Date) { self.data = data; self.date = date }
    }
    private let memory = NSCache<NSString, Entry>()
    private let root: URL?
    private let limit: Int
    private var generation = 0
    private var diskBytes: Int?
    private let files = FileManager.default

    init(directory: URL? = nil, limit: Int = 100 * 1024 * 1024) {
        root = directory
        self.limit = limit
        memory.totalCostLimit = 16 * 1024 * 1024
    }

    func key(_ url: URL, token: String?, kind: Kind) -> Key {
        let scope = token.map { "session:" + $0 } ?? "guest"
        let bytes = Data((scope + "\u{0}" + kind.rawValue + "\u{0}" + ForumSite.main.resolve(url).absoluteString).utf8)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return Key(kind: kind, name: hash, generation: generation)
    }

    private func file(_ key: Key) -> URL? {
        root?.appendingPathComponent(key.kind.rawValue).appendingPathComponent(key.name)
    }

    func read(_ key: Key, now: Date = Date()) -> Data? {
        guard key.generation == generation, !Self.forceNetwork else { return nil }
        let name = key.name as NSString
        if let item = memory.object(forKey: name) {
            let age = now.timeIntervalSince(item.date)
            if age >= 0 && age < key.kind.lifetime { return item.data }
            memory.removeObject(forKey: name)
        }
        guard let path = file(key),
              let date = try? path.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              now >= date, now.timeIntervalSince(date) < key.kind.lifetime,
              let data = try? Data(contentsOf: path) else { return nil }
        memory.setObject(Entry(data, date), forKey: name, cost: data.count)
        return data
    }

    func save(_ data: Data, for key: Key, response: URLResponse) {
        guard generation == key.generation, let http = response as? HTTPURLResponse else { return }
        let control = http.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        if control.contains("no-store") || data.isEmpty || data.count > min(limit, 10 * 1024 * 1024) {
            remove(key)
            return
        }
        guard http.statusCode == 200 else { return }
        memory.setObject(Entry(data, Date()), forKey: key.name as NSString, cost: data.count)
        guard let path = file(key) else { return }
        do {
            try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            let old = (try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            try data.write(to: path, options: [.atomic, .completeFileProtection])
            if let bytes = diskBytes { diskBytes = bytes + data.count - old }
            if diskBytes == nil || (diskBytes ?? 0) > limit { trim() }
        } catch { /* A full or locked disk must not block reading. */ }
    }

    func remove(_ key: Key) {
        guard generation == key.generation else { return }
        memory.removeObject(forKey: key.name as NSString)
        if let path = file(key) { try? files.removeItem(at: path) }
    }

    func clear(documentsOnly: Bool = false) {
        generation &+= 1
        memory.removeAllObjects()
        if let root {
            try? files.removeItem(at: documentsOnly ? root.appendingPathComponent(Kind.document.rawValue) : root)
        }
        diskBytes = nil
    }

    private func trim() {
        guard let root else { return }
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let items = files.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return }
        var rows: [(URL, Date, Int)] = []
        var total = 0
        for case let url as URL in items {
            guard let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true else { continue }
            let size = info.fileSize ?? 0
            total += size
            rows.append((url, info.contentModificationDate ?? .distantPast, size))
        }
        if total > limit {
            for (path, _, size) in rows.sorted(by: { $0.1 < $1.1 }) {
                if total <= limit * 9 / 10 { break }
                try? files.removeItem(at: path)
                total -= size
            }
        }
        diskBytes = total
    }
}
