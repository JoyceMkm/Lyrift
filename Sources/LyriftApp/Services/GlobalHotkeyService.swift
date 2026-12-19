import AppKit
import Carbon.HIToolbox
import Foundation
import OSLog

/// Global keyboard shortcut actions supported by Lyrift via Carbon `RegisterEventHotKey`.
/// Requires zero Accessibility or Input Monitoring TCC permissions and consumes 0% idle CPU.
public enum GlobalHotkeyAction: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case toggleOverlay
    case toggleClickThrough
    case decreaseOffset
    case increaseOffset
    case resetOffset
    case openFullLyrics

    public var id: String { rawValue }

    /// Stable numeric Carbon `EventHotKeyID.id` for each action.
    public var hotKeyIdentifier: UInt32 {
        switch self {
        case .toggleOverlay: return 1
        case .toggleClickThrough: return 2
        case .decreaseOffset: return 3
        case .increaseOffset: return 4
        case .resetOffset: return 5
        case .openFullLyrics: return 6
        }
    }

    public static func from(hotKeyIdentifier: UInt32) -> GlobalHotkeyAction? {
        allCases.first { $0.hotKeyIdentifier == hotKeyIdentifier }
    }

    /// Conflict-minimized macOS default shortcut for this action.
    public var defaultShortcut: HotkeyShortcut {
        switch self {
        case .toggleOverlay:
            return HotkeyShortcut(
                keyCode: UInt32(kVK_ANSI_L),
                carbonModifiers: UInt32(controlKey | optionKey)
            )
        case .toggleClickThrough:
            return HotkeyShortcut(
                keyCode: UInt32(kVK_ANSI_K),
                carbonModifiers: UInt32(controlKey | optionKey)
            )
        case .decreaseOffset:
            return HotkeyShortcut(
                keyCode: UInt32(kVK_ANSI_LeftBracket),
                carbonModifiers: UInt32(controlKey | optionKey)
            )
        case .increaseOffset:
            return HotkeyShortcut(
                keyCode: UInt32(kVK_ANSI_RightBracket),
                carbonModifiers: UInt32(controlKey | optionKey)
            )
        case .resetOffset:
            return HotkeyShortcut(
                keyCode: UInt32(kVK_ANSI_0),
                carbonModifiers: UInt32(controlKey | optionKey)
            )
        case .openFullLyrics:
            return HotkeyShortcut(
                keyCode: UInt32(kVK_ANSI_L),
                carbonModifiers: UInt32(controlKey | optionKey | shiftKey)
            )
        }
    }

    /// Default shortcut table covering every supported global hotkey action.
    public static var defaultBindings: [GlobalHotkeyAction: HotkeyShortcut] {
        var result: [GlobalHotkeyAction: HotkeyShortcut] = [:]
        result.reserveCapacity(allCases.count)
        for action in allCases {
            result[action] = action.defaultShortcut
        }
        return result
    }
}

/// Serializable Carbon virtual keycode + modifier combination with Apple HIG symbol formatting.
public struct HotkeyShortcut: Codable, Equatable, Hashable, Sendable {
    public static let validCarbonModifierMask: UInt32 = UInt32(cmdKey | shiftKey | optionKey | controlKey)

    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers & Self.validCarbonModifierMask
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKeyCode = try container.decode(UInt32.self, forKey: .keyCode)
        let decodedModifiers = try container.decode(UInt32.self, forKey: .carbonModifiers)
        self.init(keyCode: decodedKeyCode, carbonModifiers: decodedModifiers)
    }

    private enum CodingKeys: String, CodingKey {
        case keyCode
        case carbonModifiers
    }

    public init(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) {
        self.init(
            keyCode: UInt32(keyCode),
            carbonModifiers: Self.carbonModifiers(from: modifierFlags)
        )
    }

    /// Whether at least one standard modifier (`⌃`, `⌥`, `⇧`, `⌘`) is present.
    public var hasModifier: Bool {
        carbonModifiers != 0
    }

    /// AppKit equivalent of `carbonModifiers`.
    public var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    /// Human-readable Apple HIG ordered keycap tokens (e.g. `["⌃", "⌥", "L"]`).
    public var displaySymbols: [String] {
        var symbols: [String] = []
        if carbonModifiers & UInt32(controlKey) != 0 { symbols.append("⌃") }
        if carbonModifiers & UInt32(optionKey) != 0 { symbols.append("⌥") }
        if carbonModifiers & UInt32(shiftKey) != 0 { symbols.append("⇧") }
        if carbonModifiers & UInt32(cmdKey) != 0 { symbols.append("⌘") }
        symbols.append(Self.keySymbol(for: keyCode))
        return symbols
    }

    /// Compact formatted shortcut string (e.g. `"⌃⌥L"`).
    public var displayString: String {
        displaySymbols.joined()
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        return result
    }

    private static func keySymbol(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"

        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"

        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Grave: return "`"

        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"

        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"

        case kVK_ANSI_Keypad0: return "Num0"
        case kVK_ANSI_Keypad1: return "Num1"
        case kVK_ANSI_Keypad2: return "Num2"
        case kVK_ANSI_Keypad3: return "Num3"
        case kVK_ANSI_Keypad4: return "Num4"
        case kVK_ANSI_Keypad5: return "Num5"
        case kVK_ANSI_Keypad6: return "Num6"
        case kVK_ANSI_Keypad7: return "Num7"
        case kVK_ANSI_Keypad8: return "Num8"
        case kVK_ANSI_Keypad9: return "Num9"
        case kVK_ANSI_KeypadEnter: return "⌤"
        case kVK_ANSI_KeypadPlus: return "Num+"
        case kVK_ANSI_KeypadMinus: return "Num-"
        case kVK_ANSI_KeypadMultiply: return "Num*"
        case kVK_ANSI_KeypadDivide: return "Num/"
        case kVK_ANSI_KeypadDecimal: return "Num."
        case kVK_ANSI_KeypadEquals: return "Num="
        default:
            return "Key\(keyCode)"
        }
    }
}

