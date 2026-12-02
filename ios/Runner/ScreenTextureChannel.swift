import CoreVideo
import Foundation
#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

// A remote screen's picture as one texture the engine draws (5.0), on zestssh/screen_texture
// (lib/features/screens/view/screen_texture.dart). The same file is in ios/Runner and
// macos/Runner.
//
// The picture is kept whole by the Rust library (packages/zest_native/rust/src/screen/texture.rs).
// A texture here keeps three pixel buffers (BGRA, on IOSurfaces the GPU reads where they are)
// that take turns: when the engine asks for the picture on its raster thread (copyPixelBuffer),
// the library writes into the next one only what it lacks since it was last written, and that
// one is drawn. Dart says a frame is ready through markFrameReady below, called by its address
// with the registry's. The library's functions come by the addresses Dart hands over: the
// library is Dart's (its code assets), not linked into the runner.

/// rust/src/lib.rs zest_texture_size: (texture, width out, height out) -> 1 where there is a picture.
private typealias ZestTextureSize = @convention(c) (UInt64, UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?) -> Int32

/// rust/src/lib.rs zest_texture_write: (texture, slot, pixels, bytes a row, width, height, fresh)
/// -> 1 written, 0 no picture, -1 another size, -2 refused.
private typealias ZestTextureWrite = @convention(c) (UInt64, UInt32, UnsafeMutableRawPointer?, Int, UInt32, UInt32, UInt8) -> Int32

/// What Dart calls (by its address) to say a frame of [texture] is ready: [registry] is the
/// engine's texture registry, unretained (the channel keeps it).
private let markFrameReady: @convention(c) (UnsafeMutableRawPointer?, Int64) -> Bool = { registry, texture in
  guard let registry else { return false }
  guard let textures = Unmanaged<AnyObject>.fromOpaque(registry).takeUnretainedValue() as? FlutterTextureRegistry else {
    return false
  }
  if Thread.isMainThread {
    textures.textureFrameAvailable(texture)
  } else {
    DispatchQueue.main.async { textures.textureFrameAvailable(texture) }
  }
  return true
}

/// One screen's picture for the engine: its buffers, the raster thread's only.
private final class ScreenPictureTexture: NSObject, FlutterTexture {
  /// Buffers that take turns: one shown, one the GPU may still read, one written.
  static let buffersKept = 3

  private let picture: UInt64
  private let sizeOf: ZestTextureSize
  private let write: ZestTextureWrite
  private var buffers: [CVPixelBuffer] = []
  private var fresh: [Bool] = []
  private var next = 0
  private var width: UInt32 = 0
  private var height: UInt32 = 0

  init(picture: UInt64, size: ZestTextureSize, write: ZestTextureWrite) {
    self.picture = picture
    self.sizeOf = size
    self.write = write
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    // Twice at most: a picture of another size may come between asking its size and writing.
    for _ in 0..<2 {
      var w: UInt32 = 0
      var h: UInt32 = 0
      guard sizeOf(picture, &w, &h) == 1, w > 0, h > 0 else { return nil }
      if w != width || h != height || buffers.isEmpty {
        guard make(width: w, height: h) else { return nil }
      }
      let slot = next
      let buffer = buffers[slot]
      guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
      let wrote = write(
        picture, UInt32(slot), CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetBytesPerRow(buffer),
        width, height, fresh[slot] ? 1 : 0)
      CVPixelBufferUnlockBaseAddress(buffer, [])
      switch wrote {
      case 1:
        fresh[slot] = false
        next = (slot + 1) % buffers.count
        return Unmanaged.passRetained(buffer)
      case -1:
        // Another size: buffers of it, all of it written.
        width = 0
        continue
      default:
        return nil
      }
    }
    return nil
  }

  private func make(width w: UInt32, height h: UInt32) -> Bool {
    let attributes: [String: Any] = [
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
      kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    var made: [CVPixelBuffer] = []
    for _ in 0..<ScreenPictureTexture.buffersKept {
      var buffer: CVPixelBuffer?
      let status = CVPixelBufferCreate(
        kCFAllocatorDefault, Int(w), Int(h), kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer)
      guard status == kCVReturnSuccess, let buffer else { return false }
      made.append(buffer)
    }
    buffers = made
    fresh = Array(repeating: true, count: made.count)
    next = 0
    width = w
    height = h
    return true
  }
}

/// The channel: "register" {data: the library's texture, size, write: the library's functions'
/// addresses} answers {texture, registrar, mark}, or nil where none can be made (the Dart side
/// then draws the tiles' images); "unregister" {texture}.
final class ScreenTextureChannel {
  private let channel: FlutterMethodChannel
  private let textures: FlutterTextureRegistry
  private var registered: [Int64: ScreenPictureTexture] = [:]

  init(messenger: FlutterBinaryMessenger, textures: FlutterTextureRegistry) {
    self.textures = textures
    channel = FlutterMethodChannel(name: "zestssh/screen_texture", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(nil)
        return
      }
      self.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "register":
      guard let picture = (args?["data"] as? NSNumber)?.uint64Value, picture != 0,
        let size = (args?["size"] as? NSNumber)?.intValue, let sizeAt = UnsafeRawPointer(bitPattern: size),
        let write = (args?["write"] as? NSNumber)?.intValue, let writeAt = UnsafeRawPointer(bitPattern: write)
      else {
        result(nil)
        return
      }
      let texture = ScreenPictureTexture(
        picture: picture,
        size: unsafeBitCast(sizeAt, to: ZestTextureSize.self),
        write: unsafeBitCast(writeAt, to: ZestTextureWrite.self))
      let id = textures.register(texture)
      registered[id] = texture
      result([
        "texture": id,
        "registrar": Int(bitPattern: Unmanaged.passUnretained(textures as AnyObject).toOpaque()),
        "mark": Int(bitPattern: unsafeBitCast(markFrameReady, to: UnsafeRawPointer.self)),
      ])
    case "unregister":
      if let id = (args?["texture"] as? NSNumber)?.int64Value, registered.removeValue(forKey: id) != nil {
        // The engine stops drawing it; the library keeps the picture until Dart frees it.
        textures.unregisterTexture(id)
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
