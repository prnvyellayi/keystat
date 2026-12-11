import Carbon
import Foundation
import IOKit
import IOKit.hid
import KeystatCore

/// Reads which keyboards are attached and which keyboard layout is selected.
///
/// Both are read from what the system publishes about itself: the IORegistry and the input-source
/// list. Neither opens a device or listens to keys, and neither needs a permission.
public enum KeyboardProbe {
    /// HID devices whose primary use is "keyboard" (usage page 1, usage 6), from the IORegistry.
    public static func attachedKeyboards() -> [AttachedKeyboard] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var found: [AttachedKeyboard] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard (property(kIOHIDPrimaryUsagePageKey) as? NSNumber)?.intValue == kHIDPage_GenericDesktop,
                  (property(kIOHIDPrimaryUsageKey) as? NSNumber)?.intValue == kHIDUsage_GD_Keyboard else { continue }
            found.append(AttachedKeyboard(
                name: property(kIOHIDProductKey) as? String,
                builtIn: (property(kIOHIDBuiltInKey) as? NSNumber)?.boolValue ?? false
            ))
        }
        return found
    }

    /// The keyboard layout in use. With a composing input method selected, this is the layout
    /// that method types through.
    public static func currentLayout() -> InputLayout? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        func text(_ key: CFString) -> String? {
            guard let raw = TISGetInputSourceProperty(source, key) else { return nil }
            return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
        }
        guard let id = text(kTISPropertyInputSourceID) else { return nil }
        return InputLayout(id: id, name: text(kTISPropertyLocalizedName) ?? id)
    }
}
