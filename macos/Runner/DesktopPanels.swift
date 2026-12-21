import Cocoa
import FlutterMacOS

final class DesktopPanelsController: NSObject {
  private static let channelName = "app.openm/desktop-panels"

  private let channel: FlutterMethodChannel
  private weak var mainWindow: NSWindow?
  private var floatingPanel: FloatingPlayerPanel?
  private var lyricsPanel: DesktopLyricsPanel?

  private var floatingVisible = false
  private var lyricsVisible = false
  private var lyricsLocked = false

  private var playerState = PlayerSnapshot.empty
  private var artworkImage: NSImage?
  private var currentLyric = "听澜"
  private var nextLyric = "暂无正在播放的歌曲"

  private var observers: [NSObjectProtocol] = []

  init(messenger: FlutterBinaryMessenger, mainWindow: NSWindow) {
    self.channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: messenger
    )
    self.mainWindow = mainWindow
    super.init()

    self.channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMethodCall(call, result: result)
    }

    let center = NotificationCenter.default
    observers.append(
      center.addObserver(
        forName: NSWindow.willCloseNotification,
        object: mainWindow,
        queue: .main
      ) { [weak self] _ in
        self?.closeAllPanels()
      }
    )
    observers.append(
      center.addObserver(
        forName: NSApplication.willTerminateNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.closeAllPanels()
      }
    )
  }

  deinit {
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
    observers.removeAll()
    channel.setMethodCallHandler(nil)
  }

  private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let work = { [weak self] in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "setPanels":
        let floating = args["floating"] as? Bool ?? self.floatingVisible
        let lyrics = args["lyrics"] as? Bool ?? self.lyricsVisible
        let locked = args["lyricsLocked"] as? Bool ?? self.lyricsLocked
        self.applyPanels(floating: floating, lyrics: lyrics, locked: locked)
        result(nil)
      case "updatePlayer":
        self.playerState = PlayerSnapshot(
          hasTrack: args["hasTrack"] as? Bool ?? false,
          title: args["title"] as? String ?? "听澜",
          artist: args["artist"] as? String ?? "暂无正在播放的歌曲",
          playing: args["playing"] as? Bool ?? false,
          canPrevious: args["canPrevious"] as? Bool ?? false,
          canNext: args["canNext"] as? Bool ?? false
        )
        self.floatingPanel?.update(
          state: self.playerState,
          lyricsActive: self.lyricsVisible
        )
        result(nil)
      case "updateArtwork":
        if let typed = args["bytes"] as? FlutterStandardTypedData, !typed.data.isEmpty {
          self.artworkImage = NSImage(data: typed.data)
        } else {
          self.artworkImage = nil
        }
        self.floatingPanel?.updateArtwork(self.artworkImage)
        result(nil)
      case "updateLyrics":
        self.currentLyric = args["current"] as? String ?? ""
        self.nextLyric = args["next"] as? String ?? ""
        self.lyricsPanel?.update(current: self.currentLyric, next: self.nextLyric)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    if Thread.isMainThread {
      work()
    } else {
      DispatchQueue.main.async(execute: work)
    }
  }

  private func applyPanels(floating: Bool, lyrics: Bool, locked: Bool) {
    floatingVisible = floating
    lyricsVisible = lyrics
    lyricsLocked = locked

    if floating {
      let panel = ensureFloatingPanel()
      panel.update(state: playerState, lyricsActive: lyricsVisible)
      panel.updateArtwork(artworkImage)
      if !panel.isVisible {
        panel.orderFrontRegardless()
      }
    } else {
      floatingPanel?.orderOut(nil)
    }

    if lyrics {
      let panel = ensureLyricsPanel()
      panel.update(current: currentLyric, next: nextLyric)
      panel.setLocked(lyricsLocked)
      if !panel.isVisible {
        panel.orderFrontRegardless()
      }
    } else {
      lyricsPanel?.orderOut(nil)
    }

    floatingPanel?.update(state: playerState, lyricsActive: lyricsVisible)
  }

  private func ensureFloatingPanel() -> FloatingPlayerPanel {
    if let existing = floatingPanel {
      return existing
    }
    let panel = FloatingPlayerPanel(
      onCommand: { [weak self] action in
        self?.sendCommand(action)
      },
      onActivateApp: { [weak self] in
        self?.bringMainWindowToFront()
      }
    )
    panel.positionDefault(relativeTo: mainWindow?.screen ?? NSScreen.main)
    floatingPanel = panel
    return panel
  }

  private func ensureLyricsPanel() -> DesktopLyricsPanel {
    if let existing = lyricsPanel {
      return existing
    }
    let panel = DesktopLyricsPanel(
      onCommand: { [weak self] action in
        self?.sendCommand(action)
      },
      onActivateApp: { [weak self] in
        self?.bringMainWindowToFront()
      }
    )
    panel.positionDefault(relativeTo: mainWindow?.screen ?? NSScreen.main)
    lyricsPanel = panel
    return panel
  }

  private func sendCommand(_ action: String) {
    channel.invokeMethod("command", arguments: ["action": action])
  }

  private func bringMainWindowToFront() {
    NSApp.activate(ignoringOtherApps: true)
    if let window = mainWindow {
      if window.isMiniaturized {
        window.deminiaturize(nil)
      }
      window.makeKeyAndOrderFront(nil)
    }
  }

  private func closeAllPanels() {
    floatingVisible = false
    lyricsVisible = false
    floatingPanel?.orderOut(nil)
    lyricsPanel?.orderOut(nil)
  }
}

