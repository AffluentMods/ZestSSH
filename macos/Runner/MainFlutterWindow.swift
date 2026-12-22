import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// The links channel (lib/services/deep_link_service.dart), and the
  /// zestssh:// links that came before the app asked for them
  /// ("getInitialLink", as it starts listening): the first is the one it
  /// opens with, the rest follow it ("onDeepLink"). A Mac had no zestssh://
  /// scheme (Info.plist) and nothing taking a link, so no link reached the
  /// app there. macOS runs one copy of the app: a link opened while it runs
  /// comes to this one, as an Apple event.
  private var deepLinkChannel: FlutterMethodChannel?
  private var earlyLinks: [String] = []
  private var linkAsked = false

  /// Links kept before the app asks: a few, as the app itself keeps.
  private let maxEarlyLinks = 8

  /// The Mac's own passkeys (4.0), on zestssh/passkeys (PasskeyChannel.swift).
  private var passkeys: PasskeyChannel?

  /// Relative mouse on a remote screen (4.0), on zestssh/pointer_capture
  /// (PointerCaptureChannel.swift): this window's pointer held, and given back.
  private var pointerCapture: PointerCaptureChannel?

  /// A remote screen's picture as one texture the engine draws (5.0), on
  /// zestssh/screen_texture (ScreenTextureChannel.swift). This window's engine only: a
  /// screen's window of its own (desktop_multi_window) has its own engine, without it, and draws
  /// the tiles' images.
  private var screenTextures: ScreenTextureChannel?

  /// Active network addresses and VPN state (5.4), on zestssh/network_state
  /// (NetworkStateChannel.swift): filters stale disconnected tunnel IPs and
  /// catches split-tunnel/third-party VPNs via SCDynamicStore.
  private var networkState: NetworkStateChannel?

  /// Window drag channel (5.4), on zestssh/window_drag: starts a native drag
  /// from the stored left-mouse-down NSEvent instead of window_manager's async
  /// window.currentEvent, which can already be a later moved event after
  /// Flutter's drag slop and channel round trip.
  private var windowDragChannel: FlutterMethodChannel?

  /// Most recent left-mouse-down event delivered to this window, cleared on
  /// mouse-up or once handed to performDrag(with:).
  private var lastLeftMouseDown: NSEvent?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // What the keychain's readAll cannot do in the legacy keychain.
    KeychainNames.register(with: flutterViewController.engine.binaryMessenger)

    // Passkeys made and used in the app, where this build may ask for them
    // (a signed build with the associated domains entitlement); the sheet
    // hangs on this window.
    passkeys = PasskeyChannel(messenger: flutterViewController.engine.binaryMessenger) { [weak self] in
      self
    }

    // Relative mouse: the pointer is held for this window only.
    pointerCapture = PointerCaptureChannel(messenger: flutterViewController.engine.binaryMessenger) { [weak self] in
      self
    }

    // A remote screen's picture: buffers the Rust library writes, drawn by the engine.
    screenTextures = ScreenTextureChannel(
      messenger: flutterViewController.engine.binaryMessenger,
      textures: flutterViewController.registrar(forPlugin: "ZestScreenTexture").textures)

    // The Secure Enclave, for the vault's hardware layer.
    SecureEnclaveChannel.register(with: flutterViewController.engine.binaryMessenger)
    // Device-bound SSH keys (5.3): made and used in the Secure Enclave (DeviceKeysChannel.swift).
    DeviceKeysChannel.register(with: flutterViewController.engine.binaryMessenger)

    // Active network interfaces, VPN state, and SCDynamicStore change notifications (5.4).
    networkState = NetworkStateChannel(messenger: flutterViewController.engine.binaryMessenger)

    // A copied secret (lib/utils/secret_clipboard.dart), marked as one (nspasteboard.org) for
    // clipboard managers to pass over.
    FlutterMethodChannel(
      name: "zestssh/secret_clipboard",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    ).setMethodCallHandler { call, result in
      guard call.method == "copy", let args = call.arguments as? [String: Any],
            let text = args["text"] as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
      let board = NSPasteboard.general
      board.clearContents()
      board.declareTypes([.string, concealed], owner: nil)
      board.setString("", forType: concealed)
      result(board.setString(text, forType: .string))
    }

    // Window drag from stored left-mouse-down event (5.4): avoids window_manager's
    // async performDrag(with: window.currentEvent!) reading a later mouse-moved event.
    let dragChannel = FlutterMethodChannel(
      name: "zestssh/window_drag",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    dragChannel.setMethodCallHandler { [weak self] (call, result) in
      guard call.method == "startDragging" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self = self else {
        result(false)
        return
      }
      if self.styleMask.contains(.fullScreen) {
        result(true)
        return
      }
      guard (NSEvent.pressedMouseButtons & 1) != 0,
            let downEvent = self.lastLeftMouseDown,
            downEvent.type == .leftMouseDown,
            downEvent.window === self else {
        result(false)
        return
      }
      let age = ProcessInfo.processInfo.systemUptime - downEvent.timestamp
      guard age >= -0.5 && age <= 2.0 else {
        self.lastLeftMouseDown = nil
        result(false)
        return
      }
      self.lastLeftMouseDown = nil
      result(true)
      DispatchQueue.main.async { [weak self] in
        guard let self = self,
              !self.styleMask.contains(.fullScreen),
              (NSEvent.pressedMouseButtons & 1) != 0 else {
          return
        }
        self.performDrag(with: downEvent)
      }
    }
    windowDragChannel = dragChannel

    let links = FlutterMethodChannel(
      name: "com.affluentlabs.zestssh/deeplink",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    links.setMethodCallHandler { [weak self] (call, result) in
      guard let self = self, call.method == "getInitialLink" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.linkAsked = true
      let early = self.earlyLinks
      self.earlyLinks = []
      result(early.first)
      for link in early.dropFirst() {
        self.deepLinkChannel?.invokeMethod("onDeepLink", arguments: link)
      }
    }
    deepLinkChannel = links
    // Here, before the app finishes launching: the link a click started it
    // for comes as an Apple event right after, and is not lost.
    NSAppleEventManager.shared().setEventHandler(
      self,
      andSelector: #selector(handleGetURL(_:withReplyEvent:)),
      forEventClass: AEEventClass(kInternetEventClass),
      andEventID: AEEventID(kAEGetURL))

    // Native trash: FileManager.trashItem lands a local delete in the macOS
    // Trash (recoverable, with Put Back) instead of unlinking it - the Recycle
    // Bin equivalent used by the SFTP delete-safety flow. Returns true only when
    // every path was trashed; the Dart side falls back to the hold window
    // otherwise.
    let trashChannel = FlutterMethodChannel(
      name: "zestssh/native_trash",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    trashChannel.setMethodCallHandler { (call, result) in
      guard call.method == "trash",
            let args = call.arguments as? [String: Any],
            let paths = args["paths"] as? [String] else {
        result(FlutterMethodNotImplemented)
        return
      }
      let fm = FileManager.default
      var allOk = true
      for path in paths {
        do {
          try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        } catch {
          allOk = false
        }
      }
      result(allOk)
    }

    super.awakeFromNib()
  }

  // The window is NOT hidden at launch (5.4.1). 5.4.0 hid it until Dart had put
  // its saved bounds back and shown it, so that it did not show at the layout
  // file's place first. But everything the start says before that point (a
  // database that does not open, a key macOS does not hand over, data being
  // moved) is said in this window, and anything that keeps the start from
  // reaching that point left an app that ran with no window at all. A window
  // that moves once as it opens is the smaller fault.

  /// Remember the last left-mouse-down event delivered to this window so the
  /// frameless title bar can pass the originating mouse-down event to
  /// NSWindow.performDrag(with:).
  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown {
      lastLeftMouseDown = event
    } else if event.type == .leftMouseUp {
      lastLeftMouseDown = nil
    }
    super.sendEvent(event)
  }

  /// A zestssh:// link opened (a browser, another app): to the app, which
  /// reads it as strictly as on every device and asks before anything is
  /// added or run; the window to the front where the app is running. An
  /// ssh:// link too (5.0, Info.plist): a host typed into Quick connect,
  /// never connected to by itself.
  @objc func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
    guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
          MainFlutterWindow.isAppLink(text) else {
      return
    }
    if linkAsked, let channel = deepLinkChannel {
      if isMiniaturized {
        deminiaturize(nil)
      }
      makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      channel.invokeMethod("onDeepLink", arguments: text)
    } else if earlyLinks.count < maxEarlyLinks {
      earlyLinks.append(text)
    }
  }

  /// Whether [text] is a link the app takes: zestssh:// or ssh://, the
  /// scheme only, in any case. The scheme is read from the text itself, not
  /// from URL(string:), which refuses an ssh:// link whose port is no number
  /// (the app says that link names no host).
  static func isAppLink(_ text: String) -> Bool {
    let lower = text.lowercased()
    return lower.hasPrefix("zestssh://") || lower.hasPrefix("ssh://")
  }
}
