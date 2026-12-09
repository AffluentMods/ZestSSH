import Darwin
import FlutterMacOS
import Foundation
import SystemConfiguration

/// Active network addresses and VPN state on macOS (5.4), on the channels
/// `zestssh/network_state` and `zestssh/network_state/events`
/// (`lib/features/networks/engine/network_state.dart`).
///
/// Two macOS gaps this closes:
///  1. Some macOS VPN clients (notably Palo Alto GlobalProtect) leave their
///     virtual `utun`/`gpd` interface UP with the old IP address still bound
///     after disconnecting. Dart's `NetworkInterface.list()` returns that stale
///     IP, which tricks Subnet rules into thinking the VPN is still connected.
///  2. `connectivity_plus` relies on `NWPathMonitor` for the default route,
///     which misses split-tunnel and third-party macOS VPN clients (both for
///     `vpnUp` and for change notifications).
///
/// We cross-check tunnel interfaces (`utun*`, `gpd*`, `ipsec*`, `ppp*`,
/// `tun*`, `tap*`) against `SCDynamicStore` active services and scoped
/// interfaces (`State:/Network/Service/*/IPv4|IPv6`,
/// `State:/Network/Global/IPv4|IPv6`, and `SCDynamicStoreCopyProxies`
/// `__SCOPED__`). Active tunnel interfaces contribute their non-link-local IPs
/// and set `vpnUp = true`; stale or idle tunnel interfaces (such as a
/// disconnected GlobalProtect `utun` or Apple's internal link-local `utun`
/// interfaces) are excluded.
final class NetworkStateChannel: NSObject, FlutterStreamHandler {
  static let name = "zestssh/network_state"
  static let eventsName = "zestssh/network_state/events"

  private static let tunnelPrefixes = ["utun", "gpd", "ipsec", "ppp", "tun", "tap"]

  private var methods: FlutterMethodChannel?
  private var events: FlutterEventChannel?
  private var sink: FlutterEventSink?
  private var watchStore: SCDynamicStore?
  private let watchQueue = DispatchQueue(label: "com.affluentlabs.zestssh.network_state")

  init(messenger: FlutterBinaryMessenger) {
    super.init()
    let methods = FlutterMethodChannel(name: Self.name, binaryMessenger: messenger)
    methods.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "snapshot":
        result(self.takeSnapshot())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.methods = methods

    let events = FlutterEventChannel(name: Self.eventsName, binaryMessenger: messenger)
    events.setStreamHandler(self)
    self.events = events
  }

  deinit {
    stopWatching()
    methods?.setMethodCallHandler(nil)
    events?.setStreamHandler(nil)
  }

  // MARK: - FlutterStreamHandler

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    stopWatching()
    self.sink = events

    let target = StoreCallbackTarget(owner: self)
    var context = SCDynamicStoreContext(
      version: 0,
      info: Unmanaged.passUnretained(target).toOpaque(),
      retain: { ptr in
        UnsafeRawPointer(Unmanaged<StoreCallbackTarget>.fromOpaque(ptr).retain().toOpaque())
      },
      release: { ptr in
        Unmanaged<StoreCallbackTarget>.fromOpaque(ptr).release()
      },
      copyDescription: nil
    )

    let callback: SCDynamicStoreCallBack = { _, _, info in
      guard let info = info else { return }
      let holder = Unmanaged<StoreCallbackTarget>.fromOpaque(info).takeUnretainedValue()
      DispatchQueue.main.async {
        holder.owner?.notifyChange()
      }
    }

    guard let store = SCDynamicStoreCreate(
      nil,
      "com.affluentlabs.zestssh.network_state.watch" as CFString,
      callback,
      &context
    ) else {
      return nil
    }