private struct PlayerSnapshot {
  let hasTrack: Bool
  let title: String
  let artist: String
  let playing: Bool
  let canPrevious: Bool
  let canNext: Bool

  static let empty = PlayerSnapshot(
    hasTrack: false,
    title: "听澜",
    artist: "暂无正在播放的歌曲",
    playing: false,
    canPrevious: false,
    canNext: false
  )
}

private class NonActivatingPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  init(contentRect: NSRect) {
    super.init(
      contentRect: contentRect,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isFloatingPanel = true
    level = .floating
    hidesOnDeactivate = false
    isOpaque = false
    backgroundColor = .clear
    isReleasedWhenClosed = false
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
  }
}

private final class FloatingPlayerPanel: NonActivatingPanel {
  private static let panelSize = NSSize(width: 364, height: 76)

  private let onCommand: (String) -> Void
  private let onActivateApp: () -> Void

  private let coverButton = CoverButton()
  private let titleLabel = NSTextField(labelWithString: "听澜")
  private let artistLabel = NSTextField(labelWithString: "暂无正在播放的歌曲")
  private let prevButton = NSButton()
  private let playButton = NSButton()
  private let nextButton = NSButton()
  private let lyricsButton = NSButton()
  private let closeButton = NSButton()

  init(
    onCommand: @escaping (String) -> Void,
    onActivateApp: @escaping () -> Void
  ) {
    self.onCommand = onCommand
    self.onActivateApp = onActivateApp
    super.init(contentRect: NSRect(origin: .zero, size: Self.panelSize))
    hasShadow = true
    isMovableByWindowBackground = true
    setupContent()
  }

  func positionDefault(relativeTo screen: NSScreen?) {
    let visible = (screen ?? NSScreen.main)?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    let margin: CGFloat = 24
    let origin = NSPoint(
      x: max(visible.minX + margin, visible.maxX - Self.panelSize.width - margin),
      y: visible.minY + margin
    )
    setFrameOrigin(origin)
  }

