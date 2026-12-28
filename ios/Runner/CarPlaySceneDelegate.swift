import CarPlay
import Flutter
import UIKit

/// One channel for the lifetime of the engine. The dashboard can reconnect
/// without re-registering plugins or waiting for another Dart startup.
@MainActor
final class CarPlayCatalog {
  let channel: FlutterMethodChannel
  weak var scene: CarPlaySceneDelegate?
  private(set) var labels = [String: String]()
  private(set) var startupFailed = false
  private var phoneReady = false
  private var waitingForPhone: FlutterResult?

  init(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "app.openm/car-catalog", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { return reply(FlutterMethodNotImplemented) }
      switch call.method {
      case "waitForPhone":
        // Never mount the saved-login UI on a headless CarPlay launch.
        if self.phoneReady { return reply(nil) }
        self.waitingForPhone = reply
      case "reload":
        guard let data = call.arguments as? [String: Any],
              let labels = data["labels"] as? [String: String] else {
          return reply(FlutterMethodNotImplemented)
        }
        let reset = data["reset"] as? Bool == true || labels != self.labels
        self.labels = labels
        self.startupFailed = data["failed"] as? Bool == true
        self.scene?.refresh(reset: reset)
        reply(nil)
      default:
        reply(FlutterMethodNotImplemented)
      }
    }
  }

  func phoneWillAppear() {
    phoneReady = true
    waitingForPhone?(nil)
    waitingForPhone = nil
  }
}

@objc(CarPlaySceneDelegate)
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
  private var controller: CPInterfaceController?
  private weak var catalog: CarPlayCatalog?
  private var session = UUID()

  func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                didConnect interfaceController: CPInterfaceController) {
    controller = interfaceController
    catalog = (UIApplication.shared.delegate as? AppDelegate)?.carCatalog
    catalog?.scene = self
    // CarPlay requires the root template before didConnect returns, even if
    // the Dart isolate is still opening the database.
    refresh(reset: true)
  }

  func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                didDisconnectInterfaceController interfaceController: CPInterfaceController) {
    guard controller === interfaceController else { return }
    session = UUID()
    if catalog?.scene === self { catalog?.scene = nil }
    catalog = nil
    controller = nil
  }

  private var labels: [String: String] { catalog?.labels ?? [:] }

  func refresh(reset: Bool) {
    guard let controller = controller else { return }
    if reset {
      session = UUID()
      let root = page(title: labels["title"] ?? "听澜", parent: "root")
      controller.setRootTemplate(root, animated: false, completion: nil)
    } else {
      // A playback-history change must not pop Now Playing or a playlist.
      for case let list as CPListTemplate in controller.templates {
        if let parent = list.userInfo as? String { load(list, parent: parent) }
      }
    }
  }

  private func page(title: String, parent: String) -> CPListTemplate {
    let list = CPListTemplate(title: title, sections: [])
    list.userInfo = parent
    if catalog?.startupFailed == true {
      list.emptyViewTitleVariants = [labels["error"] ?? "—"]
    } else {
      list.emptyViewTitleVariants = [labels["loading"] ?? "…"]
      if !labels.isEmpty { load(list, parent: parent) }
    }
    return list
  }

  private func load(_ list: CPListTemplate, parent: String) {
    catalog?.channel.invokeMethod("children", arguments: parent) { [weak self, weak list, session] result in
      guard let self = self, self.session == session, let list = list else { return }
      guard let rows = result as? [[String: Any]] else {
        list.emptyViewTitleVariants = [self.labels["error"] ?? "—"]
        list.updateSections([])
        return
      }
      let items = rows.prefix(CPListTemplate.maximumItemCount).compactMap { row -> CPListItem? in
        guard let id = row["id"] as? String, let title = row["title"] as? String,
              let playable = row["playable"] as? Bool else { return nil }
        let item = CPListItem(text: title, detailText: row["artist"] as? String)
        if !playable { item.accessoryType = .disclosureIndicator }
        item.handler = { [weak self, weak list] _, done in
          guard let self = self, self.session == session, let controller = self.controller,
                let list = list, controller.topTemplate === list else { return done() }
          if playable {
            self.play(id, from: list, done: done)
          } else {
            let child = self.page(title: title, parent: id)
            controller.pushTemplate(child, animated: true) { _, _ in done() }
          }
        }
        return item
      }
      let message = parent == "root" ? "choose" : "empty"
      list.emptyViewTitleVariants = [self.labels[message] ?? "—"]
      list.updateSections(items.isEmpty ? [] : [CPListSection(items: items)])
    }
  }

  private func play(_ id: String, from list: CPListTemplate, done: @escaping () -> Void) {
    guard let channel = catalog?.channel else { return done() }
    channel.invokeMethod("play", arguments: id) { [weak self, weak list, session] result in
      defer { done() }
      guard let self = self, self.session == session, let controller = self.controller,
            let list = list, controller.topTemplate === list else { return }
      if result as? Bool == true {
        // audio_service owns Now Playing metadata and remote commands.
        controller.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
      } else if let message = self.labels["error"], let title = self.labels["done"] {
        let dismiss = CPAlertAction(title: title, style: .default) { [weak controller] _ in
          controller?.dismissTemplate(animated: true, completion: nil)
        }
        let alert = CPAlertTemplate(titleVariants: [message], actions: [dismiss])
        controller.presentTemplate(alert, animated: true, completion: nil)
      }
    }
  }
}
