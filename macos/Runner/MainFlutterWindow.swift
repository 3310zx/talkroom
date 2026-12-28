import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private enum Persistence {
    static let frameKey = "llm_chat_window_frame"
    static let defaultWidth: CGFloat = 1280
    static let defaultHeight: CGFloat = 800
    // Talkroom macOS 重构：桌面端默认两栏（会话列表 | 聊天区），
    // 最小宽度从 1200 放宽到 1000；详情面板需窗口 >= 1000 才可展开。
    /// P3：桌面端最小宽度下调到 900（三栏 + 详情面板仍可用）。
    static let minWidth: CGFloat = 900
    static let minHeight: CGFloat = 700
  }

  /// 窗口底层原生玻璃材质（P2）：铺在 Flutter 视图之下、整窗铺满。
  /// Flutter 侧只在侧栏/工具栏区域留空让其透出，内容区保持不透明。
  private var glassBackdrop: TalkroomGlassBackdrop?

  /// 材质类型标识（"liquid" / "vibrancy" / "none"），经通道报给 Flutter，
  /// 作为「侧栏是否透明」的唯一依据，避免出现透明但无材质的透底。
  private var glassKind = "none"

  /// 原生窗口通道（供全屏切换时主动同步红绿灯安全边距）。
  private var windowChannel: FlutterMethodChannel?

  /// 桌面输入增强通道（外部文件/图片拖拽 & 剪贴板图片/文件直粘）。
  private var desktopInputChannel: FlutterMethodChannel?

  /// 辅助功能与系统强调色通道（实时同步增加对比度 / 降低透明度 / Accent Color）。
  private var accessibilityChannel: FlutterMethodChannel?

  /// 通知监听令牌（deinit 时清理）。
  private var accessibilityObserver: NSObjectProtocol?
  private var accentColorObserver: NSObjectProtocol?

  /// 纯色回退底色：材质不可用（或系统降低透明度）时与主题表面同色。
  private static func surfaceColor() -> NSColor {
    return NSColor(name: nil) { appearance in
      let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      return NSColor(
        calibratedRed: isDark ? 0.067 : 1.0,
        green: isDark ? 0.067 : 1.0,
        blue: isDark ? 0.067 : 1.0,
        alpha: 1.0)
    }
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    // 玻璃材质由原生底层承担，Flutter 画布必须透明才能真正透出材质。
    flutterViewController.backgroundColor = NSColor.clear
    self.contentViewController = flutterViewController
    self.setFrame(self.frame, display: true)
    RegisterGeneratedPlugins(registry: flutterViewController)

    // Talkroom macOS：原生融合窗口样式（非自绘模糊）。
    // - 开启 fullSizeContentView + 隐藏标题文字 + 透明标题栏：彻底消除系统顶部 28pt
    //   空白标题栏叠在 Flutter 顶栏上的「双层顶栏」，让红绿灯直接融入侧栏/顶栏；
    // - 标题栏区域的玻璃同样来自窗口底层材质（而非自绘透明层）。
    self.title = "Talkroom"
    self.styleMask.insert(.fullSizeContentView)
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true
    self.isMovableByWindowBackground = false

    // P2：在 Flutter 视图之下铺一整窗原生玻璃。
    // 成功则窗口整体透明（材质透出桌面/窗口后方内容）；
    // 失败（无可用宿主视图）则回退为纯色窗口背景，功能不受影响。
    let glassInstalled = installGlassBackdrop(below: flutterViewController.view)

    // 暴露系统辅助功能偏好（增加对比度 / 降低透明度）与系统强调色（Accent Color），
    // 并实时监听系统设置变化，供 Flutter 侧即时切换高对比、纯色回退及莫奈主题。
    let a11yChannel = FlutterMethodChannel(
      name: "talkroom/accessibility",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    self.accessibilityChannel = a11yChannel
    a11yChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "getAccessibilityPrefs":
        result(self.currentAccessibilityPayload())
      case "getAccentColor":
        result(["hex": self.currentAccentColorHex() ?? ""])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.accessibilityChannel?.invokeMethod(
        "onAccessibilityChanged",
        arguments: self.currentAccessibilityPayload())
    }
    accentColorObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("AppleColorPreferencesChangedNotification"),
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.accessibilityChannel?.invokeMethod(
        "onAccentColorChanged",
        arguments: ["hex": self.currentAccentColorHex() ?? ""])
    }

    // 暴露窗口底层实际注入的材质类型，Flutter 侧据此决定侧栏/工具栏是否透出。
    let glassChannel = FlutterMethodChannel(
      name: "talkroom/glass",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    glassChannel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "getBackdrop":
        result(["kind": self?.glassKind ?? "none"])
      case "setAppearance":
        // 材质外观跟随 Flutter 主题亮度（而非系统外观），
        // 避免「系统深色 + App 浅色」时玻璃渲染成深色块。
        let isDark = (call.arguments as? String) == "dark"
        self?.glassBackdrop?.appearance = NSAppearance(
          named: isDark ? .darkAqua : .aqua)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 窗口交互与红绿灯融合通道（拖拽窗口、双击标题栏缩放、全屏状态同步）。
    let winChannel = FlutterMethodChannel(
      name: "talkroom/window",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    self.windowChannel = winChannel
    winChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "getState":
        result(self.currentWindowStatePayload())
      case "startDrag":
        if let event = NSApp.currentEvent {
          self.performDrag(with: event)
        }
        result(nil)
      case "doubleClickTitlebar":
        self.handleDoubleClickTitlebar()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 桌面输入增强通道（文件/位图 Drag & Drop + ⌘V 剪贴板图片/文件读取）。
    let inputChannel = FlutterMethodChannel(
      name: "talkroom/desktop_input",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    self.desktopInputChannel = inputChannel
    inputChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "readClipboardAttachments":
        let paths = self.extractPasteboardAttachmentPaths(NSPasteboard.general, allowWhenHasText: false)
        result(["paths": paths])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.registerForDraggedTypes([.fileURL, .png, .tiff])

    // 绑定系统集成通道（菜单栏常驻图标 / 全局快捷键 ⌥Space / Dock 菜单与角标）。
    if let appDelegate = NSApp.delegate as? AppDelegate {
      appDelegate.setupSystemChannel(
        binaryMessenger: flutterViewController.engine.binaryMessenger)
    }

    // 最小尺寸约束：避免宽屏两栏布局被压垮
    self.contentMinSize = NSSize(
      width: Persistence.minWidth, height: Persistence.minHeight)

    // 窗口尺寸记忆：优先恢复上次保存的 frame，否则默认 1280x800 居中
    let screen = NSScreen.main?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    var targetFrame: NSRect? = nil
    if let frameString = UserDefaults.standard.string(
      forKey: Persistence.frameKey)
    {
      let saved = NSRectFromString(frameString)
      if saved.width >= Persistence.minWidth,
        saved.height >= Persistence.minHeight
      {
        // 将窗口钳制到主屏可见区域内，避免分辨率变化后窗口跑到屏幕外
        var clamped = saved
        clamped.size.width = min(saved.width, screen.width)
        clamped.size.height = min(saved.height, screen.height)
        clamped.origin.x = min(
          max(saved.origin.x, screen.minX),
          max(screen.minX, screen.maxX - clamped.width))
        clamped.origin.y = min(
          max(saved.origin.y, screen.minY),
          max(screen.minY, screen.maxY - clamped.height))
        targetFrame = clamped
      }
    }
    if targetFrame == nil {
      let width = min(Persistence.defaultWidth, screen.width)
      let height = min(Persistence.defaultHeight, screen.height)
      targetFrame = NSRect(
        x: screen.minX + (screen.width - width) / 2,
        y: screen.minY + (screen.height - height) / 2,
        width: width,
        height: height)
    }
    self.setFrame(targetFrame!, display: true)

    self.delegate = self
    super.awakeFromNib()

    // 窗口透明化必须在 super.awakeFromNib() 之后执行：
    // nib 加载会重置窗口背景色与 isOpaque，提前设置会被覆盖，
    // 导致玻璃只能采样到窗口自身的浅色背景（看起来像纯白纯色），
    // 透不出桌面内容。
    if glassInstalled {
      self.isOpaque = false
      self.backgroundColor = NSColor.clear
      flutterViewController.backgroundColor = NSColor.clear
      flutterViewController.view.wantsLayer = true
      flutterViewController.view.layer?.isOpaque = false
      flutterViewController.view.layer?.backgroundColor = NSColor.clear.cgColor
    } else {
      self.isOpaque = true
      self.backgroundColor = MainFlutterWindow.surfaceColor()
    }
  }

  // MARK: - 原生玻璃材质

  /// 把玻璃材质视图插到 [contentView] 之下（窗口最底层）。
  ///
  /// 返回是否注入成功；同步更新 [glassKind] 供 Flutter 查询。
  private func installGlassBackdrop(below contentView: NSView) -> Bool {
    // 材质必须挂在窗口 contentView 内部（FlutterView 之下）：
    // 只有这样玻璃才会加入该窗口的 backdrop group，采样窗口后方的桌面内容；
    // 挂在 NSThemeFrame 上时采样不到窗口外内容，深色外观下会渲染成深灰色块。
    contentView.wantsLayer = true
    contentView.layer?.backgroundColor = NSColor.clear.cgColor
    let backdrop = TalkroomGlassBackdrop(frame: contentView.bounds)
    backdrop.autoresizingMask = [.width, .height]
    contentView.addSubview(backdrop, positioned: .below, relativeTo: contentView.subviews.first)
    glassBackdrop = backdrop
    glassKind = backdrop.kindName
    return true
  }

  // MARK: - 尺寸记忆

  func windowDidMove(_ notification: Notification) { persistFrame() }
  func windowDidEndLiveResize(_ notification: Notification) { persistFrame() }

  func windowDidEnterFullScreen(_ notification: Notification) {
    notifyWindowStateChanged()
  }

  func windowDidExitFullScreen(_ notification: Notification) {
    notifyWindowStateChanged()
  }

  private func currentWindowStatePayload() -> [String: Any] {
    let isFullScreen = self.styleMask.contains(.fullScreen)
    // 计算真实红绿灯右边界（加上 8pt 呼吸间距），兜底 76pt。
    var trafficWidth: CGFloat = 76.0
    if let zoomBtn = self.standardWindowButton(.zoomButton) {
      trafficWidth = max(72.0, ceil(zoomBtn.frame.maxX + 10.0))
    }
    return [
      "fullSizeTitlebar": self.styleMask.contains(.fullSizeContentView),
      "isFullScreen": isFullScreen,
      "trafficLightWidth": trafficWidth,
      "trafficLightHeight": 28.0,
    ]
  }

  private func notifyWindowStateChanged() {
    windowChannel?.invokeMethod(
      "onWindowStateChanged",
      arguments: currentWindowStatePayload())
  }

  private func handleDoubleClickTitlebar() {
    let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
    if action == "None" {
      return
    } else if action == "Minimize" {
      self.miniaturize(nil)
    } else {
      self.zoom(nil)
    }
  }

  private func currentAccessibilityPayload() -> [String: Any] {
    let ws = NSWorkspace.shared
    var payload: [String: Any] = [
      "increaseContrast": ws.accessibilityDisplayShouldIncreaseContrast,
      "reduceTransparency": ws.accessibilityDisplayShouldReduceTransparency,
    ]
    if let hex = currentAccentColorHex() {
      payload["accentColor"] = hex
    }
    return payload
  }

  private func currentAccentColorHex() -> String? {
    guard let srgb = NSColor.controlAccentColor.usingColorSpace(.sRGB) else {
      return nil
    }
    let r = max(0, min(255, Int((srgb.redComponent * 255.0).rounded())))
    let g = max(0, min(255, Int((srgb.greenComponent * 255.0).rounded())))
    let b = max(0, min(255, Int((srgb.blueComponent * 255.0).rounded())))
    return String(format: "#%02X%02X%02X", r, g, b)
  }

  deinit {
    if let observer = accessibilityObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
    if let observer = accentColorObserver {
      DistributedNotificationCenter.default().removeObserver(observer)
    }
  }

  // MARK: - Drag & Drop 与剪贴板图片/文件提取

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    let pb = sender.draggingPasteboard
    if canExtractAttachment(from: pb) {
      desktopInputChannel?.invokeMethod("onDragHover", arguments: true)
      return .copy
    }
    return []
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    return canExtractAttachment(from: sender.draggingPasteboard) ? .copy : []
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    desktopInputChannel?.invokeMethod("onDragHover", arguments: false)
  }

  func draggingEnded(_ sender: NSDraggingInfo) {
    desktopInputChannel?.invokeMethod("onDragHover", arguments: false)
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    desktopInputChannel?.invokeMethod("onDragHover", arguments: false)
    let paths = extractPasteboardAttachmentPaths(
      sender.draggingPasteboard,
      allowWhenHasText: true)
    guard !paths.isEmpty else { return false }
    desktopInputChannel?.invokeMethod("onFilesDropped", arguments: paths)
    return true
  }

  private func canExtractAttachment(from pb: NSPasteboard) -> Bool {
    if let urls = pb.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL], !urls.isEmpty {
      return true
    }
    if pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil {
      return true
    }
    return false
  }

  /// 从 NSPasteboard 提取本地文件路径或将纯内存位图落盘为临时 PNG 文件。
  private func extractPasteboardAttachmentPaths(
    _ pb: NSPasteboard,
    allowWhenHasText: Bool
  ) -> [String] {
    // 1. 优先读取文件 URL（如从 Finder 拖拽或 ⌘C 复制文件）。
    if let urls = pb.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL], !urls.isEmpty {
      var validPaths: [String] = []
      for url in urls {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
          !isDir.boolValue
        {
          validPaths.append(url.path)
        }
      }
      if !validPaths.isEmpty {
        return validPaths
      }
    }

    // 2. 粘贴场景下，若剪贴板带有非空文本（如网页/表格富文本同时附带 tiff），优先让文本粘贴处理。
    if !allowWhenHasText {
      if let text = pb.string(forType: .string),
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        return []
      }
    }

    // 3. 提取内存 PNG / TIFF 位图（如 ⌘⌃⇧4 截屏到剪贴板）并写入沙盒临时目录。
    var pngData: Data? = pb.data(forType: .png)
    if pngData == nil, let tiffData = pb.data(forType: .tiff) {
      if let rep = NSBitmapImageRep(data: tiffData) {
        pngData = rep.representation(using: .png, properties: [:])
      }
    }
    guard let data = pngData, !data.isEmpty else {
      return []
    }
    let stamp = Int(Date().timeIntervalSince1970 * 1000)
    let fileName = "screenshot_\(stamp).png"
    let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent(fileName)
    do {
      try data.write(to: tempURL, options: .atomic)
      return [tempURL.path]
    } catch {
      return []
    }
  }

  private func persistFrame() {
    UserDefaults.standard.set(
      NSStringFromRect(self.frame), forKey: Persistence.frameKey)
  }
}