  private func setupContent() {
    let visual = NSVisualEffectView(
      frame: NSRect(origin: .zero, size: Self.panelSize)
    )
    visual.material = .hudWindow
    visual.blendingMode = .behindWindow
    visual.state = .active
    visual.wantsLayer = true
    visual.layer?.cornerRadius = 18
    visual.layer?.masksToBounds = true
    visual.layer?.borderWidth = 0.75
    visual.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

    coverButton.translatesAutoresizingMaskIntoConstraints = false
    coverButton.target = self
    coverButton.action = #selector(handleActivateApp)
    coverButton.toolTip = "打开听澜主窗口"

    titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    titleLabel.textColor = .labelColor
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.maximumNumberOfLines = 1
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    artistLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    artistLabel.textColor = .secondaryLabelColor
    artistLabel.lineBreakMode = .byTruncatingTail
    artistLabel.maximumNumberOfLines = 1
    artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let textStack = NSStackView(views: [titleLabel, artistLabel])
    textStack.orientation = .vertical
    textStack.alignment = .leading
    textStack.spacing = 2
    textStack.translatesAutoresizingMaskIntoConstraints = false

    configureIconButton(
      prevButton,
      symbol: "backward.fill",
      pointSize: 13,
      tooltip: "上一首",
      action: #selector(handlePrevious)
    )
    configureIconButton(
      playButton,
      symbol: "play.fill",
      pointSize: 14,
      tooltip: "播放或暂停",
      action: #selector(handleToggle),
      emphasized: true
    )
    configureIconButton(
      nextButton,
      symbol: "forward.fill",
      pointSize: 13,
      tooltip: "下一首",
      action: #selector(handleNext)
    )
    configureIconButton(
      lyricsButton,
      symbol: "quote.bubble",
      pointSize: 13,
      tooltip: "桌面歌词",
      action: #selector(handleToggleLyrics)
    )
    configureIconButton(
      closeButton,
      symbol: "xmark",
      pointSize: 11,
      tooltip: "关闭系统悬浮窗",
      action: #selector(closeFloatingPanel)
    )

    let controlsStack = NSStackView(views: [
      prevButton,
      playButton,
      nextButton,
      lyricsButton,
      closeButton,
    ])
    controlsStack.orientation = .horizontal
    controlsStack.alignment = .centerY
    controlsStack.spacing = 4
    controlsStack.translatesAutoresizingMaskIntoConstraints = false

    visual.addSubview(coverButton)
    visual.addSubview(textStack)
    visual.addSubview(controlsStack)

    NSLayoutConstraint.activate([
      coverButton.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 12),
      coverButton.centerYAnchor.constraint(equalTo: visual.centerYAnchor),
      coverButton.widthAnchor.constraint(equalToConstant: 52),
      coverButton.heightAnchor.constraint(equalToConstant: 52),

      textStack.leadingAnchor.constraint(equalTo: coverButton.trailingAnchor, constant: 10),
      textStack.centerYAnchor.constraint(equalTo: visual.centerYAnchor),
      textStack.trailingAnchor.constraint(lessThanOrEqualTo: controlsStack.leadingAnchor, constant: -8),

      controlsStack.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -10),
      controlsStack.centerYAnchor.constraint(equalTo: visual.centerYAnchor),
    ])

    contentView = visual
  }

  private func configureIconButton(
    _ button: NSButton,
    symbol: String,
    pointSize: CGFloat,
    tooltip: String,
    action: Selector,
    emphasized: Bool = false
  ) {
    button.translatesAutoresizingMaskIntoConstraints = false
    button.isBordered = false
    button.bezelStyle = .regularSquare
    button.imagePosition = .imageOnly
    button.image = symbolImage(symbol, pointSize: pointSize, weight: .semibold)
    button.contentTintColor = .labelColor
    button.toolTip = tooltip
    button.target = self
    button.action = action
    button.wantsLayer = true
    let side: CGFloat = emphasized ? 32 : 26
    button.layer?.cornerRadius = side / 2
    if emphasized {
      button.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
    }
    NSLayoutConstraint.activate([
      button.widthAnchor.constraint(equalToConstant: side),
      button.heightAnchor.constraint(equalToConstant: side),
    ])
  }

  func update(state: PlayerSnapshot, lyricsActive: Bool) {
    titleLabel.stringValue = state.title
    artistLabel.stringValue = state.artist
    prevButton.isEnabled = state.canPrevious
    prevButton.alphaValue = state.canPrevious ? 1.0 : 0.35
    playButton.isEnabled = state.hasTrack
    playButton.alphaValue = state.hasTrack ? 1.0 : 0.45
    playButton.image = symbolImage(
      state.playing ? "pause.fill" : "play.fill",
      pointSize: 14,
      weight: .semibold
    )
    playButton.toolTip = state.playing ? "暂停" : "播放"
    nextButton.isEnabled = state.canNext
    nextButton.alphaValue = state.canNext ? 1.0 : 0.35
    lyricsButton.image = symbolImage(
      lyricsActive ? "quote.bubble.fill" : "quote.bubble",
      pointSize: 13,
      weight: .semibold
    )
    lyricsButton.contentTintColor = lyricsActive ? .controlAccentColor : .secondaryLabelColor
    lyricsButton.toolTip = lyricsActive ? "关闭桌面歌词" : "打开桌面歌词"
  }

  func updateArtwork(_ image: NSImage?) {
    coverButton.artwork = image
  }

  @objc private func handleActivateApp() { onActivateApp() }
  @objc private func handlePrevious() { onCommand("previous") }
  @objc private func handleToggle() { onCommand("toggle") }
  @objc private func handleNext() { onCommand("next") }
  @objc private func handleToggleLyrics() { onCommand("toggleLyrics") }
  @objc private func closeFloatingPanel() { onCommand("closeFloating") }
}

