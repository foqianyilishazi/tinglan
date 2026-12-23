import AVKit
import Flutter
import MediaPlayer
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  #if OPENM_CARPLAY_AUDIO
  private var carCatalog: CarCatalog?
  #endif

  static var quickChannel: FlutterMethodChannel?
  private let backup = BackupExporter()

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let registry = engineBridge.pluginRegistry
    if let routes = registry.registrar(forPlugin: "TinglanAudioRoutes") {
      routes.register(AudioRouteFactory(), withId: "app.openm/audio-routes")
    }
    if let channel = registry.registrar(forPlugin: "TinglanBackup") {
      FlutterMethodChannel(name: "app.openm/backup", binaryMessenger: channel.messenger())
        .setMethodCallHandler { [weak self] call, reply in
          let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
          guard let self = self, let root = scene?.keyWindow?.rootViewController,
                let path = call.arguments as? String, call.method == "save" else {
            reply(FlutterMethodNotImplemented); return
          }
          self.backup.save(URL(fileURLWithPath: path), root, reply)
        }
    }
    GeneratedPluginRegistrant.register(with: registry)
    if let quick = registry.registrar(forPlugin: "ListeningShortcuts") {
      Self.quickChannel = FlutterMethodChannel(name: "app.openm.openm/quick", binaryMessenger: quick.messenger())
    }
    if let logins = registry.registrar(forPlugin: "TinglanServerLogins") {
      registerServerLogins(logins.messenger())
    }
    // Opt in only for a future signed build with Apple's playable-content
    // entitlement. Registration is not proof of CarPlay availability.
    #if OPENM_CARPLAY_AUDIO
    if let car = registry.registrar(forPlugin: "TinglanCarCatalog") {
      carCatalog = CarCatalog(car.messenger())
    }
    #endif
  }
}

// Keep playback in the system audio session. No receiver URLs or credentials.
private final class AudioRouteFactory: NSObject, FlutterPlatformViewFactory {
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64,
              arguments args: Any?) -> FlutterPlatformView {
    AudioRouteView(frame: frame)
  }
}

private final class AudioRouteView: NSObject, FlutterPlatformView {
  private let picker: AVRoutePickerView

  init(frame: CGRect) {
    picker = AVRoutePickerView(frame: frame)
    picker.tintColor = .systemBlue
    picker.activeTintColor = .systemGreen
    super.init()
  }

  func view() -> UIView { picker }
}

#if OPENM_CARPLAY_AUDIO
// The phone scene does not declare a CarPlay scene.
// MediaPlayer's synchronous data source reads only completed, redacted pages.
private final class CarCatalog: NSObject, MPPlayableContentDataSource, MPPlayableContentDelegate {
  private let channel: FlutterMethodChannel
  private let manager = MPPlayableContentManager.shared()
  private var pages: [String: [MPContentItem]] = [:]
  private var generation = UUID()
  private let unavailable = NSError(domain: "app.openm.carCatalog", code: 1)

  init(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "app.openm/car-catalog", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self = self, call.method == "reload" else {
        reply(FlutterMethodNotImplemented)
        return
      }
      self.generation = UUID()
      self.pages.removeAll()
      self.manager.reloadData()
      self.beginLoadingChildItems(at: IndexPath()) { [weak self] error in
        if error == nil { self?.manager.reloadData() }
      }
      reply(nil)
    }
    manager.delegate = self
    manager.dataSource = self
  }

  private func item(at path: IndexPath) -> MPContentItem? {
    var parent = "root"
    var item: MPContentItem?
    for index in path {
      guard let page = pages[parent], page.indices.contains(index) else { return nil }
      item = page[index]
      parent = page[index].identifier
    }
    return item
  }

  private func folder(at path: IndexPath) -> String? {
    if path.isEmpty { return "root" }
    guard let item = item(at: path), item.isContainer else { return nil }
    return item.identifier
  }

  func numberOfChildItems(at indexPath: IndexPath) -> Int {
    guard let parent = folder(at: indexPath) else { return 0 }
    let count = pages[parent]?.count ?? 0
    let context = manager.context
    guard context.contentLimitsEnforced else { return count }
    guard indexPath.count < context.enforcedContentTreeDepth else { return 0 }
    return min(count, context.enforcedContentItemsCount)
  }

  func contentItem(at indexPath: IndexPath) -> MPContentItem? { item(at: indexPath) }

  func beginLoadingChildItems(at indexPath: IndexPath, completionHandler: @escaping (Error?) -> Void) {
    guard let parent = folder(at: indexPath) else { return completionHandler(unavailable) }
    if pages[parent] != nil { return completionHandler(nil) }
    channel.invokeMethod("children", arguments: parent) { [generation] result in
      guard generation == self.generation, let rows = result as? [[String: Any]] else {
        return completionHandler(self.unavailable)
      }
      self.pages[parent] = rows.compactMap { row in
        guard let id = row["id"] as? String, let title = row["title"] as? String,
              let playable = row["playable"] as? Bool else { return nil }
        let item = MPContentItem(identifier: id)
        item.title = title
        item.subtitle = row["artist"] as? String
        item.isPlayable = playable
        item.isContainer = !playable
        return item
      }
      completionHandler(nil)
    }
  }

  func playableContentManager(_ contentManager: MPPlayableContentManager,
                              initiatePlaybackOfContentItemAt indexPath: IndexPath,
                              completionHandler: @escaping (Error?) -> Void) {
    guard let item = item(at: indexPath), item.isPlayable else { return completionHandler(unavailable) }
    channel.invokeMethod("play", arguments: item.identifier) { result in
      completionHandler(result as? Bool == true ? nil : self.unavailable)
    }
  }
}
#endif

private final class BackupExporter: NSObject, UIDocumentPickerDelegate {
  private var pending: FlutterResult?

  func save(_ url: URL, _ root: UIViewController, _ reply: @escaping FlutterResult) {
    guard pending == nil, root.presentedViewController == nil, url.pathExtension == "tinglan" else {
      reply(FlutterError(code: "picker", message: "无法打开文件选择器", details: nil)); return
    }
    pending = reply
    let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    picker.delegate = self
    root.present(picker, animated: true)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pending?(false); pending = nil
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    pending?(!urls.isEmpty); pending = nil
  }
}
