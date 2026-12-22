import Flutter
import MetricKit
import UIKit
import WidgetKit

/// The app on the UIScene lifecycle (for the iPhone Duo): iOS gives the window
/// to a scene (Info.plist's UIApplicationSceneManifest, FlutterSceneDelegate),
/// and the app's engine is made by the storyboard's FlutterViewController.
/// An app built with Xcode 27 that has no scene does not start at all, and an
/// app built before the iOS 27.1 SDK runs in a box on an iPhone Duo's inner
/// screen.
///
/// What the app delegate did at launch is done once that engine is there
/// (didInitializeImplicitFlutterEngine): the plugins, and the app's own
/// channels (AppChannels below). There is no window here any more: the
/// scene has it.
@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// The app's own channels, held here: Flutter keeps its scene delegates
  /// weakly.
  private var channels: AppChannels?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Check for pending automation from Shortcuts
    checkPendingAutomation()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ZestSSHAppChannels") else { return }
    channels = AppChannels(registrar: registrar)
  }

  /// The App Group the app and its widget share: ZEST_APP_GROUP in the Xcode
  /// project, carried to Info.plist as ZestAppGroup.
  static var appGroup: String {
    (Bundle.main.object(forInfoDictionaryKey: "ZestAppGroup") as? String)
      .flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
      ?? "group.com.affluentlabs.zestssh"
  }

  /// What a Shortcuts action left in the shared defaults (ZestSSHIntents.swift
  /// writes it beside the zestssh://execute or zestssh://snippet link it
  /// opens) is cleared and never run from here. It went to the app as an
  /// automation intent ("onAutomation"), which an app on Android sends with
  /// its key and the app does not ask about: on a cold start a Shortcut's
  /// command went past the question every link gets ("Run this from a
  /// link?"). The link the action opens carries the same command and comes
  /// to the app as every link does (getInitialLink, onDeepLink), asked about
  /// first (DeepLinkService.extractAutomationParams), whether the app was
  /// running or not.
  private func checkPendingAutomation() {
    UserDefaults(suiteName: AppDelegate.appGroup)?.removeObject(forKey: "pending_automation")
  }
}

