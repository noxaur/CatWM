import AppKit
import CatWMKit
import PermissionFlow

extension Permission {
    var pane: PermissionFlowPane {
        switch self {
        case .accessibility: .accessibility
        case .inputMonitoring: .inputMonitoring
        case .screenRecording: .screenRecording
        case .fullDiskAccess: .fullDiskAccess
        }
    }

    private var tccService: String {
        switch self {
        case .accessibility: "Accessibility"
        case .inputMonitoring: "ListenEvent"
        case .screenRecording: "ScreenCapture"
        case .fullDiskAccess: "SystemPolicyAllFiles"
        }
    }

    @MainActor func request() {
        guard !isGranted else { return }
        PermissionGuide.shared.show(self)
    }

    @MainActor func reset() {
        guard Instance.scope == nil else { return }
        Process.runTool("/usr/bin/tccutil", ["reset", tccService, Bundle.main.bundleIdentifier ?? "local.catwm"])
        PermissionGuide.shared.show(self)
    }
}

@MainActor enum Permissions {
    static func request() { Permission.accessibility.request() }
    static func reset() { Permission.accessibility.reset() }
    static func requestInputMonitoring() { Permission.inputMonitoring.request() }
}

@MainActor final class PermissionGuide {
    static let shared = PermissionGuide()
    @MainActor private lazy var flow = PermissionFlow.makeController()
    private(set) var kind: Permission?
    var onGranted: (() -> Void)?

    func show(_ kind: Permission, scoped: Bool = Instance.scope != nil) {
        guard !scoped else { return Log.info("permissions: no prompt for \(kind.title) in a scoped instance") }
        ScreenRecording.shared.watching = kind == .screenRecording
        self.kind = kind
        Task { @MainActor in flow.authorize(pane: kind.pane, suggestedAppURLs: [Bundle.main.bundleURL]) }
    }

    func granted(_ granted: Permission) {
        guard kind == granted else { return }
        kind = nil
        ScreenRecording.shared.watching = false
        Task { @MainActor in flow.closePanel() }
        onGranted?()
    }
}
