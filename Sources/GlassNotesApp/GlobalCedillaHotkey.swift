import Carbon
import Foundation

/// Registers one global hotkey: the key that produces lowercase `ç` on the
/// current keyboard layout (keycode 42 on a Spanish ISO layout).
///
/// Registration goes through Carbon's `RegisterEventHotKey`, which needs no
/// Accessibility permission. Unregistration happens in `stop()` and `deinit`.
@MainActor
final class GlobalCedillaHotkey {
    typealias Handler = @MainActor () -> Void

    private let handler: Handler
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    /// `'GNOT'` (Glass Notes) as an `OSType` signature for the hotkey ID.
    private let hotKeyID = EventHotKeyID(signature: OSType(0x474E4F54), id: 1)

    init(onTrigger: @escaping Handler) {
        self.handler = onTrigger
    }

    isolated deinit {
        stop()
    }

    /// Installs the Carbon event handler and registers the hotkey.
    /// Safe to call more than once; later calls are no-ops.
    func start() {
        guard hotKeyRef == nil else { return }

        let keyCode = Self.resolveCedillaKeyCode()

        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        ]
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                let hotkey = Unmanaged<GlobalCedillaHotkey>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    hotkey.handleTrigger()
                }
                return OSStatus(noErr)
            },
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandlerRef
        )
        guard status == noErr else {
            eventHandlerRef = nil
            return
        }

        let registerStatus = RegisterEventHotKey(
            keyCode,
            0,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if registerStatus != noErr {
            hotKeyRef = nil
            stop()
        }
    }

    /// Unregisters the hotkey and removes the Carbon event handler.
    func stop() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func handleTrigger() {
        handler()
    }

    /// Finds the virtual keycode that produces lowercase `ç` (U+00E7) on the
    /// current keyboard layout by scanning keycodes 0..<128 through
    /// `UCKeyTranslate` with `kUCKeyActionDisplay` and no modifiers.
    /// Falls back to `kVK_ANSI_Backslash` (42), the Spanish ISO position.
    static func resolveCedillaKeyCode() -> UInt32 {
        let fallback = UInt32(kVK_ANSI_Backslash)

        guard let sourceRef = TISCopyCurrentKeyboardLayoutInputSource() else {
            return fallback
        }
        let source = sourceRef.takeRetainedValue()
        guard let propertyValue = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return fallback
        }
        let layoutData = unsafeBitCast(propertyValue, to: CFData.self)
        guard let rawBytes = CFDataGetBytePtr(layoutData) else {
            return fallback
        }
        let keyboardLayout = rawBytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { $0 }
        let keyboardType = UInt32(LMGetKbdType())

        for keyCode in 0..<128 {
            var deadKeyState: UInt32 = 0
            var actualStringLength = 0
            var unicodeString = [UniChar](repeating: 0, count: 4)
            let status = unicodeString.withUnsafeMutableBufferPointer { buffer in
                UCKeyTranslate(
                    keyboardLayout,
                    UInt16(keyCode),
                    UInt16(kUCKeyActionDisplay),
                    0,
                    keyboardType,
                    OptionBits(kUCKeyTranslateNoDeadKeysBit),
                    &deadKeyState,
                    buffer.count,
                    &actualStringLength,
                    buffer.baseAddress!
                )
            }
            guard status == noErr, actualStringLength == 1, unicodeString.first == 0x00E7 else {
                continue
            }
            return UInt32(keyCode)
        }
        return fallback
    }
}
