import SwiftUI
import WidgetKit

private struct Entry: TimelineEntry { let date = Date() }
private struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry() }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry()) }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    completion(Timeline(entries: [Entry()], policy: .never))
  }
}

@main struct ListeningWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "ListeningWidget", provider: Provider()) { _ in
      HStack(spacing: 4) {
        action(.resume, "继续播放", "play.fill")
        action(.favorites, "本机收藏", "heart.fill")
        action(.offline, "离线歌曲", "arrow.down.circle.fill")
      }
      .buttonStyle(.plain)
      .containerBackground(.background, for: .widget)
    }
    .configurationDisplayName("听澜")
    .description("从已打开的曲库播放离线音乐")
    .supportedFamilies([.systemMedium])
  }

  private func action(_ choice: ListeningChoice, _ title: LocalizedStringKey, _ icon: String) -> some View {
    Button(intent: QuickPlay(choice)) {
      VStack(spacing: 8) {
        Image(systemName: icon).font(.title2).foregroundStyle(.red)
        Text(title).font(.caption).minimumScaleFactor(0.7).lineLimit(2)
      }.frame(maxWidth: .infinity, minHeight: 70).contentShape(Rectangle())
    }
  }
}
