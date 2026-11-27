import CVRBulk

public enum USBPresence: Equatable, Sendable {
    case checking, present, absent, unavailable

    /// Run away from the main actor. Enumeration never claims the camera or starts acquisition.
    public static func detect() -> USBPresence {
        switch vr_usb_camera_present() {
        case 1: return .present
        case 0: return .absent
        default: return .unavailable
        }
    }
}
