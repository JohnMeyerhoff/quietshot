import Foundation
import Carbon.HIToolbox

struct KeyTranslation {
    let code: UInt32
    let plain: String
    let shifted: String
}

/// Only RegisterEventHotKey; no NSEvent monitor, event tap, input log or keylogger.
final class CarbonPauseRegistrar: PauseKeyRegistrar {
    typealias Install = (UInt32, UInt32, @escaping () -> Void) throws -> () -> Void
    private let layout: () throws -> (Data, [KeyTranslation])
    private let install: Install
    private var removals: [() -> Void] = []

    init(layout: @escaping () throws -> (Data, [KeyTranslation]), install: @escaping Install) {
        self.layout = layout; self.install = install
    }
    convenience init() {
        let system = SystemHotKeys()
        self.init(layout: Self.currentLayout, install: { code, flags, callback in
            try system.install(code, flags, callback)
        })
    }
    func resolve(_ key: String) throws -> PauseKeyMapping {
        guard ["ü", "ä", "ö"].contains(key) else { throw problem("Unsupported pause key") }
        let (bytes, translations) = try layout()
        let matches = translations.filter { $0.plain == key && $0.shifted == key.uppercased() }
        // Unicode typing uses virtual key 0; the closed unmodified control keys
        // use Return/Escape. Never reserve any of those even on a custom layout.
        guard matches.count == 1, ![0, 36, 53].contains(matches[0].code) else {
            throw problem("Selected umlaut has no unique bare/Shift mapping in the current layout")
        }
        return PauseKeyMapping(keyCode: matches[0].code, layout: bytes)
    }
    func register(_ mapping: PauseKeyMapping, pressed: @escaping () -> Void) throws {
        unregister()
        do {
            for flags in [UInt32(0), UInt32(shiftKey)] {
                removals.append(try install(mapping.keyCode, flags, pressed))
            }
        } catch { unregister(); throw error }
    }
    func unregister() { removals.forEach { $0() }; removals.removeAll() }
    deinit { unregister() }

    private static func currentLayout() throws -> (Data, [KeyTranslation]) {
        // Do not fall back to an ASCII-capable layout: that is NOT necessarily
        // the currently selected input source. Missing Unicode data fails closed.
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            throw problem("Current input source has no Unicode keyboard mapping")
        }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let values: [KeyTranslation] = try data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { throw problem("Empty keyboard layout") }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            func translate(_ code: UInt16, _ modifiers: UInt32) throws -> String {
                var dead: UInt32 = 0, length = 0
                var chars = [UniChar](repeating: 0, count: 8)
                let result = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), modifiers,
                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
                guard result == noErr else { throw problem("Keyboard translation failed: \(result)") }
                return String(utf16CodeUnits: chars, count: length)
            }
            return try (0..<128).map { code in
                KeyTranslation(code: UInt32(code), plain: try translate(UInt16(code), 0),
                               shifted: try translate(UInt16(code), UInt32(shiftKey >> 8)))
            }
        }
        return (data, values)
    }
}

private func problem(_ text: String) -> NSError {
    NSError(domain: "QuietShot pause", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
}

private final class SystemHotKeys {
    private var handler: EventHandlerRef?
    private var nextID: UInt32 = 0
    private var callbacks: [UInt32: () -> Void] = [:]
    private let signature: OSType = 0x5153504B // QSPK

    func install(_ code: UInt32, _ flags: UInt32, _ pressed: @escaping () -> Void) throws -> () -> Void {
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<SystemHotKeys>.fromOpaque(context).takeUnretainedValue()
                var id = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                      id.signature == owner.signature, let callback = owner.callbacks[id.id] else {
                    return OSStatus(eventNotHandledErr)
                }
                callback()
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { throw problem("Hotkey handler failed: \(status)") }
        }
        guard nextID < UInt32.max else { throw problem("Hotkey identity exhausted") }
        nextID += 1
        let id = nextID
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(code, flags, EventHotKeyID(signature: signature, id: id),
                                        GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { throw problem("Hotkey registration failed/conflict: \(status)") }
        callbacks[id] = pressed
        return { [self] in
            callbacks.removeValue(forKey: id) // queued old IDs can no longer fire
            UnregisterEventHotKey(reference)
        }
    }
    deinit { if let handler { RemoveEventHandler(handler) } }
}