/// The app's own channels to its Dart side, and the zestssh:// and ssh://
/// links it is opened with (isAppLink). A scene delegate of the engine (as a plugin is): a link
/// comes in the scene's connection options when it starts the app, and to
/// scene(_:openURLContexts:) while the app runs. Any other link (a sign-in's
/// return) is left to the plugins, which Flutter hands it to.
final class AppChannels: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  // Made by the app delegate, never by the plugin registrant.
  static func register(with registrar: FlutterPluginRegistrar) {}

  private let links: FlutterMethodChannel

  /// The zestssh:// link the app was opened with, until the app asks for it
  /// (DeepLinkService.init, "getInitialLink"), and whether it has asked:
  /// a link that comes before then is the one it opens with (the app has
  /// nothing listening for links yet).
  private var initialLink: String?
  private var linkAsked = false

  /// The phone's own passkeys (3.3), on zestssh/passkeys (PasskeyChannel.swift).
  private var passkeys: PasskeyChannel?

  /// A FIDO2 security key held to the iPhone (4.0), on zestssh/fido
  /// (FidoChannel.swift): for an SSH key that lives on one.
  private var fido: FidoChannel?

  /// A remote screen's picture as one texture the engine draws (5.0), on
  /// zestssh/screen_texture (ScreenTextureChannel.swift).
  private var screenTextures: ScreenTextureChannel?

  /// A little time in the background (4.0, remote screens), on
  /// com.affluentlabs.zestssh/background (lib/services/background_grace.dart):
  /// the app's remote screens are closed cleanly before iOS suspends it.
  private var backgroundChannel: FlutterMethodChannel?
  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

  /// The home screen widget (4.0, ios/ZestSSHWidget), on
  /// com.affluentlabs.zestssh/widget (lib/services/widget_service.dart).
  private var widgetChannel: FlutterMethodChannel?

  init(registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()

    // The links channel (lib/services/deep_link_service.dart).
    links = FlutterMethodChannel(name: "com.affluentlabs.zestssh/deeplink", binaryMessenger: messenger)
    super.init()
    links.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "getInitialLink":
        // Handed over once.
        self?.linkAsked = true
        result(self?.initialLink)
        self?.initialLink = nil
      case "getInitialAutomation":
        // Android's intents only; Shortcuts hand over a link.
        result(nil)
      case "setAutomationResult":
        // No app on iOS waits for what a run printed.
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Passkeys: the system's sheet over the app's window.
    passkeys = PasskeyChannel(messenger: messenger) {
      AppChannels.frontWindow()
    }

    // A security key held near the top of the iPhone: bytes to it and back.
    fido = FidoChannel(messenger: messenger)
    // Device-bound SSH keys (5.3): made and used in the Secure Enclave (DeviceKeysChannel.swift).
    DeviceKeysChannel.register(with: messenger)

    // A remote screen's picture: buffers the Rust library writes, drawn by the engine.
    screenTextures = ScreenTextureChannel(messenger: messenger, textures: registrar.textures())

    // A copied secret (lib/utils/secret_clipboard.dart): the system itself takes it off, the app
    // in front or not.
    FlutterMethodChannel(name: "zestssh/secret_clipboard", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "copy", let args = call.arguments as? [String: Any],
              let text = args["text"] as? String, let seconds = args["seconds"] as? Int else {
          result(FlutterMethodNotImplemented)
          return
        }
        UIPasteboard.general.setItems(
          [["public.utf8-plain-text": text]],
          options: [.expirationDate: Date(timeIntervalSinceNow: TimeInterval(seconds))])
        result(true)
      }

    // Time to finish in the background: begun as the app leaves the
    // screen with a remote screen open, ended when it is back or done.
    let background = FlutterMethodChannel(name: "com.affluentlabs.zestssh/background", binaryMessenger: messenger)
    background.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "begin":
        result(self?.beginBackgroundGrace())
      case "end":
        self?.endBackgroundGrace()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    backgroundChannel = background

    // The widget's data: what the app gives it (a host's id, name and
    // address, or only that the app is locked) is kept in the App Group
    // the widget reads, and the widget reloaded.
    let widget = FlutterMethodChannel(name: "com.affluentlabs.zestssh/widget", binaryMessenger: messenger)
    widget.setMethodCallHandler { call, result in
      switch call.method {
      case "setWidgetData":
        guard let json = call.arguments as? String else {
          result(FlutterError(code: "bad_args", message: "setWidgetData takes a JSON string", details: nil))
          return
        }
        result(AppChannels.setWidgetData(json))
      case "reloadWidgets":
        WidgetCenter.shared.reloadAllTimelines()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    widgetChannel = widget

    registrar.addSceneDelegate(self)
  }

  // MARK: Links

  /// A zestssh:// link that started the app is kept for the app to ask for.
  /// True where there was one, so no other plugin is handed the options.
  ///
  /// The app delegate is given the scene's window too: plugins that show
  /// something over the app look for it there (local_auth's alert, printing's
  /// page from HTML, which stops the app where it finds none).
  @objc(scene:willConnectToSession:options:)
  func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
             options connectionOptions: UIScene.ConnectionOptions?) -> Bool {
    if let app = UIApplication.shared.delegate as? FlutterAppDelegate, app.window == nil,
       let window = (scene.delegate as? UIWindowSceneDelegate)?.window ?? nil {
      app.window = window
    }
    guard let url = connectionOptions?.urlContexts.map(\.url).first(where: AppChannels.isAppLink) else {
      return false
    }
    receive(url)
    return true
  }

  /// A zestssh:// or ssh:// link opened while the app runs goes to the app; any other
  /// (a sign-in's return, which plugins take) goes on as before.
  @objc(scene:openURLContexts:)
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    let appLinks = URLContexts.map(\.url).filter(AppChannels.isAppLink)
    guard !appLinks.isEmpty else { return false }
    appLinks.forEach(receive)
    return true
  }

  /// The app's links: zestssh://, and ssh:// (5.0, Info.plist: a host typed
  /// into Quick connect, never connected to by itself). The scheme only, in
  /// any case; the Dart side reads the rest as strictly as any link.
  private static func isAppLink(_ url: URL) -> Bool {
    let scheme = url.scheme?.lowercased()
    return scheme == "zestssh" || scheme == "ssh"
  }

  private func receive(_ url: URL) {
    if linkAsked {
      links.invokeMethod("onDeepLink", arguments: url.absoluteString)
    } else {
      initialLink = url.absoluteString
    }
  }

  // MARK: Background time

  /// Asks iOS for time to finish in the background: the seconds it gives, or
  /// nil when it gives none. Out of time, the app is told ("expired") and the
  /// task ends, so iOS never ends the app for holding it.
  private func beginBackgroundGrace() -> Double? {
    if backgroundTask == .invalid {
      backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ZestSSH remote screens") { [weak self] in
        self?.backgroundChannel?.invokeMethod("expired", arguments: nil)
        self?.endBackgroundGrace()
      }
    }
    if backgroundTask == .invalid { return nil }
    let left = UIApplication.shared.backgroundTimeRemaining
    // Still in front, iOS says there is no limit (the largest Double): the
    // usual grace, which the app's own timer then keeps to.
    return left.isFinite && left < 3600 ? left : 30
  }

  private func endBackgroundGrace() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  // MARK: Windows and the widget

  /// The window a passkey sheet is shown over: the key window of the scene in
  /// front, else any window of the app's scenes.
  private static func frontWindow() -> UIWindow? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    if let key = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow {
      return key
    }
    return scenes.lazy.compactMap { $0.keyWindow ?? $0.windows.first }.first
  }

  /// Keeps [json] where the widget reads it and reloads the widget. False
  /// where the App Group is not there (the app was signed without it).
  private static func setWidgetData(_ json: String) -> Bool {
    let group = AppDelegate.appGroup
    guard let shared = UserDefaults(suiteName: group),
          FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil else {
      return false
    }
    shared.set(json, forKey: "widget_data")
    WidgetCenter.shared.reloadAllTimelines()
    return true
  }
}

