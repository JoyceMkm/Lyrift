import Foundation

public actor LyricsCache {
    private let lyricsDirectory: URL
    private let offsetsFileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let maxMemoryEntries: Int
    private var memoryLyrics: [String: LyricsDocument] = [:]
    private var memoryAccessOrder: [String] = []
    private var offsets: [String: TimeInterval]?

    public init(
        baseCacheDirectory: URL? = nil,
        baseSupportDirectory: URL? = nil,
        maxMemoryEntries: Int = 64
    ) {
        self.maxMemoryEntries = max(1, maxMemoryEntries)
        let fm = FileManager.default
        let cacheRoot = baseCacheDirectory
            ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Lyrift", isDirectory: true)
        let supportRoot = baseSupportDirectory
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("Lyrift", isDirectory: true)

        self.lyricsDirectory = cacheRoot.appendingPathComponent("lyrics", isDirectory: true)
        self.offsetsFileURL = supportRoot.appendingPathComponent("offsets.json", isDirectory: false)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        try? fm.createDirectory(at: lyricsDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: supportRoot, withIntermediateDirectories: true)
    }

    public func loadLyrics(for track: Track) -> LyricsDocument? {
        let key = track.cacheKey
        if let cached = memoryLyrics[key] {
            touchMemoryKey(key)
            return cached
        }
        let fileURL = lyricsDirectory.appendingPathComponent("\(key).json")
        guard
            let data = try? Data(contentsOf: fileURL),
            let decoded = try? decoder.decode(LyricsDocument.self, from: data)
        else {
            return nil
        }
        storeInMemory(decoded, forKey: key)
        return decoded
    }

    public func saveLyrics(_ document: LyricsDocument, for track: Track) {
        let key = track.cacheKey
        storeInMemory(document, forKey: key)
        let fileURL = lyricsDirectory.appendingPathComponent("\(key).json")
        if let data = try? encoder.encode(document) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    public func clearLyricsCache() {
        memoryLyrics.removeAll()
        memoryAccessOrder.removeAll()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: lyricsDirectory, includingPropertiesForKeys: nil) {
            for file in files {
                try? fm.removeItem(at: file)
            }
        }
    }

    public var inMemoryEntryCount: Int {
        memoryLyrics.count
    }

    private func storeInMemory(_ document: LyricsDocument, forKey key: String) {
        memoryLyrics[key] = document
        touchMemoryKey(key)
        while memoryAccessOrder.count > maxMemoryEntries {
            let evicted = memoryAccessOrder.removeFirst()
            memoryLyrics.removeValue(forKey: evicted)
        }
    }

    private func touchMemoryKey(_ key: String) {
        if let idx = memoryAccessOrder.firstIndex(of: key) {
            memoryAccessOrder.remove(at: idx)
        }
        memoryAccessOrder.append(key)
    }

    public func cachedTrackCount() -> Int {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: lyricsDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.count
    }

    public func loadOffset(for track: Track) -> TimeInterval {
        let map = loadOffsetsIfNeeded()
        return map[track.cacheKey] ?? 0
    }

    public func saveOffset(_ offset: TimeInterval, for track: Track) {
        var map = loadOffsetsIfNeeded()
        let rounded = (offset * 100).rounded() / 100
        if abs(rounded) < 0.001 {
            map.removeValue(forKey: track.cacheKey)
        } else {
            map[track.cacheKey] = rounded
        }
        offsets = map
        if let data = try? encoder.encode(map) {
            try? data.write(to: offsetsFileURL, options: .atomic)
        }
    }

    private func loadOffsetsIfNeeded() -> [String: TimeInterval] {
        if let offsets {
            return offsets
        }
        guard
            let data = try? Data(contentsOf: offsetsFileURL),
            let decoded = try? decoder.decode([String: TimeInterval].self, from: data)
        else {
            offsets = [:]
            return [:]
        }
        offsets = decoded
        return decoded
    }
}
