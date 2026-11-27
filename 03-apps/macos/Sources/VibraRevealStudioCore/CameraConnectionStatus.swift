import VibraRevealTransport

/// Physical attachment and an established capture session are different states.
public enum CameraConnectionStatus: Equatable {
    case checking, absent, unavailable, attached, connecting, monitoring, recording, paused, interrupted, stopping

    public static func resolve(presence: USBPresence, phase: String, recording: Bool) -> Self {
        switch presence {
        case .checking: return .checking
        case .absent: return .absent
        case .unavailable: return .unavailable
        case .present: break
        }
        switch phase {
        case "connecting", "starting": return .connecting
        case "monitoring": return recording ? .recording : .monitoring
        case "paused": return .paused
        case "failed": return .interrupted
        case "stopping": return .stopping
        default: return .attached
        }
    }
    public var title: String {
        switch self {
        case .checking: return "正在检测 USB…"
        case .absent: return "未连接"
        case .unavailable: return "USB 状态检测失败"
        case .attached: return "已接入 · 尚未连接"
        case .connecting: return "正在连接…"
        case .monitoring: return "实时监看"
        case .recording: return "正在录像"
        case .paused: return "已连接 · 监看暂停"
        case .interrupted: return "连接中断 · 请重连"
        case .stopping: return "正在停止…"
        }
    }
}
