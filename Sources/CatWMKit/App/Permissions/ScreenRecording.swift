import AppKit
import os
import ScreenCaptureKit

package final class ScreenRecording: Sendable {
    package static let shared = ScreenRecording()

    private struct State {
        var granted = false
        var checking = false
        var needsProbe = false
        var watching = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    private let preflight: @Sendable () -> Bool
    private let probe: @Sendable () async -> Bool

    package init(preflight: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() },
                 probe: @escaping @Sendable () async -> Bool = {
                     do {
                         _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                         return true
                     } catch {
                         Log.debug("screen recording check failed: \(error.localizedDescription)")
                         return false
                     }
                 }) {
        self.preflight = preflight
        self.probe = probe
    }

    package var watching: Bool {
        get { state.withLock { $0.watching } }
        set { state.withLock { $0.watching = newValue } }
    }

    package var isGranted: Bool { state.withLock { $0.granted } || preflight() }
    @MainActor package var isTestDone: Bool { Instance.defaults.bool(forKey: DefaultsKey.screenRecordingTestDone) }

    package func refresh() async -> Bool {
        let start = state.withLock { state in
            guard state.watching || state.needsProbe, !state.checking else { return false }
            state.checking = true
            return true
        }
        guard start else { return false }
        let confirmed = preflight()
        let fallback = confirmed ? false : await probe()
        return state.withLock { state in
            state.checking = false
            guard state.watching || state.needsProbe else { return false }
            let changed = state.granted != fallback
            state.needsProbe = !confirmed && (state.needsProbe || fallback)
            state.granted = fallback
            if confirmed || fallback { state.watching = false }
            return changed
        }
    }

    @MainActor
    package func takeTestImage() async -> Bool {
        guard isGranted else { return false }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { return false }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.width = 64
            configuration.height = 64
            _ = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            Instance.defaults.set(true, forKey: DefaultsKey.screenRecordingTestDone)
            Log.info("screen recording test image taken")
            return true
        } catch {
            Log.info("screen recording test image failed: \(error.localizedDescription)")
            return false
        }
    }
}
