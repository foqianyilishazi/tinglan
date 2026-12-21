import AppIntents

@available(iOS 17.0, *)
enum ListeningChoice: String, AppEnum {
  case resume, favorites, offline
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "播放内容"
  static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .resume: "继续播放", .favorites: "本机收藏", .offline: "离线歌曲"
  ]
}

@available(iOS 17.0, *)
struct QuickPlay: AudioPlaybackIntent {
  static var title: LocalizedStringResource = "听澜离线播放"
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  @Parameter(title: "播放内容", default: .resume) var choice: ListeningChoice
  init() {}
  init(_ choice: ListeningChoice) { self.choice = choice }

  @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
    #if !OPENM_WIDGET
    if let channel = AppDelegate.quickChannel {
      let success: Bool = await withCheckedContinuation { continuation in
        channel.invokeMethod(choice.rawValue, arguments: nil) { value in
          continuation.resume(returning: value as? Bool == true)
        }
      }
      if success { return .result(dialog: "已发送播放请求") }
    }
    #endif
    return .result(dialog: "请先打开听澜，确认当前曲库有可播放的离线歌曲。")
  }
}

#if !OPENM_WIDGET
@available(iOS 17.0, *)
struct ListeningShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: QuickPlay(), phrases: ["用\(.applicationName)继续播放", "用\(.applicationName)播放\(\.$choice)"], shortTitle: "听澜离线播放", systemImageName: "play.circle")
  }
}
#endif
