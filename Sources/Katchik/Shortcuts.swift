import AppKit
import Carbon.HIToolbox

enum CaptureAction: UInt32, CaseIterable {
    case annotate = 1, copy, video

    static var available: [Self] {
        if #available(macOS 15, *) { return allCases }
        return [.annotate, .copy]
    }

    var title: String {
        switch self {
        case .annotate: return "Capturer et annoter"
        case .copy: return "Capturer et copier"
        case .video: return "Filmer une zone"
        }
    }

    var preferenceKey: String {
        switch self {
        case .annotate: return "annotateShortcut"
        case .copy: return "copyShortcut"
        case .video: return "videoShortcut"
        }
    }
}

struct Shortcut: Codable, Equatable {
    let key: UInt32
    let modifiers: UInt32

    @MainActor static func initial(for action: CaptureAction) -> Self {
        let (letter, fallback): (String, Int)
        switch action {
        case .annotate: (letter, fallback) = ("A", kVK_ANSI_A)
        case .copy: (letter, fallback) = ("C", kVK_ANSI_C)
        case .video: (letter, fallback) = ("R", kVK_ANSI_R)
        }
        // A is on a different physical key on AZERTY and QWERTY keyboards.
        let key = (UInt32(0)..<50).first { label(for: $0) == letter }
        return Self(key: key ?? UInt32(fallback),
                    modifiers: UInt32(controlKey | shiftKey))
    }

    init(key: UInt32, modifiers: UInt32) {
        self.key = key
        self.modifiers = modifiers
    }

    init(event: NSEvent) {
        key = UInt32(event.keyCode)
        let flags = event.modifierFlags
        var value: UInt32 = 0
        if flags.contains(.control) { value |= UInt32(controlKey) }
        if flags.contains(.option) { value |= UInt32(optionKey) }
        if flags.contains(.shift) { value |= UInt32(shiftKey) }
        if flags.contains(.command) { value |= UInt32(cmdKey) }
        modifiers = value
    }

    private static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7,
                                       kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14,
                                       kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    @MainActor var isUsable: Bool {
        guard Self.label(for: key) != nil else { return false }
        return modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 || Self.functionKeys.contains(Int(key))
    }

    @MainActor var display: String {
        var result = ""
        for (mask, symbol) in [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")] {
            if modifiers & UInt32(mask) != 0 { result += symbol }
        }
        return result + (Self.label(for: key) ?? "(\(key))")
    }

    @MainActor static func label(for key: UInt32) -> String? {
        if let n = functionKeys.firstIndex(of: Int(key)) { return "F\(n + 1)" }
        let special = [kVK_Space: "Espace", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
                       kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                       kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
                       kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ANSI_KeypadEnter: "⌤"]
        if let name = special[Int(key)] { return name }
        guard key < 128, let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0
        var count = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, UInt16(key), UInt16(kUCKeyActionDisplay), 0,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &state, buffer.count, &count, &buffer)
        guard status == noErr, count > 0 else { return nil }
        let value = String(utf16CodeUnits: buffer, count: count)
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value.uppercased()
    }
}

enum ShortcutError: LocalizedError {
    case invalid, duplicate, unavailable

    var errorDescription: String? {
        switch self {
        case .invalid: return "Combinez une touche avec ⌃, ⌥ ou ⌘, ou utilisez une touche F1 à F20."
        case .duplicate: return "Ce raccourci est déjà associé à une autre action."
        case .unavailable: return "Ce raccourci est indisponible sur ce Mac. Essayez une autre combinaison."
        }
    }
}

@MainActor final class GlobalShortcuts {
    private let defaults: UserDefaults
    private var handler: EventHandlerRef?
    private var registrations: [CaptureAction: EventHotKeyRef] = [:]
    private var shortcuts: [CaptureAction: Shortcut] = [:]
    var onPress: ((CaptureAction) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for action in CaptureAction.available {
            let saved = defaults.data(forKey: action.preferenceKey)
                .flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
            shortcuts[action] = saved ?? Shortcut.initial(for: action)
        }
    }

    func shortcut(for action: CaptureAction) -> Shortcut { shortcuts[action]! }
    func isActive(_ action: CaptureAction) -> Bool { registrations[action] != nil }

    func start() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, opaque in
            guard let event, let opaque else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == 0x44636C63, let action = CaptureAction(rawValue: id.id)
            else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<GlobalShortcuts>.fromOpaque(opaque).takeUnretainedValue()
            DispatchQueue.main.async { owner.onPress?(action) }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return }
        for action in CaptureAction.available {
            registrations[action] = try? register(shortcut(for: action), for: action)
        }
    }

    func stop() {
        for ref in registrations.values { UnregisterEventHotKey(ref) }
        registrations.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    func set(_ candidate: Shortcut, for action: CaptureAction) throws {
        guard candidate.isUsable else { throw ShortcutError.invalid }
        guard !shortcuts.contains(where: { $0.key != action && $0.value == candidate })
        else { throw ShortcutError.duplicate }
        if shortcuts[action] == candidate, isActive(action) { return }
        // Claim the replacement first. A conflict must leave the working shortcut intact.
        let next = try register(candidate, for: action)
        if let old = registrations[action] { UnregisterEventHotKey(old) }
        registrations[action] = next
        shortcuts[action] = candidate
        defaults.set(try JSONEncoder().encode(candidate), forKey: action.preferenceKey)
    }

    private func register(_ shortcut: Shortcut, for action: CaptureAction) throws -> EventHotKeyRef {
        guard handler != nil else { throw ShortcutError.unavailable }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x44636C63, id: action.rawValue)
        let status = RegisterEventHotKey(shortcut.key, shortcut.modifiers, id, GetApplicationEventTarget(),
                                         UInt32(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else { throw ShortcutError.unavailable }
        return ref
    }
}
