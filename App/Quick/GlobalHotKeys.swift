import AppKit
import Carbon.HIToolbox

/// Register only the requested shortcuts. Carbon delivers them to the application
/// even when another app is frontmost, without monitoring other keyboard input.
@MainActor
final class GlobalHotKeys {
    private struct Binding {
        let code: UInt32
        let modifiers: UInt32
        let token: UInt32
        let reference: EventHotKeyRef
    }

    // One handler per process. Each binding gets a fresh token so queued events
    // from a previous shortcut cannot invoke the action after a rebind.
    private static let signature: OSType = 0x554E444C // UNDL
    private static var nextToken: UInt32 = 0
    private static var handler: EventHandlerRef?
    private static var routes: [UInt32: (Bool) -> Void] = [:]

    private let onPress: (Int) -> Void
    private var bindings: [Int: Binding] = [:]

    init(onPress: @escaping (Int) -> Void) {
        self.onPress = onPress
    }

    isolated deinit { shutdown() }

    func identifier(for id: Int) -> EventHotKeyID? {
        bindings[id].map { EventHotKeyID(signature: Self.signature, id: $0.token) }
    }

    @discardableResult
    func register(id: Int, code: UInt32, modifiers: NSEvent.ModifierFlags) -> OSStatus {
        var flags: UInt32 = 0
        if modifiers.contains(.command) { flags |= UInt32(cmdKey) }
        if modifiers.contains(.option) { flags |= UInt32(optionKey) }
        if modifiers.contains(.control) { flags |= UInt32(controlKey) }
        if modifiers.contains(.shift) { flags |= UInt32(shiftKey) }
        if let current = bindings[id], current.code == code, current.modifiers == flags { return noErr }
        let installation = Self.installHandler()
        guard installation == noErr else { return installation }
        Self.nextToken &+= 1
        let token = Self.nextToken
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            code, flags, EventHotKeyID(signature: Self.signature, id: token),
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference
        )
        guard status == noErr, let reference else {
            Self.removeHandlerIfIdle()
            return status == noErr ? OSStatus(eventHotKeyInvalidErr) : status
        }

        var held = false
        Self.routes[token] = { [weak self] pressed in
            guard pressed != held else { return }
            held = pressed
            if pressed { self?.onPress(id) }
        }
        unregister(id: id)
        bindings[id] = Binding(code: code, modifiers: flags, token: token, reference: reference)
        return noErr
    }

    func unregister(id: Int) {
        guard let binding = bindings.removeValue(forKey: id) else { return }
        Self.routes.removeValue(forKey: binding.token)
        UnregisterEventHotKey(binding.reference)
        Self.removeHandlerIfIdle()
    }

    func shutdown() {
        for id in bindings.keys { unregister(id: id) }
    }

    private static func removeHandlerIfIdle() {
        guard routes.isEmpty, let handler else { return }
        RemoveEventHandler(handler)
        self.handler = nil
    }

    private static func installHandler() -> OSStatus {
        guard handler == nil else { return noErr }
        let types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            guard let event, Thread.isMainThread else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &key
            )
            guard result == noErr else { return OSStatus(eventNotHandledErr) }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            return MainActor.assumeIsolated {
                guard key.signature == GlobalHotKeys.signature,
                      let action = GlobalHotKeys.routes[key.id] else { return OSStatus(eventNotHandledErr) }
                action(pressed)
                return noErr
            }
        }, types.count, types, nil, &handler)
    }
}
