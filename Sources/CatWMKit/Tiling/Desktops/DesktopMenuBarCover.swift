import AppKit
import ScreenCaptureKit

@MainActor package final class DesktopMenuBarCover {
    package static let shared = DesktopMenuBarCover()
    private typealias Connection = @convention(c) (Int32, UnsafeMutablePointer<Int32>) -> Int32
    private typealias CaptureWindows = @convention(c) (
        Int32, UnsafePointer<UInt32>, Int32, UInt32, CGRect
    ) -> Unmanaged<CFArray>?
    private nonisolated static let newConnection: Connection? = symbol("SLSNewConnection")
    private nonisolated static let connection: Int32? = {
        var connection: Int32 = 0
        guard let newConnection, newConnection(0, &connection) == 0, connection != 0 else { return nil }
        return connection
    }()
    private nonisolated static let captureWindows: CaptureWindows? = symbol("SLSHWCaptureWindowListInRect")

    package func prepare() {
        Task { @MainActor in
            if let screen = Screen.all().first { prewarm(on: screen) }
        }
    }

    @MainActor private final class Pending {
        let display: CGDirectDisplayID
        let source: UInt64
        let started = ProcessInfo.processInfo.systemUptime
        let image: Task<CGImage?, Never>
        let panel: CatWMPanel
        var target: UInt64?

        init(display: CGDirectDisplayID, source: UInt64, image: Task<CGImage?, Never>, panel: CatWMPanel) {
            self.display = display
            self.source = source
            self.image = image
            self.panel = panel
        }

        var isFresh: Bool { ProcessInfo.processInfo.systemUptime - started < 0.5 }

        func move(to target: UInt64) {
            guard self.target != target else { return }
            self.target = target
            _ = NativeSpaceMove.move(window: CGWindowID(panel.windowNumber), to: target)
        }
    }
    private var pending: Pending?
    private var spare: CatWMPanel?

    package func begin(on screen: Screen, source: UInt64, target: UInt64) {
        if let pending, pending.display == screen.id, pending.source == source, pending.isFresh {
            pending.move(to: target)
            return
        }
        discard()
        guard DesktopMenuBarNative.theme(source) == 1, let image = Self.image(on: screen) else { return }
        let next = Pending(display: screen.id, source: source, image: image, panel: panel(on: screen))
        next.move(to: target)
        pending = next
        Task { @MainActor in
            do { try await Task.sleep(for: .seconds(1)) } catch { return } // style-ok: drop an unused early capture
            if pending === next { discard() }
        }
    }

    package func capture(on screen: Screen, source: UInt64, target: UInt64) async -> CatWMPanel? {
        guard let early = pending, early.display == screen.id, early.source == source, early.isFresh else {
            discard()
            guard let task = Self.image(on: screen), let image = await task.value else { return nil }
            return await show(image, in: panel(on: screen), screen: screen, source: source, target: target)
        }
        pending = nil
        if early.target != target { early.move(to: target) }
        guard let image = await early.image.value else { recycle(early.panel); return nil }
        return await show(image, in: early.panel, screen: screen, source: source, target: target)
    }

    private func discard() {
        pending?.image.cancel()
        recycle(pending?.panel)
        pending = nil
    }

    private static func menuHeight(_ screen: Screen) -> CGFloat {
        guard let nsScreen = screen.nsScreen else { return 0 }
        return nsScreen.frame.maxY - nsScreen.visibleFrame.maxY
    }

    private static func image(on screen: Screen) -> Task<CGImage?, Never>? {
        let height = menuHeight(screen)
        guard height > 0 else { return nil }
        let id = screen.id
        let global = CGRect(origin: screen.frame.origin, size: CGSize(width: screen.frame.width, height: height))
        return Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled, Permission.screenRecording.isGranted, !Task.isCancelled else { return nil }
            if let image = windowsImage(in: global) { return image }
            guard !Task.isCancelled else { return nil }
            do {
                return try await displayImage(id: id, frame: global)
            } catch {
                Log.info("native workspaces: menu bar capture unavailable: \(error.localizedDescription)")
                return nil
            }
        }
    }

    nonisolated static func displayImage(id: CGDirectDisplayID, frame: CGRect) async throws -> CGImage? {
        if #available(macOS 15.2, *) {
            return try await SCScreenshotManager.captureImage(in: frame)
        }
        return try await filteredImage(id: id, size: frame.size)
    }

    nonisolated static func filteredImage(id: CGDirectDisplayID, size: CGSize) async throws -> CGImage? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }), !Task.isCancelled else { return nil }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(origin: .zero, size: size)
        config.width = Int(size.width * CGFloat(filter.pointPixelScale))
        config.height = Int(size.height * CGFloat(filter.pointPixelScale))
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    private nonisolated static func windowsImage(in rect: CGRect) -> CGImage? {
        guard let connection, let captureWindows,
              let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let menuLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
        let windows = list.compactMap { info -> UInt32? in
            guard (info[kCGWindowLayer as String] as? Int).map({ $0 >= menuLevel }) == true,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), frame.intersects(rect),
                  let number = info[kCGWindowNumber as String] as? UInt32 else { return nil }
            return number
        }
        guard !windows.isEmpty else { return nil }
        let images = windows.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.flatMap { captureWindows(connection, $0, Int32(buffer.count), 0, rect) }
        }
        return (images?.takeRetainedValue() as? [CGImage])?.first
    }

    private static func panelFrame(on screen: Screen) -> CGRect {
        let height = menuHeight(screen), frame = screen.nsScreen?.frame ?? .zero
        return CGRect(x: frame.minX, y: frame.maxY - height, width: screen.frame.width, height: height)
    }

    package func prewarm(on screen: Screen) {
        guard spare == nil, Self.menuHeight(screen) > 0 else { return }
        spare = Self.makePanel(frame: Self.panelFrame(on: screen))
    }

    package func panel(on screen: Screen) -> CatWMPanel {
        let frame = Self.panelFrame(on: screen)
        guard let ready = spare else { return Self.makePanel(frame: frame) }
        spare = nil
        if ready.frame != frame { ready.setFrame(frame, display: false) }
        return ready
    }

    package func recycle(_ panel: CatWMPanel?) {
        guard let panel else { return }
        if panel.isVisible {
            DesktopMenuBarNative.orderOut(CGWindowID(panel.windowNumber))
            panel.orderOut(nil)
        }
        (panel.contentView as? NSImageView)?.image = nil
        if spare == nil || spare === panel { spare = panel } else { panel.close() }
    }

    package static func makePanel(
        frame: CGRect, level: NSWindow.Level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
    ) -> CatWMPanel {
        let panel = CatWMPanel(role: .fullscreenFX, frame: frame)
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        panel.level = level
        let view = NSImageView(frame: CGRect(origin: .zero, size: frame.size))
        view.imageScaling = .scaleAxesIndependently
        panel.contentView = view
        return panel
    }

    private func show(_ image: CGImage, in panel: CatWMPanel, screen: Screen,
                      source: UInt64, target: UInt64) async -> CatWMPanel? {
        let window = CGWindowID(panel.windowNumber)
        var placed = Spaces.of(window: window) == [target]
        if !placed, NativeSpaceMove.move(window: window, to: target) {
            placed = await poll(0.1, every: 250_000) { Spaces.of(window: window) == [target] }
        }
        guard placed, Spaces.current(display: screen.uuid) == source else { recycle(panel); return nil }
        (panel.contentView as? NSImageView)?.image = NSImage(cgImage: image, size: panel.frame.size)
        panel.orderFrontRegardless()
        panel.displayIfNeeded()
        CATransaction.flush()
        return panel
    }
}
