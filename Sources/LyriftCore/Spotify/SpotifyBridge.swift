import AppKit
import CoreServices
import Foundation
import os
import OSLog

public protocol SpotifyBridgeProtocol: Sendable {
    func isSpotifyRunning() -> Bool
    func fetchSnapshot() async throws -> PlaybackSnapshot
    func fetchSnapshot(lastKnownTrack: Track?) async throws -> PlaybackSnapshot
    func playPause() async throws
    func nextTrack() async throws
    func previousTrack() async throws
    func seek(to position: TimeInterval) async throws
    func checkAutomationPermissionSilently() -> Bool?
    func invalidateProcessCache()
}

public extension SpotifyBridgeProtocol {
    func fetchSnapshot(lastKnownTrack: Track?) async throws -> PlaybackSnapshot {
        try await fetchSnapshot()
    }

    func seek(to position: TimeInterval) async throws {
        throw SpotifyBridgeError.scriptExecutionFailed("Seeking is not supported by this Spotify bridge")
    }

    func checkAutomationPermissionSilently() -> Bool? {
        nil
    }

    func invalidateProcessCache() {}
}

enum SpotifyAppleEventProperty: Equatable, Sendable {
    case playerState
    case playerPosition
    case trackID
    case trackName
    case trackArtist
    case trackAlbum
    case trackDuration
}

enum SpotifyAppleEventCommand: Equatable, Sendable {
    case playPause
    case nextTrack
    case previousTrack
    case setPlayerPosition(TimeInterval)
}

enum SpotifyAppleEventValue: Equatable, Sendable {
    case playbackStatus(PlaybackStatus)
    case string(String)
    case double(Double)
    case missing
}

protocol SpotifyAppleEventClient: Sendable {
    func getProperty(
        _ property: SpotifyAppleEventProperty,
        targetPID: pid_t,
        timeout: TimeInterval
    ) throws -> SpotifyAppleEventValue

    func sendCommand(
        _ command: SpotifyAppleEventCommand,
        targetPID: pid_t,
        timeout: TimeInterval
    ) throws

    func checkAutomationPermissionSilently(targetPID: pid_t) -> OSStatus
}

/// Native macOS bridge to the Spotify desktop app.
///
/// Design notes on thread safety & responsiveness:
/// - Apple's Thread Safety Summary marks `NSAppleScript` as main-thread-only, which means
///   running `NSAppleScript` on `@MainActor` can freeze the UI if Spotify hangs or awaits TCC,
///   while running `NSAppleScript` on a background queue is unsupported.
/// - Instead, runtime IPC sends direct Apple Events via `NSAppleEventDescriptor.sendEvent(options:timeout:)`
///   (which wraps CoreServices' thread-safe `AESendMessage` using an anonymous per-call Mach reply port)
///   serialized on a dedicated background `DispatchQueue`, with an explicit short timeout (`defaultTimeout = 1.5s`).
/// - All four-character codes are verified directly against `/Applications/Spotify.app`'s official `.sdef`
///   (`spfy`, `pPlS`, `ePlS`, `kPSS`/`kPSP`/`kPSp`, `pPos`, `pTrk`, `ID  `, `pnam`, `pArt`, `pAlb`, `pDur`,
///   `PlPs`, `Next`, `Prev`).
/// - Targeting Spotify by its live `pid_t` (`typeKernelProcessID`) guarantees we never spawn external
///   `osascript` processes and never accidentally launch Spotify when it is closed.
/// - `ScriptKind` / `allScriptSources` retain the equivalent AppleScript definitions (each wrapped in
///   `with timeout of 2 seconds ... end timeout` and without `artwork url`) as compile-checked `.sdef`
///   reference scripts.
public final class AppleEventSpotifyBridge: SpotifyBridgeProtocol, Sendable {
    public static let spotifyBundleIdentifier = "com.spotify.client"
    public static let defaultTimeout: TimeInterval = 1.5
    /// Round trips slower than this make the position timestamp too uncertain, so it is re-read once.
    static let slowPositionReadThreshold: TimeInterval = 0.12

    private static let logger = Logger(subsystem: "com.lyrift.app", category: "SpotifyBridge")