/// Injectable controller for system-wide keyboard shortcuts.
@MainActor
public protocol GlobalHotkeyControlling: AnyObject {
    func setEnabled(
        _ enabled: Bool,
        bindings: [GlobalHotkeyAction: HotkeyShortcut],
        handler: @escaping @MainActor (GlobalHotkeyAction) -> Void
    )

    func unregisterAll()
}

/// Callback bridge retained by `CarbonHotKeyStorage` until `RemoveEventHandler` completes,
/// preventing dangling `userData` pointers while avoiding a retain cycle with the service.
private final class CarbonHotKeyCallbackContext: @unchecked Sendable {
    private weak var service: CarbonGlobalHotkeyService?

    init(service: CarbonGlobalHotkeyService) {
        self.service = service
    }

    @MainActor
    func dispatch(_ action: GlobalHotkeyAction) {
        service?.handleHotKeyEvent(action)
    }
}

/// Thread-safe handle container so `CarbonGlobalHotkeyService.deinit` (nonisolated under Swift 6)
/// can cleanly unregister every Carbon hotkey and remove the Carbon event handler without warnings.
private final class CarbonHotKeyStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var eventHandlerRef: EventHandlerRef?
    private var callbackContext: CarbonHotKeyCallbackContext?
    private var hotKeyRefs: [GlobalHotkeyAction: EventHotKeyRef] = [:]

    func hasInstalledHandler() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return eventHandlerRef != nil
    }

    func storeInstalledHandler(_ handlerRef: EventHandlerRef, context: CarbonHotKeyCallbackContext) {
        lock.lock()
        let previous = eventHandlerRef
        eventHandlerRef = handlerRef
        callbackContext = context
        lock.unlock()

        if let previous {
            RemoveEventHandler(previous)
        }
    }

    func storeHotKeyRef(_ ref: EventHotKeyRef, for action: GlobalHotkeyAction) {
        lock.lock()
        let previous = hotKeyRefs[action]
        hotKeyRefs[action] = ref
        lock.unlock()

        if let previous {
            UnregisterEventHotKey(previous)
        }
    }

    func unregisterHotKeysOnly() {
        lock.lock()
        let refs = Array(hotKeyRefs.values)
        hotKeyRefs.removeAll()
        lock.unlock()

        for ref in refs {
            UnregisterEventHotKey(ref)
        }
    }

    func teardown() {
        lock.lock()
        let refs = Array(hotKeyRefs.values)
        let handler = eventHandlerRef
        let context = callbackContext
        hotKeyRefs.removeAll()
        eventHandlerRef = nil
        callbackContext = nil
        lock.unlock()

        for ref in refs {
            UnregisterEventHotKey(ref)
        }
        if let handler {
            RemoveEventHandler(handler)
        }
        // Keep callback context alive until strictly after `RemoveEventHandler` returns.
        withExtendedLifetime(context) {}
    }

    deinit {
        teardown()
    }
}

/// Native Carbon `RegisterEventHotKey` global hotkey service.
/// Zero Accessibility/Input Monitoring permissions required and 0% idle CPU.
@MainActor
public final class CarbonGlobalHotkeyService: GlobalHotkeyControlling {
    private static let logger = Logger(subsystem: "com.lyrift.app", category: "GlobalHotkeys")
    /// FourCharCode `'LYRF'` (`0x4C595246`).
    fileprivate nonisolated static let hotKeySignature: OSType = 0x4C595246

    public private(set) var isEnabled: Bool = false
    public private(set) var registeredActions: Set<GlobalHotkeyAction> = []
    public private(set) var failedRegistrations: [GlobalHotkeyAction: OSStatus] = [:]

    private let storage = CarbonHotKeyStorage()
    private var actionHandler: (@MainActor (GlobalHotkeyAction) -> Void)?

