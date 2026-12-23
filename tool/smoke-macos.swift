// Explicit local smoke test: starts one verified copy and requests its normal exit.
// This uses the current user's regular application container. Run in a GUI session.
import AppKit
import CoreGraphics

let host = NSApplication.shared
guard CommandLine.arguments.count == 2 else {
    print("Usage: swift tool/smoke-macos.swift /path/to/听澜.app")
    exit(2)
}
let url = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let id = "app.openm.openm"
guard Bundle(url: url)?.bundleIdentifier == id,
      NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
    print("Expected a Tinglan bundle with no other instance running")
    exit(2)
}
let config = NSWorkspace.OpenConfiguration()
config.createsNewApplicationInstance = true
config.activates = false
config.promptsUserIfNeeded = false
NSWorkspace.shared.openApplication(at: url, configuration: config) { instance, error in
    guard let instance, instance.bundleURL?.standardizedFileURL.path == url.path else {
        print("Launch failed:", error?.localizedDescription ?? "unexpected application")
        exit(1)
    }
    let pid = instance.processIdentifier
    DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.bundleURL?.standardizedFileURL.path == url.path else {
            print("Process exited during launch")
            exit(1)
        }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let visible = windows.contains {
            ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }
        let ok = app.isFinishedLaunching && !app.isTerminated && visible
        print("Tinglan launched:", app.isFinishedLaunching, "visible window:", visible)
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { event in
            let stopped = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if stopped?.processIdentifier == pid { exit(ok ? 0 : 1) }
        }
        guard app.terminate() else { print("Normal exit request failed"); exit(1) }
    }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { print("Launch timed out"); exit(1) }
host.run()