    private let queue = DispatchQueue(
        label: "com.lyrift.spotify.appleevents",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
    private let client: any SpotifyAppleEventClient
    private let runningPIDProvider: @Sendable () -> pid_t?
    private let clock: @Sendable () -> Date
    private let timeout: TimeInterval
    private let cachedPIDLock = OSAllocatedUnfairLock<pid_t?>(initialState: nil)
    private let cachedTrackLock = OSAllocatedUnfairLock<Track?>(initialState: nil)

    enum ScriptKind: Hashable, CaseIterable {
        case lightweightSnapshot
        case fullSnapshot
        case playPause
        case nextTrack
        case previousTrack
        case seek

        var source: String {
            switch self {
            case .lightweightSnapshot:
                return """
                with timeout of 2 seconds
                    tell application "Spotify"
                        set currentState to "stopped"
                        if player state is playing then
                            set currentState to "playing"
                        else if player state is paused then
                            set currentState to "paused"
                        end if
                        if currentState is "stopped" then
                            return {"stopped", "", 0}
                        end if
                        set trackID to ""
                        set trackPosition to 0
                        try
                            set trackID to id of current track
                        end try
                        try
                            set trackPosition to player position
                        end try
                        return {currentState, trackID, trackPosition}
                    end tell
                end timeout
                """
            case .fullSnapshot:
                return """
                with timeout of 2 seconds
                    tell application "Spotify"
                        set currentState to "stopped"
                        if player state is playing then
                            set currentState to "playing"
                        else if player state is paused then
                            set currentState to "paused"
                        end if
                        if currentState is "stopped" then
                            return {"stopped", "", "", "", "", 0, 0}
                        end if
                        set currentTrack to current track
                        set trackID to ""
                        set trackName to ""
                        set trackArtist to ""
                        set trackAlbum to ""
                        set trackDuration to 0
                        set trackPosition to 0
                        try
                            set trackID to id of currentTrack
                        end try
                        try
                            set trackName to name of currentTrack
                        end try
                        try
                            set trackArtist to artist of currentTrack
                        end try
                        try
                            set trackAlbum to album of currentTrack
                        end try
                        try
                            set trackDuration to duration of currentTrack
                        end try
                        try
                            set trackPosition to player position
                        end try
                        return {currentState, trackID, trackName, trackArtist, trackAlbum, trackDuration, trackPosition}
                    end tell
                end timeout
                """
            case .playPause:
                return """
                with timeout of 2 seconds
                    tell application "Spotify" to playpause
                end timeout
                """
            case .nextTrack:
                return """
                with timeout of 2 seconds
                    tell application "Spotify" to next track
                end timeout
                """
            case .previousTrack:
                return """
                with timeout of 2 seconds
                    tell application "Spotify" to previous track
                end timeout
                """
            case .seek:
                return """
                with timeout of 2 seconds
                    tell application "Spotify" to set player position to 0
                end timeout
                """
            }
        }
    }

    static var allScriptSources: [String] {
        ScriptKind.allCases.map(\.source)
    }

    public convenience init() {
        self.init(
            client: LiveSpotifyAppleEventClient(),
            timeout: Self.defaultTimeout,
            runningPIDProvider: Self.liveSpotifyPID
        )
    }

    init(
        client: any SpotifyAppleEventClient,
        timeout: TimeInterval = AppleEventSpotifyBridge.defaultTimeout,
        runningPIDProvider: @escaping @Sendable () -> pid_t?,
        clock: @escaping @Sendable () -> Date = PlaybackClock.now
    ) {
        self.client = client
        self.timeout = timeout
        self.runningPIDProvider = runningPIDProvider
        self.clock = clock
    }

    public func isSpotifyRunning() -> Bool {
        resolveRunningPID() != nil
    }

    public func invalidateProcessCache() {
        cachedPIDLock.withLock { $0 = nil }
        cachedTrackLock.withLock { $0 = nil }
    }

    public func checkAutomationPermissionSilently() -> Bool? {
        guard let pid = resolveRunningPID() else {
            return nil
        }
        let status = client.checkAutomationPermissionSilently(targetPID: pid)
        if status == OSStatus(procNotFound) || status == OSStatus(connectionInvalid) {
            invalidateProcessCache()
            if let refreshedPID = runningPIDProvider(), refreshedPID != pid {
                cachedPIDLock.withLock { $0 = refreshedPID }
                let retryStatus = client.checkAutomationPermissionSilently(targetPID: refreshedPID)
                return Self.mapPermissionStatus(retryStatus)
            }
            return nil
        }
        return Self.mapPermissionStatus(status)
    }

    public func fetchSnapshot() async throws -> PlaybackSnapshot {
        try await fetchSnapshot(lastKnownTrack: nil)
    }

    /// Two-tier Spotify snapshot fetch:
    /// - When Spotify is stopped, queries only `player state` (1 Apple Event).
    /// - When Spotify's current non-empty track `id` matches the cached track (or `lastKnownTrack`),
    ///   queries only `{player state, id of current track, player position}` (3 Apple Events) and reuses
    ///   cached metadata.
    /// - Only fetches `{name, artist, album, duration}` when the track ID changed or is empty.
    ///   Never fetches `artwork url`.
    public func fetchSnapshot(lastKnownTrack: Track?) async throws -> PlaybackSnapshot {
        guard resolveRunningPID() != nil else {
            cachedTrackLock.withLock { $0 = nil }
            return .idle
        }

        return try await runOnQueue(operationName: "fetchSnapshot") { [self] in
            try withResolvedPID { pid in
                let stateValue = try client.getProperty(.playerState, targetPID: pid, timeout: timeout)
                let status: PlaybackStatus
                if case let .playbackStatus(resolved) = stateValue {
                    status = resolved
                } else {
                    status = .stopped
                }

                if status == .stopped {
                    cachedTrackLock.withLock { $0 = nil }
                    return PlaybackSnapshot(
                        status: .stopped,
                        track: nil,
                        position: 0,
                        capturedAt: clock(),
                        isSpotifyRunning: true
                    )
                }

                let trackID = stringValue(from: try client.getProperty(.trackID, targetPID: pid, timeout: timeout))

                // Fast path: reuse cached metadata when current track ID matches a known non-empty track ID.
                if !trackID.isEmpty, let reusableTrack = resolveReusableTrack(for: trackID, hint: lastKnownTrack) {
                    let sample = try samplePosition(pid: pid)
                    return PlaybackSnapshot(
                        status: status,
                        track: reusableTrack,
                        position: sample.position,
                        capturedAt: sample.capturedAt,
                        isSpotifyRunning: true,
                        positionUncertainty: sample.uncertainty
                    )
                }

                // Full path: track changed or track ID is empty — fetch core metadata.
                let name = stringValue(from: try client.getProperty(.trackName, targetPID: pid, timeout: timeout))
                if name.isEmpty && trackID.isEmpty {
                    throw SpotifyBridgeError.scriptExecutionFailed("Spotify track metadata is temporarily unavailable")
                }

                let artist = stringValue(from: try client.getProperty(.trackArtist, targetPID: pid, timeout: timeout))
                let album = stringValue(from: try client.getProperty(.trackAlbum, targetPID: pid, timeout: timeout))
                let rawDuration = doubleValue(from: try client.getProperty(.trackDuration, targetPID: pid, timeout: timeout))

                let sample = try samplePosition(pid: pid)
                let position = sample.position
                let durationSeconds = Self.normalizeDuration(rawDuration, position: position)

                let track = Track(
                    id: trackID,
                    name: name,
                    artist: artist,
                    album: album,
                    duration: durationSeconds
                )

                cachedTrackLock.withLock { cached in
                    cached = trackID.isEmpty ? nil : track
                }

                return PlaybackSnapshot(
                    status: status,
                    track: track,
                    position: position,
                    capturedAt: sample.capturedAt,
                    isSpotifyRunning: true,
                    positionUncertainty: sample.uncertainty
                )
            }
        }
    }

    /// Reads `player position` and timestamps it at the midpoint of the Apple Event round trip,
    /// where the value was most likely sampled. Timestamping after the reply would make lyrics
    /// lag by the whole reply latency. A slow reply (Spotify's main thread was busy) is sampled
    /// once more and the tighter of the two readings is kept; if that re-read fails, the first
    /// reading is still used rather than failing the whole snapshot.
    private func samplePosition(pid: pid_t) throws -> PositionSample {
        let first = try readPosition(pid: pid)
        guard first.uncertainty * 2 > Self.slowPositionReadThreshold else {
            return first
        }
        do {
            let second = try readPosition(pid: pid)
            return second.uncertainty < first.uncertainty ? second : first
        } catch {
            Self.logger.notice("Position re-read failed; keeping the first sample: \(error.localizedDescription, privacy: .public)")
            return first
        }
    }

    private struct PositionSample {
        let position: TimeInterval
        let capturedAt: Date
        let uncertainty: TimeInterval
    }

    private func readPosition(pid: pid_t) throws -> PositionSample {
        let sentAt = clock()
        let value = try client.getProperty(.playerPosition, targetPID: pid, timeout: timeout)
        let roundTrip = max(0, clock().timeIntervalSince(sentAt))
        guard case let .double(raw) = value, raw.isFinite else {
            throw SpotifyBridgeError.scriptExecutionFailed("Spotify player position is temporarily unavailable")
        }
        return PositionSample(
            position: max(0, raw),
            capturedAt: sentAt.addingTimeInterval(roundTrip / 2),
            uncertainty: roundTrip / 2
        )
    }

    public func playPause() async throws {
        try await sendControlCommand(.playPause)
    }

    public func nextTrack() async throws {
        try await sendControlCommand(.nextTrack)
    }

    public func previousTrack() async throws {
        try await sendControlCommand(.previousTrack)
    }

    public func seek(to position: TimeInterval) async throws {
        let clamped = position.isFinite ? max(0, position) : 0
        try await sendControlCommand(.setPlayerPosition(clamped))
    }

    private func sendControlCommand(_ command: SpotifyAppleEventCommand) async throws {
        guard resolveRunningPID() != nil else { throw SpotifyBridgeError.notRunning }
        try await runOnQueue(operationName: String(describing: command)) { [self] in
            try withResolvedPID { pid in
                try client.sendCommand(command, targetPID: pid, timeout: timeout)
            }
        }
    }

    private func resolveRunningPID() -> pid_t? {
        if let cached = cachedPIDLock.withLock({ $0 }) {
            return cached
        }
        guard let livePID = runningPIDProvider() else {
            return nil
        }
        cachedPIDLock.withLock { $0 = livePID }
        return livePID
    }

    private func withResolvedPID<T>(_ body: (pid_t) throws -> T) throws -> T {
        let (pid, usedCache): (pid_t, Bool)
        if let cached = cachedPIDLock.withLock({ $0 }) {
            pid = cached
            usedCache = true
        } else if let livePID = runningPIDProvider() {
            cachedPIDLock.withLock { $0 = livePID }
            pid = livePID
            usedCache = false
        } else {
            cachedTrackLock.withLock { $0 = nil }
            throw SpotifyBridgeError.notRunning
        }

        do {
            return try body(pid)
        } catch SpotifyBridgeError.notRunning {
            invalidateProcessCache()
            guard usedCache, let refreshedPID = runningPIDProvider(), refreshedPID != pid else {
                throw SpotifyBridgeError.notRunning
            }
            cachedPIDLock.withLock { $0 = refreshedPID }
            do {
                return try body(refreshedPID)
            } catch SpotifyBridgeError.notRunning {
                invalidateProcessCache()
                throw SpotifyBridgeError.notRunning
            }
        }
    }

    private func resolveReusableTrack(for trackID: String, hint: Track?) -> Track? {
        cachedTrackLock.withLock { cached in
            if let existing = cached, existing.id == trackID {
                return existing
            }
            if let hint, hint.id == trackID, !hint.name.isEmpty, hint.duration > 0 {
                let normalized = Track(
                    id: hint.id,
                    name: hint.name,
                    artist: hint.artist,
                    album: hint.album,
                    duration: hint.duration
                )
                cached = normalized
                return normalized
            }
            return nil
        }
    }

    private func runOnQueue<T: Sendable>(
        operationName: String,
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                autoreleasepool {
                    do {
                        let value = try operation()
                        continuation.resume(returning: value)
                    } catch let bridgeError as SpotifyBridgeError {
                        if bridgeError != .notRunning {
                            Self.logger.error("Spotify bridge \(operationName, privacy: .public) failed: \(bridgeError.localizedDescription, privacy: .public)")
                        }
                        continuation.resume(throwing: bridgeError)
                    } catch {
                        let mapped = SpotifyBridgeError.scriptExecutionFailed(error.localizedDescription)
                        Self.logger.error("Spotify bridge \(operationName, privacy: .public) unexpected error: \(mapped.localizedDescription, privacy: .public)")
                        continuation.resume(throwing: mapped)
                    }
                }
            }
        }
    }

    private func stringValue(from value: SpotifyAppleEventValue) -> String {
        if case let .string(text) = value {
            return text
        }
        return ""
    }

    private func doubleValue(from value: SpotifyAppleEventValue) -> Double {
        if case let .double(number) = value {
            return number
        }
        return 0
    }

    private static func liveSpotifyPID() -> pid_t? {
        NSRunningApplication.runningApplications(
            withBundleIdentifier: spotifyBundleIdentifier
        ).first(where: { !$0.isTerminated })?.processIdentifier
    }

    static func mapPermissionStatus(_ status: OSStatus) -> Bool? {
        switch Int(status) {
        case Int(noErr):
            return true
        case Int(errAEEventNotPermitted): // -1743
            return false
        default:
            return nil
        }
    }

    static func mapOSStatus(_ status: OSStatus, message: String? = nil) -> SpotifyBridgeError {
        switch Int(status) {
        case Int(errAEEventNotPermitted): // -1743
            return .automationPermissionDenied
        case Int(procNotFound), Int(connectionInvalid): // -600, -609
            return .notRunning
        case Int(errAETimeout): // -1712
            return .scriptExecutionFailed("Timed out waiting for Spotify (-1712)")
        default:
            let detail = (message?.isEmpty == false) ? message! : "Apple Event error"
            return .scriptExecutionFailed("\(detail) (\(status))")
        }
    }

    /// Spotify's macOS scripting interface reports track duration in milliseconds despite
    /// the `.sdef` comment saying seconds. Safely normalizes to seconds.
    ///
    /// - Values `>= 5_000` (5 seconds in ms) are treated as milliseconds (`rawDuration / 1000.0`),
    ///   unless a non-trivial playback `position` proves the raw value is already in seconds
    ///   (e.g., a >83 minute podcast reported directly in seconds).
    /// - Values `< 5_000` are treated as seconds directly, avoiding false division at `position == 0`.
    static func normalizeDuration(_ rawDuration: Double, position: TimeInterval) -> TimeInterval {
        guard rawDuration.isFinite, rawDuration > 0 else { return 0 }
        let asSecondsFromMs = rawDuration / 1000.0

        if rawDuration >= 5_000 {
            if position > 1, asSecondsFromMs < position * 0.9, rawDuration >= position * 0.9 {
                return rawDuration
            }
            return asSecondsFromMs
        }

        return rawDuration
    }
}

