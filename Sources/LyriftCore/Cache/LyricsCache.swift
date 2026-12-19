import Foundation
import OSLog

/// A cached document plus how the lookup that chose it went. The extra keys sit next to the document's
/// own, so files written before they existed, and older app versions reading newer files, keep working.
private struct CachedLyrics: Codable {
    let document: LyricsDocument
    /// The preference whose lookup settled on this document, whichever provider it came from.
    let resolvedPreference: ProviderPreference?
    /// Set when a provider that could have done better did not answer.
    let recheckAfter: Date?

    private enum CodingKeys: String, CodingKey {
        case resolvedPreference
        case recheckAfter
    }

    init(document: LyricsDocument, resolvedPreference: ProviderPreference?, recheckAfter: Date?) {
        self.document = document
        self.resolvedPreference = resolvedPreference
        self.recheckAfter = recheckAfter
    }

    init(from decoder: Decoder) throws {
        self.document = try LyricsDocument(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Unreadable bookkeeping (e.g. a preference added by a newer version) must not cost the lyrics.
        self.resolvedPreference = try? container.decodeIfPresent(ProviderPreference.self, forKey: .resolvedPreference)
        self.recheckAfter = try? container.decodeIfPresent(Date.self, forKey: .recheckAfter)
    }

    func encode(to encoder: Encoder) throws {
        try document.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(resolvedPreference, forKey: .resolvedPreference)
        try container.encodeIfPresent(recheckAfter, forKey: .recheckAfter)
    }
}

public actor LyricsCache {
    public static let syncedTTL: TimeInterval = 30 * 24 * 60 * 60
    public static let plainTTL: TimeInterval = 24 * 60 * 60
    public static let negativeCacheTTL: TimeInterval = 10 * 60
    /// How long an inconclusive lookup is served before the providers are asked again.
    public static let inconclusiveRecheckInterval: TimeInterval = 10 * 60
    public static let defaultMaxDiskEntries: Int = 500

    private static let maxNegativeEntries: Int = 256
    private static let diskTouchThrottleInterval: TimeInterval = 3600 // 1 hour
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "LyricsCache")

    private struct ActivityStamp {
        var lastLoadedDate: Date?
        var sequence: UInt64
    }

    private let lyricsDirectory: URL
    private let offsetsFileURL: URL
    private let selectionsDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let maxMemoryEntries: Int
    private let maxDiskEntries: Int
    private let clock: @Sendable () -> Date

