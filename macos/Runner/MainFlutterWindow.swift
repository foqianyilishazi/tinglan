import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var desktopPanels: DesktopPanelsController?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    // Match the Flutter launch surface before its first frame arrives.
    let launchColor = NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
        return NSColor(srgbRed: 9 / 255, green: 24 / 255, blue: 50 / 255, alpha: 1)
      }
      return NSColor(srgbRed: 234 / 255, green: 245 / 255, blue: 1, alpha: 1)
    }
    backgroundColor = launchColor
    flutterViewController.backgroundColor = launchColor
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerServerLogins(flutterViewController.engine.binaryMessenger)
    desktopPanels = DesktopPanelsController(
      messenger: flutterViewController.engine.binaryMessenger,
      mainWindow: self
    )
    super.awakeFromNib()
    title = "听澜"

    // Read this build's icon directly instead of reusing a cached Dock image
    // from a previous build with the same bundle identifier.
    if let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
       let url = Bundle.main.url(forResource: name, withExtension: "icns"),
       let icon = NSImage(contentsOf: url) {
      NSApp.applicationIconImage = icon
    }
  }
}
