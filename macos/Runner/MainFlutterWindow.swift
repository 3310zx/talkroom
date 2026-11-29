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

    // Talkroom macOS：原生窗口样式（非自绘模糊）。
    // - 隐藏标题文字、透明标题栏：Flutter 工具栏内容延伸至标题栏区域，
    //   与系统红绿灯按钮共存，形成「工具栏与内容」自然层次；
    // - 标题栏区域的玻璃同样来自窗口底层材质（而非自绘透明层），
    //   旧版系统自动回退为透明标题栏 + 纯色表面。
    self.title = "Talkroom"
    self.titleVisibility = .hidden
    self.titlebarAppearsTransparent = true

    // P2：在 Flutter 视图之下铺一整窗原生玻璃。
    // 成功则窗口整体透明（材质透出桌面/窗口后方内容）；
    // 失败（无可用宿主视图）则回退为纯色窗口背景，功能不受影响。
    let glassInstalled = installGlassBackdrop(below: flutterViewController.view)

    // 暴露系统辅助功能偏好（增加对比度 / 降低透明度），供 Flutter 侧
    // 在玻璃材质弱化/不可用时切换到高对比、纯色回退主题。
    let accessibilityChannel = FlutterMethodChannel(
      name: "talkroom/accessibility",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    accessibilityChannel.setMethodCallHandler { call, result in
      guard call.method == "getAccessibilityPrefs" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let ws = NSWorkspace.shared
      result([
        "increaseContrast": ws.accessibilityDisplayShouldIncreaseContrast,
        "reduceTransparency": ws.accessibilityDisplayShouldReduceTransparency,
      ])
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