private final class CoverButton: NSButton {
  var artwork: NSImage? {
    didSet { needsDisplay = true }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    title = ""
    wantsLayer = true
    layer?.cornerRadius = 11
    layer?.masksToBounds = true
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func draw(_ dirtyRect: NSRect) {
    let bounds = self.bounds
    NSColor.labelColor.withAlphaComponent(0.08).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11).fill()

    if let image = artwork, image.size.width > 0, image.size.height > 0 {
      let scale = max(
        bounds.width / image.size.width,
        bounds.height / image.size.height
      )
      let drawSize = NSSize(
        width: image.size.width * scale,
        height: image.size.height * scale
      )
      let drawRect = NSRect(
        x: (bounds.width - drawSize.width) / 2,
        y: (bounds.height - drawSize.height) / 2,
        width: drawSize.width,
        height: drawSize.height
      )
      image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
      return
    }

    if let icon = symbolImage("music.note", pointSize: 20, weight: .medium) {
      let tinted = icon.tinted(with: NSColor.secondaryLabelColor)
      let iconSize = tinted.size
      let drawRect = NSRect(
        x: (bounds.width - iconSize.width) / 2,
        y: (bounds.height - iconSize.height) / 2,
        width: iconSize.width,
        height: iconSize.height
      )
      tinted.draw(in: drawRect)
    }
  }
}

private final class DesktopLyricsPanel: NonActivatingPanel {
  private static let panelSize = NSSize(width: 680, height: 110)

  private let onCommand: (String) -> Void
  private let onActivateApp: () -> Void

  private let container = LyricsHoverView()
  private let lyricsBar = NSView()
  private let currentLabel = NSTextField(labelWithString: "听澜")
  private let nextLabel = NSTextField(labelWithString: "")

  private var locked = false
  private var hovered = false

  init(
    onCommand: @escaping (String) -> Void,
    onActivateApp: @escaping () -> Void
  ) {
    self.onCommand = onCommand
    self.onActivateApp = onActivateApp
    super.init(contentRect: NSRect(origin: .zero, size: Self.panelSize))
    hasShadow = false
    isMovableByWindowBackground = true
    setupContent()
  }

  func positionDefault(relativeTo screen: NSScreen?) {
    let visible = (screen ?? NSScreen.main)?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    let origin = NSPoint(
      x: visible.midX - Self.panelSize.width / 2,
      y: visible.minY + 76
    )
    setFrameOrigin(origin)
  }

  private func setupContent() {
    container.frame = NSRect(origin: .zero, size: Self.panelSize)
    container.wantsLayer = true
    container.layer?.cornerRadius = 16
    container.layer?.backgroundColor = NSColor.clear.cgColor
    container.onHoverChanged = { [weak self] inside in
      self?.handleHoverChanged(inside)
    }

    lyricsBar.translatesAutoresizingMaskIntoConstraints = false
    lyricsBar.wantsLayer = true
    lyricsBar.layer?.cornerRadius = 13
    lyricsBar.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
    lyricsBar.alphaValue = 0

    let dragIcon = NSImageView()
    dragIcon.image = symbolImage("line.3.horizontal", pointSize: 11, weight: .medium)
    dragIcon.contentTintColor = NSColor.white.withAlphaComponent(0.78)
    dragIcon.toolTip = "拖动歌词位置"

    let lockButton = makeToolbarButton(
      symbol: "lock.open",
      tooltip: "锁定桌面歌词（鼠标穿透）",
      action: #selector(handleToggleLock)
    )
    let mainButton = makeToolbarButton(
      symbol: "macwindow",
      tooltip: "打开听澜主窗口",
      action: #selector(handleActivateApp)
    )
    let closeButton = makeToolbarButton(
      symbol: "xmark",
      tooltip: "关闭桌面歌词",
      action: #selector(closeLyricsPanel)
    )

    let barStack = NSStackView(views: [dragIcon, lockButton, mainButton, closeButton])
    barStack.orientation = .horizontal
    barStack.alignment = .centerY
    barStack.spacing = 8
    barStack.translatesAutoresizingMaskIntoConstraints = false
    lyricsBar.addSubview(barStack)

    NSLayoutConstraint.activate([
      barStack.leadingAnchor.constraint(equalTo: lyricsBar.leadingAnchor, constant: 10),
      barStack.trailingAnchor.constraint(equalTo: lyricsBar.trailingAnchor, constant: -10),
      barStack.topAnchor.constraint(equalTo: lyricsBar.topAnchor, constant: 3),
      barStack.bottomAnchor.constraint(equalTo: lyricsBar.bottomAnchor, constant: -3),
    ])

    currentLabel.alignment = .center
    currentLabel.lineBreakMode = .byTruncatingTail
    currentLabel.maximumNumberOfLines = 1
    currentLabel.translatesAutoresizingMaskIntoConstraints = false

    nextLabel.alignment = .center
    nextLabel.lineBreakMode = .byTruncatingTail
    nextLabel.maximumNumberOfLines = 1
    nextLabel.translatesAutoresizingMaskIntoConstraints = false

    let textStack = NSStackView(views: [currentLabel, nextLabel])
    textStack.orientation = .vertical
    textStack.alignment = .centerX
    textStack.spacing = 4
    textStack.translatesAutoresizingMaskIntoConstraints = false

    container.addSubview(lyricsBar)
    container.addSubview(textStack)

    NSLayoutConstraint.activate([
      lyricsBar.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
      lyricsBar.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      lyricsBar.heightAnchor.constraint(equalToConstant: 26),

      textStack.topAnchor.constraint(equalTo: lyricsBar.bottomAnchor, constant: 6),
      textStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
      textStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
      textStack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -8),
    ])

