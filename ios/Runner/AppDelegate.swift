import AVKit
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  // Either scene can launch first. Only the phone attaches a Flutter view.
  let engine = FlutterEngine(name: "Tinglan")
  private(set) var carCatalog: CarPlayCatalog?
  static var quickChannel: FlutterMethodChannel?
  private let backup = BackupExporter()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    guard engine.run() else { return false }
    let registry = engine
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
    carCatalog = CarPlayCatalog(engine.binaryMessenger)
    return super.application(application, didFinishLaunchingWithOptions: options)
  }
}

@objc(PhoneSceneDelegate)
final class PhoneSceneDelegate: FlutterSceneDelegate {
  private var app: AppDelegate? { UIApplication.shared.delegate as? AppDelegate }

  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    guard let scene = scene as? UIWindowScene, let engine = app?.engine else { return }
    // iPad may request another window; never steal the existing Flutter view.
    guard engine.viewController == nil else {
      UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
      return
    }
    registerSceneLifeCycle(with: engine)
    window = UIWindow(windowScene: scene)
    window?.rootViewController = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    window?.makeKeyAndVisible()
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func sceneWillEnterForeground(_ scene: UIScene) {
    super.sceneWillEnterForeground(scene)
    if window != nil { app?.carCatalog?.phoneWillAppear() }
  }

  override func sceneDidDisconnect(_ scene: UIScene) {
    super.sceneDidDisconnect(scene)
    guard let engine = app?.engine, let root = window?.rootViewController,
          root === engine.viewController else { return }
    unregisterSceneLifeCycle(with: engine)
    engine.viewController = nil
    window = nil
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