/// Talkroom 窗口底层原生玻璃材质（P2）。
///
/// - macOS 26+：`NSGlassEffectView`（Liquid Glass，regular 样式）；
/// - macOS 12–15：`NSVisualEffectView`（sidebar 材质，behindWindow 取窗口后方内容）。
///
/// 仅作为整窗底层材质使用，Flutter 侧不自绘模糊，材质始终是系统原生效果。
final class TalkroomGlassBackdrop: NSView {
  /// 材质类型标识："liquid" / "vibrancy"。
  private(set) var kindName = "none"

  private let material: NSView

  override init(frame frameRect: NSRect) {
    if #available(macOS 26.0, *) {
      let glass = NSGlassEffectView(frame: frameRect)
      glass.style = .regular
      // 整窗铺满：圆角交给窗口自身形状，避免出现内嵌圆角亮边。
      glass.cornerRadius = 0
      material = glass
      kindName = "liquid"
    } else {
      let effect = NSVisualEffectView(frame: frameRect)
      effect.material = .sidebar
      effect.blendingMode = .behindWindow
      effect.state = .followsWindowActiveState
      material = effect
      kindName = "vibrancy"
    }

    super.init(frame: frameRect)

    wantsLayer = true
    material.frame = bounds
    material.autoresizingMask = [.width, .height]
    addSubview(material)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }
}
