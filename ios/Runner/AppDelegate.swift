import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let logins = registrar(forPlugin: "TinglanServerLogins") {
      registerServerLogins(logins.messenger())
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