/// Thread-safe CoreServices Apple Event transport for Spotify's `.sdef` interface.
internal struct LiveSpotifyAppleEventClient: SpotifyAppleEventClient {
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "SpotifyAppleEvents")

    // Four-character codes verified directly from `/Applications/Spotify.app`'s `.sdef`.
    private static let spotifySuite: AEEventClass = fourCharCode("spfy")
    private static let propPlayerState: OSType = fourCharCode("pPlS")
    static let propPlayerPosition: OSType = fourCharCode("pPos")
    private static let propCurrentTrack: OSType = fourCharCode("pTrk")
    private static let propTrackID: OSType = fourCharCode("ID  ")
    private static let propTrackName: OSType = fourCharCode("pnam")
    private static let propTrackArtist: OSType = fourCharCode("pArt")
    private static let propTrackAlbum: OSType = fourCharCode("pAlb")
    private static let propTrackDuration: OSType = fourCharCode("pDur")

    private static let enumStopped: OSType = fourCharCode("kPSS")
    private static let enumPlaying: OSType = fourCharCode("kPSP")
    private static let enumPaused: OSType = fourCharCode("kPSp")

    private static let cmdPlayPause: AEEventID = fourCharCode("PlPs")
    private static let cmdNextTrack: AEEventID = fourCharCode("Next")
    private static let cmdPreviousTrack: AEEventID = fourCharCode("Prev")

    private static let missingValueType: DescType = fourCharCode("msng")

    func getProperty(
        _ property: SpotifyAppleEventProperty,
        targetPID: pid_t,
        timeout: TimeInterval
    ) throws -> SpotifyAppleEventValue {
        let target = NSAppleEventDescriptor(processIdentifier: targetPID)
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kAECoreSuite),
            eventID: AEEventID(kAEGetData),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(Self.objectSpecifier(for: property), forKeyword: AEKeyword(keyDirectObject))

        let reply = try send(event: event, timeout: timeout)

        if let errNum = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, errNum != 0 {
            let status = OSStatus(errNum)
            let errMsg = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue

            // Fatal transport/TCC/lifecycle errors and core state/position errors always propagate.
            if Self.isFatalStatus(status) || property == .playerState || property == .playerPosition {
                throw AppleEventSpotifyBridge.mapOSStatus(status, message: errMsg)
            }

            // Optional track metadata may be unavailable transiently (e.g., ads, podcasts, transitions).
            Self.logger.debug("Spotify optional property \(String(describing: property), privacy: .public) unavailable (status \(status, privacy: .public))")
            return .missing
        }

        guard let direct = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else {
            return .missing
        }
        if direct.descriptorType == DescType(typeNull) || direct.descriptorType == Self.missingValueType {
            return .missing
        }

        switch property {
        case .playerState:
            return .playbackStatus(decodePlaybackStatus(direct))
        case .playerPosition, .trackDuration:
            return .double(direct.doubleValue)
        case .trackID, .trackName, .trackArtist, .trackAlbum:
            return .string(direct.stringValue ?? "")
        }
    }

    func sendCommand(
        _ command: SpotifyAppleEventCommand,
        targetPID: pid_t,
        timeout: TimeInterval
    ) throws {
        let event: NSAppleEventDescriptor
        switch command {
        case .playPause:
            event = Self.makeSpotifyCommandEvent(eventID: Self.cmdPlayPause, targetPID: targetPID)
        case .nextTrack:
            event = Self.makeSpotifyCommandEvent(eventID: Self.cmdNextTrack, targetPID: targetPID)
        case .previousTrack:
            event = Self.makeSpotifyCommandEvent(eventID: Self.cmdPreviousTrack, targetPID: targetPID)
        case .setPlayerPosition(let position):
            event = Self.makeSetPlayerPositionEvent(position: position, targetPID: targetPID)
        }

        let reply = try send(event: event, timeout: timeout)
        if let errNum = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, errNum != 0 {
            let errMsg = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue
            throw AppleEventSpotifyBridge.mapOSStatus(OSStatus(errNum), message: errMsg)
        }
    }

    func checkAutomationPermissionSilently(targetPID: pid_t) -> OSStatus {
        let target = NSAppleEventDescriptor(processIdentifier: targetPID)
        return withExtendedLifetime(target) {
            guard let aeDesc = target.aeDesc else {
                return OSStatus(procNotFound)
            }
            return AEDeterminePermissionToAutomateTarget(
                aeDesc,
                AEEventClass(typeWildCard),
                AEEventID(typeWildCard),
                false
            )
        }
    }

    private static func makeSpotifyCommandEvent(
        eventID: AEEventID,
        targetPID: pid_t
    ) -> NSAppleEventDescriptor {
        let target = NSAppleEventDescriptor(processIdentifier: targetPID)
        return NSAppleEventDescriptor(
            eventClass: Self.spotifySuite,
            eventID: eventID,
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
    }

    static func makeSetPlayerPositionEvent(
        position: TimeInterval,
        targetPID: pid_t
    ) -> NSAppleEventDescriptor {
        let clamped = position.isFinite ? max(0, position) : 0
        let target = NSAppleEventDescriptor(processIdentifier: targetPID)
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kAECoreSuite),
            eventID: AEEventID(kAESetData),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(
            objectSpecifier(for: .playerPosition),
            forKeyword: AEKeyword(keyDirectObject)
        )
        event.setParam(
            NSAppleEventDescriptor(double: clamped),
            forKeyword: AEKeyword(keyAEData)
        )
        return event
    }

    private func send(event: NSAppleEventDescriptor, timeout: TimeInterval) throws -> NSAppleEventDescriptor {
        do {
            return try event.sendEvent(options: [.waitForReply, .canInteract], timeout: timeout)
        } catch {
            let nsError = error as NSError
            if nsError.domain == NSOSStatusErrorDomain {
                throw AppleEventSpotifyBridge.mapOSStatus(OSStatus(nsError.code), message: nsError.localizedDescription)
            }
            throw SpotifyBridgeError.scriptExecutionFailed(error.localizedDescription)
        }
    }

    private static func objectSpecifier(for property: SpotifyAppleEventProperty) -> NSAppleEventDescriptor {
        switch property {
        case .playerState:
            return propertySpecifier(Self.propPlayerState, container: .null())
        case .playerPosition:
            return propertySpecifier(Self.propPlayerPosition, container: .null())
        case .trackID:
            return propertySpecifier(Self.propTrackID, container: currentTrackSpecifier())
        case .trackName:
            return propertySpecifier(Self.propTrackName, container: currentTrackSpecifier())
        case .trackArtist:
            return propertySpecifier(Self.propTrackArtist, container: currentTrackSpecifier())
        case .trackAlbum:
            return propertySpecifier(Self.propTrackAlbum, container: currentTrackSpecifier())
        case .trackDuration:
            return propertySpecifier(Self.propTrackDuration, container: currentTrackSpecifier())
        }
    }

    private static func currentTrackSpecifier() -> NSAppleEventDescriptor {
        propertySpecifier(Self.propCurrentTrack, container: .null())
    }

    private static func propertySpecifier(
        _ propertyCode: OSType,
        container: NSAppleEventDescriptor
    ) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(
            NSAppleEventDescriptor(typeCode: OSType(cProperty)),
            forKeyword: AEKeyword(keyAEDesiredClass)
        )
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        record.setDescriptor(
            NSAppleEventDescriptor(enumCode: OSType(formPropertyID)),
            forKeyword: AEKeyword(keyAEKeyForm)
        )
        record.setDescriptor(
            NSAppleEventDescriptor(typeCode: propertyCode),
            forKeyword: AEKeyword(keyAEKeyData)
        )
        return record.coerce(toDescriptorType: DescType(typeObjectSpecifier)) ?? record
    }

    private func decodePlaybackStatus(_ descriptor: NSAppleEventDescriptor) -> PlaybackStatus {
        switch descriptor.enumCodeValue {
        case Self.enumPlaying:
            return .playing
        case Self.enumPaused:
            return .paused
        case Self.enumStopped:
            return .stopped
        default:
            if descriptor.descriptorType == DescType(typeSInt32) {
                switch descriptor.int32Value {
                case 1: return .playing
                case 2: return .paused
                default: return .stopped
                }
            }
            return .stopped
        }
    }

    private static func isFatalStatus(_ status: OSStatus) -> Bool {
        switch Int(status) {
        case Int(errAEEventNotPermitted), Int(procNotFound), Int(connectionInvalid), Int(errAETimeout):
            return true
        default:
            return false
        }
    }

    private static func fourCharCode(_ string: String) -> OSType {
        var result: OSType = 0
        for byte in string.utf8.prefix(4) {
            result = (result << 8) | OSType(byte)
        }
        return result
    }
}

/// The bridge sends raw Apple Events and never runs AppleScript; this name is kept for source compatibility.
@available(*, deprecated, renamed: "AppleEventSpotifyBridge")
public typealias AppleScriptSpotifyBridge = AppleEventSpotifyBridge