    public init() {}

    deinit {
        storage.teardown()
    }

    public func setEnabled(
        _ enabled: Bool,
        bindings: [GlobalHotkeyAction: HotkeyShortcut],
        handler: @escaping @MainActor (GlobalHotkeyAction) -> Void
    ) {
        guard enabled else {
            unregisterAll()
            return
        }

        actionHandler = handler
        isEnabled = true

        guard installEventHandlerIfNeeded() else {
            failedRegistrations = Dictionary(
                uniqueKeysWithValues: bindings.keys.map { ($0, OSStatus(eventInternalErr)) }
            )
            registeredActions = []
            return
        }

        storage.unregisterHotKeysOnly()
        registeredActions = []
        failedRegistrations = [:]

        guard let eventTarget = GetApplicationEventTarget() else {
            Self.logger.error("GetApplicationEventTarget() returned nil; cannot register global hotkeys.")
            return
        }

        var claimedShortcuts: [HotkeyShortcut: GlobalHotkeyAction] = [:]

        for action in GlobalHotkeyAction.allCases {
            guard let shortcut = bindings[action] else { continue }

            guard shortcut.hasModifier else {
                Self.logger.warning(
                    "Skipping global hotkey \(action.rawValue, privacy: .public) (\(shortcut.displayString, privacy: .public)): requires at least one modifier key."
                )
                failedRegistrations[action] = OSStatus(paramErr)
                continue
            }

            if let conflictingAction = claimedShortcuts[shortcut] {
                Self.logger.warning(
                    "Skipping duplicate global hotkey \(action.rawValue, privacy: .public) (\(shortcut.displayString, privacy: .public)): already assigned to \(conflictingAction.rawValue, privacy: .public)."
                )
                failedRegistrations[action] = OSStatus(eventHotKeyExistsErr)
                continue
            }

            let hotKeyID = EventHotKeyID(
                signature: Self.hotKeySignature,
                id: action.hotKeyIdentifier
            )
            var hotKeyRef: EventHotKeyRef?
            let status = RegisterEventHotKey(
                shortcut.keyCode,
                shortcut.carbonModifiers,
                hotKeyID,
                eventTarget,
                0,
                &hotKeyRef
            )

            if status == noErr, let hotKeyRef {
                storage.storeHotKeyRef(hotKeyRef, for: action)
                registeredActions.insert(action)
                claimedShortcuts[shortcut] = action
            } else {
                failedRegistrations[action] = status
                if status == OSStatus(eventHotKeyExistsErr) {
                    Self.logger.warning(
                        "Global hotkey conflict for \(action.rawValue, privacy: .public) (\(shortcut.displayString, privacy: .public)): shortcut is already registered by another app (OSStatus \(status))."
                    )
                } else {
                    Self.logger.error(
                        "RegisterEventHotKey failed for \(action.rawValue, privacy: .public) (\(shortcut.displayString, privacy: .public)) with OSStatus \(status)."
                    )
                }
            }
        }
    }

    public func unregisterAll() {
        storage.teardown()
        actionHandler = nil
        isEnabled = false
        registeredActions = []
        failedRegistrations = [:]
    }

    fileprivate func handleHotKeyEvent(_ action: GlobalHotkeyAction) {
        guard isEnabled else { return }
        actionHandler?(action)
    }

    private func installEventHandlerIfNeeded() -> Bool {
        if storage.hasInstalledHandler() {
            return true
        }

        guard let eventTarget = GetApplicationEventTarget() else {
            Self.logger.error("GetApplicationEventTarget() returned nil; Carbon event handler not installed.")
            return false
        }

        let context = CarbonHotKeyCallbackContext(service: self)
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            eventTarget,
            carbonHotKeyEventHandler,
            1,
            &eventSpec,
            Unmanaged.passUnretained(context).toOpaque(),
            &handlerRef
        )

        guard status == noErr, let handlerRef else {
            Self.logger.error("InstallEventHandler failed for Carbon global hotkeys with OSStatus \(status).")
            return false
        }

        storage.storeInstalledHandler(handlerRef, context: context)
        return true
    }
}

private func carbonHotKeyEventHandler(
    _: EventHandlerCallRef?,
    eventRef: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let eventRef, let userData else {
        return OSStatus(eventNotHandledErr)
    }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        eventRef,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )

    guard status == noErr,
          hotKeyID.signature == CarbonGlobalHotkeyService.hotKeySignature,
          let action = GlobalHotkeyAction.from(hotKeyIdentifier: hotKeyID.id)
    else {
        return OSStatus(eventNotHandledErr)
    }

    let context = Unmanaged<CarbonHotKeyCallbackContext>.fromOpaque(userData).takeUnretainedValue()
    if Thread.isMainThread {
        MainActor.assumeIsolated {
            context.dispatch(action)
        }
    } else {
        Task { @MainActor in
            context.dispatch(action)
        }
    }

    return noErr
}