    let keys: [CFString] = [
      "State:/Network/Global/IPv4" as CFString,
      "State:/Network/Global/IPv6" as CFString,
      "State:/Network/Global/Proxies" as CFString,
    ]
    let patterns: [CFString] = [
      "State:/Network/Service/[^/]+/IPv4" as CFString,
      "State:/Network/Service/[^/]+/IPv6" as CFString,
      "State:/Network/Interface/[^/]+/IPv4" as CFString,
      "State:/Network/Interface/[^/]+/IPv6" as CFString,
    ]
    SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray)
    SCDynamicStoreSetDispatchQueue(store, watchQueue)
    watchStore = store
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stopWatching()
    return nil
  }

  private func stopWatching() {
    if let store = watchStore {
      SCDynamicStoreSetDispatchQueue(store, nil)
      watchStore = nil
    }
    sink = nil
  }

  private func notifyChange() {
    sink?(true)
  }

  // MARK: - Snapshot

  private func takeSnapshot() -> [String: Any]? {
    guard let store = SCDynamicStoreCreate(
      nil,
      "com.affluentlabs.zestssh.network_state.snapshot" as CFString,
      nil,
      nil
    ) else {
      return nil
    }

    let (activeServiceInterfaces, serviceAddresses) = readActiveDynamicStoreState(store: store)
    let boundByInterface = readBoundInterfaceAddresses()

    var addresses: [String] = []
    var seenAddresses = Set<String>()
    var vpnUp = false

    func appendAddress(_ ip: String) {
      if seenAddresses.insert(ip).inserted {
        addresses.append(ip)
      }
    }

    // Physical (non-tunnel) active interfaces from getifaddrs.
    for (name, ips) in boundByInterface where !Self.isTunnelInterface(name) {
      for ip in ips {
        appendAddress(ip)
      }
    }

    // Tunnel interfaces: only active when backed by an active SCDynamicStore
    // service / scoped entry AND holding at least one routable (non-link-local,
    // non-loopback) IP address.
    var candidateTunnels = Set<String>()
    for name in boundByInterface.keys where Self.isTunnelInterface(name) {
      candidateTunnels.insert(name)
    }
    for name in activeServiceInterfaces where Self.isTunnelInterface(name) {
      candidateTunnels.insert(name)
    }

    for name in candidateTunnels {
      guard activeServiceInterfaces.contains(name) else {
        // Stale tunnel (e.g. disconnected GlobalProtect utun with lingering IP)
        // or idle system utun: ignore its addresses and do not mark VPN up.
        continue
      }
      let ips = (boundByInterface[name] ?? []) + (serviceAddresses[name] ?? [])
      let usable = ips.filter { !Self.isIgnoredAddress($0) }
      if !usable.isEmpty {
        vpnUp = true
        for ip in usable {
          appendAddress(ip)
        }
      }
    }

    return [
      "addresses": addresses,
      "vpnUp": vpnUp,
    ]
  }

  /// Reads active interface names and any service-reported IP addresses from
  /// `SCDynamicStore`.
  private func readActiveDynamicStoreState(
    store: SCDynamicStore
  ) -> (interfaces: Set<String>, addressesByInterface: [String: [String]]) {
    var interfaces = Set<String>()
    var addressesByInterface: [String: [String]] = [:]

    // 1. Active per-service IPv4 and IPv6 configurations (includes NetworkExtension
    //    VPNs like GlobalProtect, WireGuard, Tailscale, AnyConnect, OpenVPN, IKEv2).
    for pattern in ["State:/Network/Service/[^/]+/IPv4", "State:/Network/Service/[^/]+/IPv6"] {
      guard let keys = SCDynamicStoreCopyKeyList(store, pattern as CFString) as? [String] else {
        continue
      }
      for key in keys {
        guard let dict = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
              let iface = dict["InterfaceName"] as? String,
              !iface.isEmpty else {
          continue
        }
        interfaces.insert(iface)
        if let addrs = dict["Addresses"] as? [String] {
          let cleaned = addrs.compactMap(Self.cleanAddress)
          if !cleaned.isEmpty {
            addressesByInterface[iface, default: []].append(contentsOf: cleaned)
          }
        }
      }
    }

    // 2. Global primary interface (full-tunnel VPNs often become PrimaryInterface).
    for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
      if let dict = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
         let primary = dict["PrimaryInterface"] as? String,
         !primary.isEmpty {
        interfaces.insert(primary)
      }
    }

    // 3. Scoped proxy entries: configd lists active scoped service interfaces
    //    (including split-tunnel VPNs) as keys under __SCOPED__.
    if let proxies = SCDynamicStoreCopyProxies(store) as? [String: Any],
       let scoped = proxies["__SCOPED__"] as? [String: Any] {
      for iface in scoped.keys where !iface.isEmpty {
        interfaces.insert(iface)
      }
    }

    return (interfaces, addressesByInterface)
  }

  /// Enumerates UP+RUNNING non-loopback interface addresses via `getifaddrs`.
  private func readBoundInterfaceAddresses() -> [String: [String]] {
    var result: [String: [String]] = [:]
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
      return result
    }
    defer { freeifaddrs(firstAddr) }

    let requiredFlags = UInt32(IFF_UP) | UInt32(IFF_RUNNING)
    var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
    while let ptr = cursor {
      defer { cursor = ptr.pointee.ifa_next }

      let flags = ptr.pointee.ifa_flags
      if (flags & requiredFlags) != requiredFlags { continue }
      if (flags & UInt32(IFF_LOOPBACK)) != 0 { continue }

      guard let addr = ptr.pointee.ifa_addr else { continue }
      let family = Int32(addr.pointee.sa_family)
      if family != AF_INET && family != AF_INET6 { continue }

      var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let status = getnameinfo(
        addr,
        socklen_t(addr.pointee.sa_len),
        &hostBuffer,
        socklen_t(hostBuffer.count),
        nil,
        0,
        NI_NUMERICHOST
      )
      guard status == 0 else { continue }
      let rawIp = String(cString: hostBuffer)
      guard let cleaned = Self.cleanAddress(rawIp) else { continue }

      let name = String(cString: ptr.pointee.ifa_name)
      result[name, default: []].append(cleaned)
    }
    return result
  }

  private static func isTunnelInterface(_ name: String) -> Bool {
    let lower = name.lowercased()
    for prefix in tunnelPrefixes {
      if lower.hasPrefix(prefix) {
        return true
      }
    }
    return false
  }

  private static func cleanAddress(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let noZone = trimmed.split(separator: "%", maxSplits: 1).first.map(String.init) ?? trimmed
    return isIgnoredAddress(noZone) ? nil : noZone
  }

  private static func isIgnoredAddress(_ ip: String) -> Bool {
    let lower = ip.lowercased()
    if lower.isEmpty || lower == "0.0.0.0" || lower == "::" || lower == "::1" {
      return true
    }
    // IPv4 loopback (127.0.0.0/8) and IPv4 link-local (169.254.0.0/16).
    if lower.hasPrefix("127.") || lower.hasPrefix("169.254.") {
      return true
    }
    // IPv6 link-local (fe80::/10 => fe8*, fe9*, fea*, feb*).
    if lower.hasPrefix("fe8") || lower.hasPrefix("fe9") ||
       lower.hasPrefix("fea") || lower.hasPrefix("feb") {
      return true
    }
    return false
  }
}

/// Weak-owner bridge retained by `SCDynamicStoreContext` so the dynamic store
/// callback can never outlive or create a retain cycle with `NetworkStateChannel`.
private final class StoreCallbackTarget {
  weak var owner: NetworkStateChannel?

  init(owner: NetworkStateChannel) {
    self.owner = owner
  }
}