/// The app's crashes as iOS reports them (MetricKit's MXCrashDiagnostic), handed
/// to the Dart side on zestssh/crash_records, which turns each
/// into a local crash report (docs/crash-reports.md, `source: ios`) and keeps
/// only the call stack's modules and offsets and the exception's kind. Nothing
/// is written here and nothing is sent anywhere: a diagnostic is held in memory
/// until the app asks for it ("diagnostics"), and the app is told when new ones
/// come while it runs ("arrived").
final class CrashRecordsChannel: NSObject, MXMetricManagerSubscriber {
  private let channel: FlutterMethodChannel

  /// Diagnostics delivered while the app runs, until it asks for them.
  private var held: [[String: Any]] = []

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "zestssh/crash_records", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "diagnostics":
        guard let self = self else {
          result([])
          return
        }
        // What came while the app ran, and what iOS delivered before this
        // start (the app reads past ones it has not seen; it keeps which).
        var all = self.held
        self.held.removeAll()
        for payload in MXMetricManager.shared.pastDiagnosticPayloads {
          all.append(contentsOf: CrashRecordsChannel.entries(of: payload))
        }
        result(all)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    MXMetricManager.shared.add(self)
  }

  deinit {
    MXMetricManager.shared.remove(self)
  }

  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    let entries = payloads.flatMap(CrashRecordsChannel.entries(of:))
    guard !entries.isEmpty else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.held.append(contentsOf: entries)
      self.channel.invokeMethod("arrived", arguments: nil)
    }
  }

  /// Each crash of [payload]: its JSON, and the end of the time the payload
  /// covers (milliseconds since 1970), as the report's time.
  private static func entries(of payload: MXDiagnosticPayload) -> [[String: Any]] {
    guard let crashes = payload.crashDiagnostics else { return [] }
    let end = NSNumber(value: Int64(payload.timeStampEnd.timeIntervalSince1970 * 1000))
    return crashes.compactMap { crash -> [String: Any]? in
      guard let json = String(data: crash.jsonRepresentation(), encoding: .utf8) else { return nil }
      return ["json": json, "end": end]
    }
  }
}