    contentView = container
    update(current: "听澜", next: "")
  }

  private func makeToolbarButton(
    symbol: String,
    tooltip: String,
    action: Selector
  ) -> NSButton {
    let button = NSButton()
    button.translatesAutoresizingMaskIntoConstraints = false
    button.isBordered = false
    button.bezelStyle = .regularSquare
    button.imagePosition = .imageOnly
    button.image = symbolImage(symbol, pointSize: 11, weight: .semibold)
    button.contentTintColor = .white
    button.toolTip = tooltip
    button.target = self
    button.action = action
    NSLayoutConstraint.activate([
      button.widthAnchor.constraint(equalToConstant: 20),
      button.heightAnchor.constraint(equalToConstant: 20),
    ])
    return button
  }

  func update(current: String, next: String) {
    currentLabel.attributedStringValue = styledLyric(
      current,
      font: NSFont.systemFont(ofSize: 22, weight: .bold),
      color: .white,
      shadowBlur: 6,
      shadowAlpha: 0.88
    )
    let trimmedNext = next.trimmingCharacters(in: .whitespacesAndNewlines)
    nextLabel.isHidden = trimmedNext.isEmpty
    nextLabel.attributedStringValue = styledLyric(
      trimmedNext,
      font: NSFont.systemFont(ofSize: 14, weight: .medium),
      color: NSColor.white.withAlphaComponent(0.84),
      shadowBlur: 4.5,
      shadowAlpha: 0.78
    )
  }

  func setLocked(_ locked: Bool) {
    self.locked = locked
    ignoresMouseEvents = locked
    isMovableByWindowBackground = !locked
    if locked {
      hovered = false
    }
    refreshChrome(animated: false)
  }

  private func handleHoverChanged(_ inside: Bool) {
    guard !locked else { return }
    hovered = inside
    refreshChrome(animated: true)
  }

  private func refreshChrome(animated: Bool) {
    let show = hovered && !locked
    let bgColor = show
      ? NSColor.black.withAlphaComponent(0.28).cgColor
      : NSColor.clear.cgColor
    if animated {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.16
        lyricsBar.animator().alphaValue = show ? 1.0 : 0.0
      }
    } else {
      lyricsBar.alphaValue = show ? 1.0 : 0.0
    }
    container.layer?.backgroundColor = bgColor
  }

  private func styledLyric(
    _ text: String,
    font: NSFont,
    color: NSColor,
    shadowBlur: CGFloat,
    shadowAlpha: CGFloat
  ) -> NSAttributedString {
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(shadowAlpha)
    shadow.shadowOffset = NSSize(width: 0, height: -1)
    shadow.shadowBlurRadius = shadowBlur

    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.lineBreakMode = .byTruncatingTail

    return NSAttributedString(
      string: text,
      attributes: [
        .font: font,
        .foregroundColor: color,
        .shadow: shadow,
        .paragraphStyle: paragraph,
        .strokeColor: NSColor.black.withAlphaComponent(0.38),
        .strokeWidth: -1.5,
      ]
    )
  }

  @objc private func handleToggleLock() { onCommand("toggleLyricsLock") }
  @objc private func handleActivateApp() { onActivateApp() }
  @objc private func closeLyricsPanel() { onCommand("closeLyrics") }
}

private final class LyricsHoverView: NSView {
  var onHoverChanged: ((Bool) -> Void)?
  private var trackingArea: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingArea {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    onHoverChanged?(true)
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    onHoverChanged?(false)
  }
}

private func symbolImage(
  _ name: String,
  pointSize: CGFloat,
  weight: NSFont.Weight
) -> NSImage? {
  guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
    return nil
  }
  let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
  return base.withSymbolConfiguration(config) ?? base
}

private extension NSImage {
  func tinted(with color: NSColor) -> NSImage {
    let copy = self.copy() as? NSImage ?? self
    copy.lockFocus()
    color.set()
    NSRect(origin: .zero, size: copy.size).fill(using: .sourceAtop)
    copy.unlockFocus()
    copy.isTemplate = false
    return copy
  }
}