    private var memoryLyrics: [String: CachedLyrics] = [:]
    private var memoryAccessOrder: [String] = []
    private var recentActivity: [String: ActivityStamp] = [:]
    private var activitySequenceCounter: UInt64 = 0
    private var negativeCache: [String: Date] = [:]
    private var offsets: [String: TimeInterval]?
    private var memorySelections: [String: LyricsDocument] = [:]
    private var memorySelectionOrder: [String] = []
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
        if document.isUserSelected || document.provider == .local {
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

    /// Cached lyrics that answer a lookup under `preference` without asking any provider.
    public func loadLyrics(for track: Track, preference: ProviderPreference = .auto) -> LyricsDocument? {
        guard let cached = loadEntry(for: track) else {
            return nil
        }
        if cached.document.isUserSelected {
            return cached.document
        }
        if let recheckAfter = cached.recheckAfter, clock() >= recheckAfter {
            return nil
        }
        guard cached.resolvedPreference == preference || isReusable(cached, for: track, under: preference) else {
            return nil
        }
        return cached.document
    }

    /// Whether lyrics chosen under another (or an unrecorded) preference also settle a lookup under `preference`.
    private func isReusable(_ cached: CachedLyrics, for track: Track, under preference: ProviderPreference) -> Bool {
        guard Self.isCacheCompatible(cached.document, with: preference) else {
            return false
        }
        if cached.resolvedPreference == .lrclibOnly {
            // The other providers were never asked. Only synced lyrics for this very recording make that moot.
            return cached.document.kind == .synced && LyricsService.durationTier(cached.document, for: track) == 0
        }
        return true
    }

    /// Cached lyrics worth showing when asking the providers again yields nothing better.
    public func loadFallbackLyrics(for track: Track, preference: ProviderPreference) -> LyricsDocument? {
        guard let document = loadEntry(for: track)?.document,
              document.isUserSelected || document.provider == .local || preference.providerOrder.contains(document.provider)
        else {
            return nil
        }
        return document
    }

    private func loadEntry(for track: Track) -> CachedLyrics? {
        let diskKey = track.diskCacheKey
        let legacyKey = track.cacheKey

        if let cached = memoryLyrics[diskKey] {
            if isExpired(cached.document) {
                removeFromMemory(key: diskKey)
                removeDiskFiles(primaryKey: diskKey, legacyKey: legacyKey)
                recentActivity.removeValue(forKey: diskKey)
                recentActivity.removeValue(forKey: legacyKey)
                return nil
            }
            touchMemoryKey(diskKey)
            recordLoadActivity(forKey: diskKey)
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

        let data: Data
        do {
            data = try Data(contentsOf: targetURL)
        } catch {
            Self.logger.error("Failed to read cached lyrics at \(targetURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }

        let decoded: CachedLyrics
        do {
            decoded = try decoder.decode(CachedLyrics.self, from: data)
        } catch {
            Self.logger.error("Discarding corrupt cached lyrics at \(targetURL.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            removeFile(at: targetURL)
            return nil
        }

        if isExpired(decoded.document) {
            removeFile(at: targetURL)
            return nil
        }

        storeInMemory(decoded, forKey: diskKey)
        let fileStem = targetURL.deletingPathExtension().lastPathComponent
        recordLoadActivity(forKey: fileStem)
        if fileStem != diskKey {
            recordLoadActivity(forKey: diskKey)
        }
        markRecentlyUsedIfStale(targetURL)
        return decoded
    }

    /// Disk eviction removes the files with the oldest modification date first.
    /// Throttled to avoid redundant `utimes` syscalls when a file's mtime is already fresh.
    private func markRecentlyUsedIfStale(_ url: URL) {
        let now = clock()
        let existing = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let existing, now.timeIntervalSince(existing) <= Self.diskTouchThrottleInterval {
            return
        }
        do {
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
        } catch {
            // Only the eviction order suffers, e.g. when the system purged the caches folder.
            Self.logger.debug("Failed to mark \(url.lastPathComponent, privacy: .public) as used: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// - Parameters:
    ///   - resolvedPreference: The preference whose lookup chose `document`; later lookups under it reuse the
    ///     document even if it came from a less preferred provider.
    ///   - isConclusive: `false` if a provider that could have done better did not answer, so the lookup
    ///     is worth repeating after `inconclusiveRecheckInterval`.
    public func saveLyrics(
        _ document: LyricsDocument,
        for track: Track,
        resolvedPreference: ProviderPreference? = nil,
        isConclusive: Bool = true
    ) {
        let entry = CachedLyrics(
            document: document,
            resolvedPreference: resolvedPreference,
            recheckAfter: isConclusive ? nil : clock().addingTimeInterval(Self.inconclusiveRecheckInterval)
        )
        let diskKey = track.diskCacheKey
        let legacyKey = track.cacheKey
        clearNegativeCache(forDiskKey: diskKey)
        storeInMemory(entry, forKey: diskKey)
        recordSaveActivity(forKey: diskKey)

        _ = ensureDiskEntryCount()

        let fm = FileManager.default
        let fileURL = lyricsFileURL(forKey: diskKey)
        let existedBefore = fm.fileExists(atPath: fileURL.path)

        do {
            let data = try encoder.encode(entry)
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
        recentActivity.removeAll()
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

    public var inMemorySelectionCount: Int {
        memorySelections.count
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
        if offsets == nil {
            // The file exists but still cannot be read; saving would replace it.
            setAsideUnreadableOffsets()
        }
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
            touchSelectionKey(key)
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
            storeSelectionInMemory(selected, forKey: key)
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
        storeSelectionInMemory(selected, forKey: key)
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
        removeSelectionFromMemory(key: key)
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

    private func storeInMemory(_ entry: CachedLyrics, forKey key: String) {
        memoryLyrics[key] = entry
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

    private func storeSelectionInMemory(_ document: LyricsDocument, forKey key: String) {
        memorySelections[key] = document
        touchSelectionKey(key)
        while memorySelectionOrder.count > maxMemoryEntries {
            let evicted = memorySelectionOrder.removeFirst()
            memorySelections.removeValue(forKey: evicted)
        }
    }

    private func removeSelectionFromMemory(key: String) {
        memorySelections.removeValue(forKey: key)
        if let idx = memorySelectionOrder.firstIndex(of: key) {
            memorySelectionOrder.remove(at: idx)
        }
    }

    private func touchSelectionKey(_ key: String) {
        if let idx = memorySelectionOrder.firstIndex(of: key) {
            memorySelectionOrder.remove(at: idx)
        }
        memorySelectionOrder.append(key)
    }

    private func nextActivitySequence() -> UInt64 {
        activitySequenceCounter &+= 1
        return activitySequenceCounter
    }

    private func recordSaveActivity(forKey key: String) {
        pruneActivityIfNeeded()
        recentActivity[key] = ActivityStamp(lastLoadedDate: nil, sequence: nextActivitySequence())
    }

    private func recordLoadActivity(forKey key: String) {
        pruneActivityIfNeeded()
        recentActivity[key] = ActivityStamp(lastLoadedDate: clock(), sequence: nextActivitySequence())
    }

    private func pruneActivityIfNeeded() {
        let cap = max(maxDiskEntries * 2, 1024)
        guard recentActivity.count >= cap else { return }
        let sortedKeys = recentActivity.sorted { $0.value.sequence < $1.value.sequence }
        let dropCount = recentActivity.count - (cap / 2)
        for item in sortedKeys.prefix(dropCount) {
            recentActivity.removeValue(forKey: item.key)
        }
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

        let dated: [(url: URL, effectiveDate: Date, sequence: UInt64)] = jsonFiles.map { url in
            let key = url.deletingPathExtension().lastPathComponent
            let diskModified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let activity = recentActivity[key]
            let effectiveDate = activity?.lastLoadedDate.map { max(diskModified, $0) } ?? diskModified
            return (url, effectiveDate, activity?.sequence ?? 0)
        }
        let sorted = dated.sorted { lhs, rhs in
            if abs(lhs.effectiveDate.timeIntervalSince(rhs.effectiveDate)) > 1.0 {
                return lhs.effectiveDate < rhs.effectiveDate
            }
            if lhs.sequence != rhs.sequence {
                return lhs.sequence < rhs.sequence
            }
            if lhs.effectiveDate != rhs.effectiveDate {
                return lhs.effectiveDate < rhs.effectiveDate
            }
            return lhs.url.lastPathComponent < rhs.url.lastPathComponent
        }

        let lowWaterMark = max(1, Int((Double(maxDiskEntries) * 0.9).rounded(.down)))
        let excessCount = sorted.count - lowWaterMark
        for item in sorted.prefix(excessCount) {
            let key = item.url.deletingPathExtension().lastPathComponent
            removeFile(at: item.url)
            removeFromMemory(key: key)
            recentActivity.removeValue(forKey: key)
        }
    }

    /// The next save rewrites the whole file, which would destroy every offset that might still be recoverable.
    private func setAsideUnreadableOffsets() {
        let backupURL = offsetsFileURL.deletingPathExtension().appendingPathExtension("unreadable.json")
        do {
            if FileManager.default.fileExists(atPath: backupURL.path) {
                try FileManager.default.removeItem(at: backupURL)
            }
            try FileManager.default.moveItem(at: offsetsFileURL, to: backupURL)
        } catch {
            Self.logger.error("Failed to set aside the unreadable offsets file: \(error.localizedDescription, privacy: .public)")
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
            // Any other error may be temporary, so the next access tries to read the file again.
            if error is DecodingError {
                setAsideUnreadableOffsets()
                offsets = [:]
            }
            return [:]
        }
    }
}
