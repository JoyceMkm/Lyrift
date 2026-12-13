import AppKit
import Foundation
import OSLog

public protocol SpotifyBridgeProtocol: Sendable {
    func isSpotifyRunning() -> Bool
    func fetchSnapshot() async throws -> PlaybackSnapshot
    func playPause() async throws
    func nextTrack() async throws
    func previousTrack() async throws
}

/// Native macOS bridge to the Spotify desktop app using pre-compiled `NSAppleScript`
/// serialized on a dedicated background queue. Never spawns external `osascript`
/// processes and never accidentally launches Spotify when it is closed.
public final class AppleScriptSpotifyBridge: SpotifyBridgeProtocol, @unchecked Sendable {
    public static let spotifyBundleIdentifier = "com.spotify.client"

    private static let logger = Logger(subsystem: "com.lyrift.app", category: "SpotifyBridge")

    private let queue = DispatchQueue(
        label: "com.lyrift.spotify.applescript",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
    private var compiledScripts: [ScriptKind: NSAppleScript] = [:]

    enum ScriptKind: Hashable, CaseIterable {
        case snapshot
        case playPause
        case nextTrack
        case previousTrack

        var source: String {
            switch self {
            case .snapshot:
                return """
                tell application "Spotify"
                    set currentState to "stopped"
                    if player state is playing then
                        set currentState to "playing"
                    else if player state is paused then
                        set currentState to "paused"
                    end if
                    if currentState is "stopped" then
                        return {"stopped", "", "", "", "", 0, 0, ""}
                    end if
                    set currentTrack to current track
                    set trackID to ""
                    set trackName to ""
                    set trackArtist to ""
                    set trackAlbum to ""
                    set trackDuration to 0
                    set trackPosition to 0
                    set trackArtwork to ""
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
                    try
                        set trackArtwork to artwork url of currentTrack
                    end try
                    return {currentState, trackID, trackName, trackArtist, trackAlbum, trackDuration, trackPosition, trackArtwork}
                end tell
                """
            case .playPause:
                return #"tell application "Spotify" to playpause"#
            case .nextTrack:
                return #"tell application "Spotify" to next track"#
            case .previousTrack:
                return #"tell application "Spotify" to previous track"#
            }
        }
    }

    static var allScriptSources: [String] {
        ScriptKind.allCases.map(\.source)
    }

    public init() {}

    public func isSpotifyRunning() -> Bool {
        !NSRunningApplication.runningApplications(
            withBundleIdentifier: Self.spotifyBundleIdentifier
        ).isEmpty
    }

    public func fetchSnapshot() async throws -> PlaybackSnapshot {
        guard isSpotifyRunning() else {
            return .idle
        }

        return try await execute(kind: .snapshot) { descriptor in
            Self.parseSnapshotDescriptor(descriptor)
        }
    }

    public func playPause() async throws {
        guard isSpotifyRunning() else { throw SpotifyBridgeError.notRunning }
        _ = try await execute(kind: .playPause) { _ in () }
    }

    public func nextTrack() async throws {
        guard isSpotifyRunning() else { throw SpotifyBridgeError.notRunning }
        _ = try await execute(kind: .nextTrack) { _ in () }
    }

    public func previousTrack() async throws {
        guard isSpotifyRunning() else { throw SpotifyBridgeError.notRunning }
        _ = try await execute(kind: .previousTrack) { _ in () }
    }

    private func execute<T: Sendable>(
        kind: ScriptKind,
        transform: @escaping @Sendable (NSAppleEventDescriptor) -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                autoreleasepool {
                    guard let self else {
                        continuation.resume(throwing: SpotifyBridgeError.scriptExecutionFailed("Bridge released"))
                        return
                    }
                    guard self.isSpotifyRunning() else {
                        continuation.resume(throwing: SpotifyBridgeError.notRunning)
                        return
                    }

                    let script: NSAppleScript
                    if let cached = self.compiledScripts[kind] {
                        script = cached
                    } else {
                        guard let created = NSAppleScript(source: kind.source) else {
                            continuation.resume(
                                throwing: SpotifyBridgeError.scriptExecutionFailed("Unable to initialize NSAppleScript")
                            )
                            return
                        }
                        var compileError: NSDictionary?
                        created.compileAndReturnError(&compileError)
                        if let compileError {
                            let mapped = Self.mapScriptError(compileError)
                            Self.logger.error("AppleScript compile failed: \(mapped.localizedDescription, privacy: .public)")
                            continuation.resume(throwing: mapped)
                            return
                        }
                        self.compiledScripts[kind] = created
                        script = created
                    }

                    var errorInfo: NSDictionary?
                    let result = script.executeAndReturnError(&errorInfo)
                    if let errorInfo {
                        let mapped = Self.mapScriptError(errorInfo)
                        Self.logger.error("AppleScript execute failed: \(mapped.localizedDescription, privacy: .public)")
                        continuation.resume(throwing: mapped)
                        return
                    }

                    continuation.resume(returning: transform(result))
                }
            }
        }
    }

    private static func mapScriptError(_ dict: NSDictionary) -> SpotifyBridgeError {
        let code = (dict[NSAppleScript.errorNumber] as? Int) ?? 0
        let message = (dict[NSAppleScript.errorMessage] as? String) ?? "Unknown AppleScript error (\(code))"
        // errAEEventNotPermitted (-1743): Automation permission not granted.
        if code == -1743 {
            return .automationPermissionDenied
        }
        // procNotFound (-600): App terminated mid-call.
        if code == -600 {
            return .notRunning
        }
        return .scriptExecutionFailed("\(message) (\(code))")
    }

    private static func parseSnapshotDescriptor(_ descriptor: NSAppleEventDescriptor) -> PlaybackSnapshot {
        let capturedAt = Date()
        guard descriptor.numberOfItems >= 8 else {
            return PlaybackSnapshot(status: .stopped, track: nil, position: 0, capturedAt: capturedAt, isSpotifyRunning: true)
        }

        let stateRaw = (descriptor.atIndex(1)?.stringValue ?? "stopped").lowercased()
        let status: PlaybackStatus
        switch stateRaw {
        case "playing": status = .playing
        case "paused": status = .paused
        default: status = .stopped
        }

        let id = descriptor.atIndex(2)?.stringValue ?? ""
        let name = descriptor.atIndex(3)?.stringValue ?? ""
        let artist = descriptor.atIndex(4)?.stringValue ?? ""
        let album = descriptor.atIndex(5)?.stringValue ?? ""
        let rawDuration = descriptor.atIndex(6)?.doubleValue ?? 0
        let position = descriptor.atIndex(7)?.doubleValue ?? 0
        let artworkString = descriptor.atIndex(8)?.stringValue ?? ""

        let durationSeconds = normalizeDuration(rawDuration, position: position)

        if status == .stopped || (name.isEmpty && id.isEmpty) {
            return PlaybackSnapshot(
                status: .stopped,
                track: nil,
                position: 0,
                capturedAt: capturedAt,
                isSpotifyRunning: true
            )
        }

        let track = Track(
            id: id,
            name: name,
            artist: artist,
            album: album,
            duration: durationSeconds,
            artworkURL: artworkString.isEmpty ? nil : URL(string: artworkString)
        )

        return PlaybackSnapshot(
            status: status,
            track: track,
            position: position,
            capturedAt: capturedAt,
            isSpotifyRunning: true
        )
    }

    /// Spotify's macOS AppleScript API reports track duration in milliseconds despite
    /// the `.sdef` comment saying seconds. Safely normalizes to seconds.
    static func normalizeDuration(_ rawDuration: Double, position: TimeInterval) -> TimeInterval {
        guard rawDuration > 0 else { return 0 }
        let asSecondsFromMs = rawDuration / 1000.0
        // Sanity check in case a future Spotify version switches to true seconds:
        // if rawDuration/1000 would be smaller than the active playback position, rawDuration is already seconds.
        if position > 1, asSecondsFromMs < position * 0.9, rawDuration >= position * 0.9 {
            return rawDuration
        }
        return asSecondsFromMs
    }
}
