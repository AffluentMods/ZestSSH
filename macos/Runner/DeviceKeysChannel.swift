import CryptoKit
import Foundation
import LocalAuthentication
import Security
#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

/// Device-bound SSH keys (5.3): a P-256 key made in the Secure Enclave,
/// never leaving it, signing only after the person approves each signature
/// (Face ID, Touch ID or the device passcode). What is kept is the key's
/// dataRepresentation, a blob only this device's Secure Enclave can use, in
/// the keychain on this device only. The Dart side is
/// lib/services/device_keys/device_keys.dart. The same file is in
/// ios/Runner and macos/Runner.
final class DeviceKeysChannel {
  static let name = "zestssh/device_keys"
  private static let service = "com.affluentlabs.zestssh.devicekeys"
  private static var channel: FlutterMethodChannel?
  private static let queue = DispatchQueue(label: "zestssh.devicekeys")

  static func register(with messenger: FlutterBinaryMessenger) {
    let c = FlutterMethodChannel(name: name, binaryMessenger: messenger)
    c.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "hardware":
        result(SecureEnclave.isAvailable ? "secureEnclave" : nil)
      case "create":
        run(result) { try create(id(args)) }
      case "publicPoint":
        run(result) { try publicPoint(id(args)) }
      case "sign":
        run(result) {
          guard let data = (args["data"] as? FlutterStandardTypedData)?.data else {
            throw Failure(code: "failed", message: "no data")
          }
          return try sign(
            id(args), data: data,
            title: args["title"] as? String ?? "", reason: args["reason"] as? String ?? "")
        }
      case "delete":
        run(result) {
          try delete(id(args))
          return nil
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    channel = c
  }

  struct Failure: Error {
    let code: String
    let message: String
  }

  /// Off the main thread (a signature waits for the person), answered on it.
  private static func run(_ result: @escaping FlutterResult, _ work: @escaping () throws -> Any?) {
    queue.async {
      let answer: Any?
      do {
        answer = try work()
      } catch let f as Failure {
        answer = FlutterError(code: f.code, message: f.message, details: nil)
      } catch {
        answer = FlutterError(code: kind(of: error), message: "\(error)", details: nil)
      }
      DispatchQueue.main.async { result(answer) }
    }
  }

  private static func id(_ args: [String: Any]) throws -> String {
    guard let id = args["id"] as? String,
      id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil
    else { throw Failure(code: "failed", message: "bad key id") }
    return id
  }

  /// Why the Secure Enclave or LocalAuthentication said no.
  private static func kind(of error: Error) -> String {
    let ns = error as NSError
    if ns.domain == LAErrorDomain {
      switch LAError.Code(rawValue: ns.code) {
      case .userCancel, .appCancel, .systemCancel, .userFallback, .authenticationFailed:
        return "cancelled"
      case .biometryLockout:
        return "lockedOut"
      case .passcodeNotSet, .biometryNotEnrolled:
        return "notEnrolled"
      case .biometryNotAvailable:
        return "unavailable"
      default:
        return "failed"
      }
    }
    // errSecUserCanceled and errSecAuthFailed from the keychain's side.
    if ns.code == Int(errSecUserCanceled) || ns.code == Int(errSecAuthFailed) { return "cancelled" }
    return "failed"
  }

  private static func access() throws -> SecAccessControl {
    var err: Unmanaged<CFError>?
    // userPresence: biometrics or the passcode, and a new face or finger
    // does not end the key (losing SSH keys for that locks people out).
    guard
      let ac = SecAccessControlCreateWithFlags(
        nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &err)
    else {
      throw Failure(code: "failed", message: "access control: \(String(describing: err?.takeRetainedValue()))")
    }
    return ac
  }

  private static func create(_ id: String) throws -> [String: Any] {
    guard SecureEnclave.isAvailable else { throw Failure(code: "unavailable", message: "no Secure Enclave") }
    var laErr: NSError?
    if !LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &laErr) {
      throw Failure(code: "notEnrolled", message: "no passcode or biometric is set up")
    }
    let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false, accessControl: access())
    try store(id, key.dataRepresentation)
    return [
      "publicPoint": FlutterStandardTypedData(bytes: key.publicKey.x963Representation),
      "hardware": "secureEnclave",
    ]
  }

  private static func publicPoint(_ id: String) throws -> FlutterStandardTypedData? {
    guard let blob = try load(id) else { return nil }
    // Reading the public half needs no prompt.
    let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob)
    return FlutterStandardTypedData(bytes: key.publicKey.x963Representation)
  }

  private static func sign(_ id: String, data: Data, title: String, reason: String) throws -> FlutterStandardTypedData {
    guard let blob = try load(id) else { throw Failure(code: "keyGone", message: "no key on this device") }
    let context = LAContext()
    context.localizedReason = reason.isEmpty ? title : reason
    let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
    // signature(for:) hashes with SHA-256, as ecdsa-sha2-nistp256 signs.
    let signature = try key.signature(for: data)
    return FlutterStandardTypedData(bytes: signature.derRepresentation)
  }

  private static func delete(_ id: String) throws {
    let q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: id,
    ]
    let s = SecItemDelete(q as CFDictionary)
    if s != errSecSuccess && s != errSecItemNotFound { throw Failure(code: "failed", message: "delete \(s)") }
  }

  private static func store(_ id: String, _ blob: Data) throws {
    try delete(id)
    let q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: id,
      kSecValueData as String: blob,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    ]
    let s = SecItemAdd(q as CFDictionary, nil)
    if s != errSecSuccess { throw Failure(code: "failed", message: "keychain \(s)") }
  }

  private static func load(_ id: String) throws -> Data? {
    let q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: id,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var out: CFTypeRef?
    let s = SecItemCopyMatching(q as CFDictionary, &out)
    if s == errSecItemNotFound { return nil }
    if s != errSecSuccess { throw Failure(code: "failed", message: "keychain \(s)") }
    return out as? Data
  }
}
