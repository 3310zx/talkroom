import Carbon.HIToolbox
import Cocoa
import Darwin
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var instanceLockFD: Int32 = -1

  // MARK: - 原生系统集成状态（菜单栏常驻 / 全局快捷键 / Dock 菜单 / 后台驻留）
  private var systemChannel: FlutterMethodChannel?
  private var statusItem: NSStatusItem?
  private var hotKeyRef: EventHotKeyRef?
  private var hotKeyHandlerRef: EventHandlerRef?
  private var closeToBackground = true
  private var recentConversations: [(id: Int, title: String)] = []

  /// 由 MainFlutterWindow 在 engine 就绪后调用，绑定 `talkroom/system` 通道。
  func setupSystemChannel(binaryMessenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "talkroom/system",
      binaryMessenger: binaryMessenger
    )
    self.systemChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "configure":
        if let dict = call.arguments as? [String: Any] {
          let showMenuBar = (dict["menuBarIcon"] as? Bool) ?? true
          let enableHotKey = (dict["globalHotkey"] as? Bool) ?? true
          self.closeToBackground = (dict["closeToBackground"] as? Bool) ?? true
          self.setStatusItemVisible(showMenuBar)
          self.setGlobalHotKeyEnabled(enableHotKey)
        }
        result(nil)
      case "setRecentConversations":
        if let list = call.arguments as? [[String: Any]] {
          self.recentConversations = list.compactMap { item in
            guard let id = item["id"] as? Int,
              let title = item["title"] as? String
            else { return nil }
            return (id: id, title: title)
          }
        }
        result(nil)
      case "setDockBadge":
        let badge = call.arguments as? String ?? ""
        NSApp.dockTile.badgeLabel = badge.isEmpty ? nil : badge
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // 默认开启菜单栏图标与 ⌥Space 全局呼出快捷键（随后会被 Flutter settings 同步覆盖）。
    setStatusItemVisible(true)
    setGlobalHotKeyEnabled(true)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(
    _ sender: NSApplication
  ) -> Bool {
    return !closeToBackground
  }

  override func applicationShouldHandleReopen(
    _ sender: NSApplication,
    hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag {
      showMainWindow(focusInput: false)
    }
    return true
  }

  override func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    let menu = NSMenu()
    let newItem = NSMenuItem(
      title: "新建会话",
      action: #selector(handleNewConversation(_:)),
      keyEquivalent: ""
    )
    newItem.target = self
    menu.addItem(newItem)

    if !recentConversations.isEmpty {
      menu.addItem(.separator())
      for item in recentConversations.prefix(5) {
        let convItem = NSMenuItem(
          title: item.title.isEmpty ? "未命名会话" : item.title,
          action: #selector(handleOpenRecentConversation(_:)),
          keyEquivalent: ""
        )
        convItem.target = self
        convItem.tag = item.id
        menu.addItem(convItem)
      }
    }
    return menu
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  override func applicationDidFinishLaunching(_ notification: Notification) {
    // 单实例守卫：文件锁（flock 非阻塞）。
    // 多开进程共享同一 SQLite 与本地端口，会导致锁冲突与端口漂移；
    // 优先唤醒已有实例并静默退出本进程。
    guard let appSupport = NSSearchPathForDirectoriesInDomains(
      .applicationSupportDirectory, .userDomainMask, true).first else {
      return
    }
    let dir = (appSupport as NSString).appendingPathComponent("LLM Chat")
    try? FileManager.default.createDirectory(
      atPath: dir, withIntermediateDirectories: true)
    let lockPath = (dir as NSString).appendingPathComponent("instance.lock")
    let fd = open(lockPath, O_CREAT | O_RDWR, 0o644)
    if fd == -1 {
      return
    }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
      close(fd)
      let currentPID = ProcessInfo.processInfo.processIdentifier
      let bundleID = Bundle.main.bundleIdentifier ?? "com.example.llmChatApp"
      let others = NSRunningApplication.runningApplications(
        withBundleIdentifier: bundleID
      ).filter { $0.processIdentifier != currentPID }
      if let existing = others.first {
        existing.activate(options: [.activateAllWindows])
        NSApp.terminate(nil)
        return
      }
      let alert = NSAlert()
      alert.messageText = "Talkroom 已在运行"
      alert.informativeText = "检测到已有实例在运行。为避免数据冲突，请切换到已打开的窗口。"
      alert.alertStyle = .warning
      alert.runModal()
      NSApp.terminate(nil)
      return
    }
    instanceLockFD = fd
  }

  override func applicationWillTerminate(_ notification: Notification) {
    unregisterGlobalHotKey()
    if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
    if instanceLockFD != -1 {
      flock(instanceLockFD, LOCK_UN)
      close(instanceLockFD)
      instanceLockFD = -1
    }
  }

  // MARK: - 菜单栏常驻图标（NSStatusItem）

  private func setStatusItemVisible(_ visible: Bool) {
    if visible {
      if statusItem != nil { return }
      let item = NSStatusBar.system.statusItem(
        withLength: NSStatusItem.squareLength
      )
      if let button = item.button {
        if let image = NSImage(
          systemSymbolName: "bubble.left.and.bubble.right.fill",
          accessibilityDescription: "Talkroom"
        ) {
          image.isTemplate = true
          button.image = image
        } else {
          button.title = "T"
        }
        button.toolTip = "Talkroom（⌥Space 呼出）"
      }
      item.menu = buildStatusMenu()
      statusItem = item
    } else if let item = statusItem {
      NSStatusBar.system.removeStatusItem(item)
      statusItem = nil
    }
  }

  private func buildStatusMenu() -> NSMenu {
    let menu = NSMenu()
    let showItem = NSMenuItem(
      title: "显示 Talkroom",
      action: #selector(handleShowMainWindow(_:)),
      keyEquivalent: ""
    )
    showItem.target = self
    menu.addItem(showItem)

    let newItem = NSMenuItem(
      title: "新建会话",
      action: #selector(handleNewConversation(_:)),
      keyEquivalent: ""
    )
    newItem.target = self
    menu.addItem(newItem)

    let searchItem = NSMenuItem(
      title: "搜索会话…",
      action: #selector(handleSearchChats(_:)),
      keyEquivalent: ""
    )
    searchItem.target = self
    menu.addItem(searchItem)

    let settingsItem = NSMenuItem(
      title: "设置…",
      action: #selector(handleOpenSettings(_:)),
      keyEquivalent: ""
    )
    settingsItem.target = self
    menu.addItem(settingsItem)

    menu.addItem(.separator())
    let quitItem = NSMenuItem(
      title: "退出 Talkroom",
      action: #selector(handleQuit(_:)),
      keyEquivalent: "q"
    )
    quitItem.target = self
    menu.addItem(quitItem)
    return menu
  }

  // MARK: - 全局呼出快捷键（Carbon ⌥Space，沙盒友好免辅助功能授权）

  private func setGlobalHotKeyEnabled(_ enabled: Bool) {
    if enabled {
      registerGlobalHotKey()
    } else {
      unregisterGlobalHotKey()
    }
  }

  private func registerGlobalHotKey() {
    if hotKeyRef != nil { return }
    var eventSpec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard),
      eventKind: UInt32(kEventHotKeyPressed)
    )
    let selfPtr = Unmanaged.passUnretained(self).toOpaque()
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, userData in
        guard let userData = userData else { return noErr }
        let delegate = Unmanaged<AppDelegate>.fromOpaque(userData)
          .takeUnretainedValue()
        DispatchQueue.main.async {
          delegate.toggleMainWindowFromHotKey()
        }
        return noErr
      },
      1,
      &eventSpec,
      selfPtr,
      &hotKeyHandlerRef
    )

    let hotKeyID = EventHotKeyID(
      signature: OSType(0x544C4B52), // 'TLKR'
      id: 1
    )
    RegisterEventHotKey(
      UInt32(kVK_Space),
      UInt32(optionKey),
      hotKeyID,
      GetApplicationEventTarget(),
      0,
      &hotKeyRef
    )
  }

  private func unregisterGlobalHotKey() {
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
      hotKeyRef = nil
    }
    if let handler = hotKeyHandlerRef {
      RemoveEventHandler(handler)
      hotKeyHandlerRef = nil
    }
  }

  // MARK: - 窗口与菜单动作分发

  private func toggleMainWindowFromHotKey() {
    guard let window = mainFlutterWindow else { return }
    if NSApp.isActive && window.isVisible && !window.isMiniaturized {
      window.orderOut(nil)
    } else {
      showMainWindow(focusInput: true)
    }
  }

  private func showMainWindow(focusInput: Bool) {
    guard let window = mainFlutterWindow else { return }
    if window.isMiniaturized {
      window.deminiaturize(nil)
    }
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    if focusInput {
      systemChannel?.invokeMethod(
        "onSystemAction",
        arguments: ["action": "focusInput"]
      )
    }
  }

  @objc private func handleShowMainWindow(_ sender: Any?) {
    showMainWindow(focusInput: true)
  }

  @objc private func handleNewConversation(_ sender: Any?) {
    showMainWindow(focusInput: false)
    systemChannel?.invokeMethod(
      "onSystemAction",
      arguments: ["action": "newConversation"]
    )
  }

  @objc private func handleSearchChats(_ sender: Any?) {
    showMainWindow(focusInput: false)
    systemChannel?.invokeMethod(
      "onSystemAction",
      arguments: ["action": "searchChats"]
    )
  }

  @objc private func handleOpenSettings(_ sender: Any?) {
    showMainWindow(focusInput: false)
    systemChannel?.invokeMethod(
      "onSystemAction",
      arguments: ["action": "settings"]
    )
  }

  @objc private func handleOpenRecentConversation(_ sender: NSMenuItem) {
    showMainWindow(focusInput: true)
    systemChannel?.invokeMethod(
      "onSystemAction",
      arguments: ["action": "openConversation", "id": sender.tag]
    )
  }

  @objc private func handleQuit(_ sender: Any?) {
    NSApp.terminate(nil)
  }

  deinit {
    unregisterGlobalHotKey()
    if instanceLockFD != -1 {
      flock(instanceLockFD, LOCK_UN)
      close(instanceLockFD)
      instanceLockFD = -1
    }
  }
}
