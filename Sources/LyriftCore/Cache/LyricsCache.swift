import Foundation
import OSLog

public actor LyricsCache {
    public static let syncedTTL: TimeInterval = 30 * 24 * 60 * 60
    public static let plainTTL: TimeInterval = 24 * 60 * 60
    public static let negativeCacheTTL: TimeInterval = 10 * 60
    public static let defaultMaxDiskEntries: Int = 500

    private static let maxNegativeEntries: Int = 256
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "LyricsCache")

    private let lyricsDirectory: URL
    private let offsetsFileURL: URL
    private let selectionsDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let maxMemoryEntries: Int
    private let maxDiskEntries: Int
    private let clock: @Sendable () -> Date

    private var memoryLyrics: [String: LyricsDocument] = [:]
    private var memoryAccessOrder: [String] = []
    private var negativeCache: [String: Date] = [:]
    private var offsets: [String: TimeInterval]?
    private var memorySelections: [String: LyricsDocument] = [:]
    private var knownMissingSelections: Set<String> = []
    private var cachedDiskEntryCount: Int?

    public init(
        baseCacheDirectory: URL? = nil,
        baseSupportDirectory: URL? = nil,
        maxMemoryEntries: Int = 64,
        maxDiskEntries: Int = LyricsCache.defaultMaxDiskEntries,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.maxMemoryEntries = max(1, maxMemoryEntries)
        self.maxDiskEntries = max(1, maxDiskEntries)
        self.clock = now

        let fm = FileManager.default
        let cacheRoot = baseCacheDirectory
            ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Lyrift", isDirectory: true)
        let supportRoot = baseSupportDirectory
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Lyrift", isDirectory: true)

        self.lyricsDirectory = cacheRoot.appendingPathComponent("lyrics", isDirectory: true)
        self.offsetsFileURL = supportRoot.appendingPathComponent("offsets.json", isDirectory: false)
        self.selectionsDirectory = supportRoot.appendingPathComponent("selections", isDirectory: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        do {
            try fm.createDirectory(at: lyricsDirectory, withIntermediateDirectories: true)
        } catch {
            Self.logger.error("Failed to create lyrics cache directory: \(error.localizedDescription, privacy: .public)")
        }
        do {
            try fm.createDirectory(at: supportRoot, withIntermediateDirectories: true)
        } catch {
            Self.logger.error("Failed to create support directory: \(error.localizedDescription, privacy: .public)")
        }
    }

    public static func ttl(for kind: LyricsKind) -> TimeInterval {
        switch kind {
        case .synced, .instrumental:
            return syncedTTL
        case .plain:
            return plainTTL
        }
    }

    public static func ttl(for document: LyricsDocument) -> TimeInterval {
        if document.isUserSelected {
            return syncedTTL
        }
        return ttl(for: document.kind)
    }

    public static func isCacheCompatible(_ document: LyricsDocument, with preference: ProviderPreference) -> Bool {
        if document.isUserSelected {
            return true
        }
        switch preference {
        case .auto:
            return true
        case .lrclibOnly:
            return document.provider == .lrclib
        case .neteaseFirst:
            if document.provider == .netease {
                return true
            }
            return document.hasTranslation
        case .kugouFirst:
            return document.provider == .kugou
        }
    }

    public func loadLyrics(for track: Track, preference: ProviderPreference = .auto) -> LyricsDocument? {
        let diskKey = track.diskCacheKey
        let legacyKey = track.cacheKey

        if let cached = memoryLyrics[diskKey] {
            if isExpired(cached) {
                removeFromMemory(key: diskKey)
                removeDiskFiles(primaryKey: diskKey, legacyKey: legacyKey)
                return nil
            }
            guard Self.isCacheCompatible(cached, with: preference) else {
                return nil
            }
            touchMemoryKey(diskKey)
            return cached
        }

        let fm = FileManager.default
        let primaryURL = lyricsFileURL(forKey: diskKey)
        let legacyURL = lyricsFileURL(forKey: legacyKey)

        let targetURL: URL
        if fm.fileExists(atPath: primaryURL.path) {
            targetURL = primaryURL
        } else if legacyKey != diskKey, fm.fileExists(atPath: legacyURL.path) {
            targetURL = legacyURL
        } else {
            return nil
        }

        let decoded: LyricsDocument
        do {
            let data = try Data(contentsOf: targetURL)
            decoded = try decoder.decode(LyricsDocument.self, from: data)
        } catch {
            Self.logger.error("Failed to read/decode cached lyrics at \(targetURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }

        if isExpired(decoded) {
            removeFile(at: targetURL)
            return nil
        }

        storeInMemory(decoded, forKey: diskKey)
        guard Self.isCacheCompatible(decoded, with: preference) else {
            return nil
        }
        return decoded
    }

    public func saveLyrics(_ document: LyricsDocument, for track: Track) {
        let diskKey = track.diskCacheKey
        let legacyKey = track.cacheKey
        clearNegativeCache(forDiskKey: diskKey)
        storeInMemory(document, forKey: diskKey)

        _ = ensureDiskEntryCount()

        let fm = FileManager.default
        let fileURL = lyricsFileURL(forKey: diskKey)
        let existedBefore = fm.fileExists(atPath: fileURL.path)

        do {
            let data = try encoder.encode(document)
            try data.write(to: fileURL, options: .atomic)
            if !existedBefore {
                cachedDiskEntryCount = (cachedDiskEntryCount ?? 0) + 1
            }
        } catch {
            Self.logger.error("Failed to save cached lyrics for \(diskKey, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }

        // Remove superseded legacy filename so disk entry counts and eviction stay accurate.
        if legacyKey != diskKey {
            let legacyURL = lyricsFileURL(forKey: legacyKey)
            if fm.fileExists(atPath: legacyURL.path) {
                removeFile(at: legacyURL)
            }
        }

        if (cachedDiskEntryCount ?? 0) > maxDiskEntries {
            evictOldestDiskEntriesIfNeeded()
        }
    }

    public func recordNotFound(for track: Track, preference: ProviderPreference = .auto) {
        let now = clock()
        if negativeCache.count >= Self.maxNegativeEntries {
            pruneNegativeCache(now: now)
        }
        if negativeCache.count >= Self.maxNegativeEntries,
           let oldest = negativeCache.min(by: { $0.value < $1.value })?.key
        {
            negativeCache.removeValue(forKey: oldest)
        }
        negativeCache[negativeKey(forDiskKey: track.diskCacheKey, preference: preference)] = now
    }

    public func isNegativelyCached(for track: Track, preference: ProviderPreference = .auto) -> Bool {
        let key = negativeKey(forDiskKey: track.diskCacheKey, preference: preference)
        guard let recordedAt = negativeCache[key] else {
            return false
        }
        if clock().timeIntervalSince(recordedAt) < Self.negativeCacheTTL {
            return true
        }
        negativeCache.removeValue(forKey: key)
        return false
    }

    public func clearLyricsCache() {
        memoryLyrics.removeAll()
        memoryAccessOrder.removeAll()
        negativeCache.removeAll()

        let fm = FileManager.default
        do {
            let files = try fm.contentsOfDirectory(at: lyricsDirectory, includingPropertiesForKeys: nil)
            var allRemoved = true
            for file in files {
                do {
                    try fm.removeItem(at: file)
                } catch {
                    allRemoved = false
                    Self.logger.error("Failed to delete cached file \(file.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
            cachedDiskEntryCount = allRemoved ? 0 : nil
        } catch {
            Self.logger.error("Failed to list lyrics cache directory during clear: \(error.localizedDescription, privacy: .public)")
            cachedDiskEntryCount = nil
        }
    }

    public var inMemoryEntryCount: Int {
        memoryLyrics.count
    }

    public func cachedTrackCount() -> Int {
        ensureDiskEntryCount()
    }

    public func loadOffset(for track: Track) -> TimeInterval {
        let map = loadOffsetsIfNeeded()
        if let value = map[track.diskCacheKey] {
            return value
        }
        return map[track.cacheKey] ?? 0
    }

    public func saveOffset(_ offset: TimeInterval, for track: Track) {
        var map = loadOffsetsIfNeeded()
        let rounded = (offset * 100).rounded() / 100
        let diskKey = track.diskCacheKey
        let legacyKey = track.cacheKey

        // Migrate away from legacy cacheKey so resetting to 0 never falls back to a stale entry.
        if legacyKey != diskKey {
            map.removeValue(forKey: legacyKey)
        }
        if abs(rounded) < 0.001 {
            map.removeValue(forKey: diskKey)
        } else {
            map[diskKey] = rounded
        }
        offsets = map

        do {
            let data = try encoder.encode(map)
            try data.write(to: offsetsFileURL, options: .atomic)
        } catch {
            Self.logger.error("Failed to save offsets file: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Manual Selections

    /// Manual lyrics choices live in Application Support, outside the evictable lyrics cache:
    /// they never expire, are never evicted, and survive "Clear Cache".
    public func loadUserSelection(for track: Track) -> LyricsDocument? {
        let key = track.diskCacheKey
        if let selected = memorySelections[key] {
            return selected
        }
        if knownMissingSelections.contains(key) {
            return nil
        }
        let url = selectionFileURL(forKey: key)
        guard FileManager.default.fileExists(atPath: url.path) else {
            rememberMissingSelection(key)
            return nil
        }
        do {
            let selected = try decoder.decode(LyricsDocument.self, from: Data(contentsOf: url))
            memorySelections[key] = selected
            return selected
        } catch {
            Self.logger.error("Discarding unreadable lyrics selection \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: url)
            rememberMissingSelection(key)
            return nil
        }
    }

    public func saveUserSelection(_ document: LyricsDocument, for track: Track) {
        let key = track.diskCacheKey
        let selected = document.isUserSelected ? document : document.markingUserSelected(true)
        memorySelections[key] = selected
        knownMissingSelections.remove(key)
        clearNegativeCache(forDiskKey: key)

        do {
            try FileManager.default.createDirectory(at: selectionsDirectory, withIntermediateDirectories: true)
            try encoder.encode(selected).write(to: selectionFileURL(forKey: key), options: .atomic)
        } catch {
            Self.logger.error("Failed to save lyrics selection for \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    public func removeUserSelection(for track: Track) {
        let key = track.diskCacheKey
        memorySelections.removeValue(forKey: key)
        rememberMissingSelection(key)
        let url = selectionFileURL(forKey: key)
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                Self.logger.error("Failed to remove lyrics selection \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        // Drop a pre-migration choice stored in the regular cache so it cannot be resurrected.
        removeFromMemory(key: key)
        removeDiskFiles(primaryKey: key, legacyKey: track.cacheKey)
    }

    // MARK: - Private Helpers

    private func selectionFileURL(forKey key: String) -> URL {
        selectionsDirectory.appendingPathComponent("\(key).json", isDirectory: false)
    }

    private func rememberMissingSelection(_ key: String) {
        if knownMissingSelections.count >= 4_096 {
            knownMissingSelections.removeAll(keepingCapacity: true)
        }
        knownMissingSelections.insert(key)
    }

    private func lyricsFileURL(forKey key: String) -> URL {
        lyricsDirectory.appendingPathComponent("\(key).json", isDirectory: false)
    }

    private func negativeKey(forDiskKey diskKey: String, preference: ProviderPreference) -> String {
        "\(diskKey)::\(preference.rawValue)"
    }

    private func clearNegativeCache(forDiskKey diskKey: String) {
        let prefix = "\(diskKey)::"
        negativeCache = negativeCache.filter { !$0.key.hasPrefix(prefix) }
    }

    private func pruneNegativeCache(now: Date) {
        negativeCache = negativeCache.filter { now.timeIntervalSince($0.value) < Self.negativeCacheTTL }
    }

    private func isExpired(_ document: LyricsDocument) -> Bool {
        clock().timeIntervalSince(document.fetchedAt) >= Self.ttl(for: document)
    }

    private func storeInMemory(_ document: LyricsDocument, forKey key: String) {
        memoryLyrics[key] = document
        touchMemoryKey(key)
        while memoryAccessOrder.count > maxMemoryEntries {
            let evicted = memoryAccessOrder.removeFirst()
            memoryLyrics.removeValue(forKey: evicted)
        }
    }

    private func removeFromMemory(key: String) {
        memoryLyrics.removeValue(forKey: key)
        if let idx = memoryAccessOrder.firstIndex(of: key) {
            memoryAccessOrder.remove(at: idx)
        }
    }

    private func touchMemoryKey(_ key: String) {
        if let idx = memoryAccessOrder.firstIndex(of: key) {
            memoryAccessOrder.remove(at: idx)
        }
        memoryAccessOrder.append(key)
    }

    private func ensureDiskEntryCount() -> Int {
        if let cachedDiskEntryCount {
            return cachedDiskEntryCount
        }
        let fm = FileManager.default
        do {
            let files = try fm.contentsOfDirectory(at: lyricsDirectory, includingPropertiesForKeys: nil)
            let count = files.filter { $0.pathExtension == "json" }.count
            cachedDiskEntryCount = count
            return count
        } catch {
            Self.logger.error("Failed to count cached lyrics files: \(error.localizedDescription, privacy: .public)")
            return 0
        }
    }

    private func removeDiskFiles(primaryKey: String, legacyKey: String) {
        let fm = FileManager.default
        let primaryURL = lyricsFileURL(forKey: primaryKey)
        if fm.fileExists(atPath: primaryURL.path) {
            removeFile(at: primaryURL)
        }
        if legacyKey != primaryKey {
            let legacyURL = lyricsFileURL(forKey: legacyKey)
            if fm.fileExists(atPath: legacyURL.path) {
                removeFile(at: legacyURL)
            }
        }
    }

    private func removeFile(at url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
            if let current = cachedDiskEntryCount {
                cachedDiskEntryCount = max(0, current - 1)
            }
        } catch {
            Self.logger.error("Failed to remove cached file \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func evictOldestDiskEntriesIfNeeded() {
        let fm = FileManager.default
        let files: [URL]
        do {
            files = try fm.contentsOfDirectory(
                at: lyricsDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            Self.logger.error("Failed to list lyrics cache directory for eviction: \(error.localizedDescription, privacy: .public)")
            return
        }

        let jsonFiles = files.filter { $0.pathExtension == "json" }
        cachedDiskEntryCount = jsonFiles.count
        guard jsonFiles.count > maxDiskEntries else { return }

        let dated: [(url: URL, modified: Date)] = jsonFiles.map { url in
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (url, modified)
        }
        let sorted = dated.sorted { lhs, rhs in
            if lhs.modified != rhs.modified {
                return lhs.modified < rhs.modified
            }
            return lhs.url.lastPathComponent < rhs.url.lastPathComponent
        }

        let excessCount = sorted.count - maxDiskEntries
        for item in sorted.prefix(excessCount) {
            let key = item.url.deletingPathExtension().lastPathComponent
            removeFile(at: item.url)
            removeFromMemory(key: key)
        }
    }

    private func loadOffsetsIfNeeded() -> [String: TimeInterval] {
        if let offsets {
            return offsets
        }
        guard FileManager.default.fileExists(atPath: offsetsFileURL.path) else {
            offsets = [:]
            return [:]
        }
        do {
            let data = try Data(contentsOf: offsetsFileURL)
            let decoded = try decoder.decode([String: TimeInterval].self, from: data)
            offsets = decoded
            return decoded
        } catch {
            Self.logger.error("Failed to read/decode offsets file: \(error.localizedDescription, privacy: .public)")
            offsets = [:]
            return [:]
        }
    }
}
