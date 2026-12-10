import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:zestssh/features/mcp/mcp_tokens.dart';

/// A made-up picture for an AI app's own icon (5.5): two pale eyes on a teal square, 64 pixels a
/// side, as a PNG. Made in a test's real async zone (tester.runAsync).
Future<Uint8List> madeUpPicture() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 64, 64), Paint()..color = const Color(0xFF2F6F73));
  final eye = Paint()..color = const Color(0xFFE8F4F1);
  canvas.drawCircle(const Offset(22, 32), 6, eye);
  canvas.drawCircle(const Offset(42, 32), 6, eye);
  final image = await recorder.endRecording().toImage(64, 64);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

// Made-up AI apps for the MCP tests: an app is its token (5.0, a token per app), so a caller in a
// test has a token's id, and what it may reach is kept under that id.

/// The ids of two made-up AI apps' tokens.
const kTokenA = 'aaaaaaaaaaaaaaaa';
const kTokenB = 'bbbbbbbbbbbbbbbb';

/// What ZestSSH keeps of the token [token] of an AI app the person called [label].
McpAppToken appToken(String id, String token, {String label = 'Claude Code', bool fromBefore = false}) => McpAppToken(
      id: id,
      label: label,
      hash: mcpTokenHash(token),
      createdAt: DateTime.utc(2026, 11, 20),
      fromBefore: fromBefore,
    );

/// The keychain's entry (kMcpTokensKey) for [apps].
String keptTokens(List<McpAppToken> apps) => jsonEncode([for (final a in apps) a.toJson()]);

/// The test keychain, which refuses every read and write while [refusing] is set, as a keychain
/// that is locked or denies access does.
class RefusingKeychain implements FlutterSecureStorage {
  bool refusing = false;
  static const _kept = FlutterSecureStorage();

  @override
  Future<String?> read({required String key, AppleOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions,
      WebOptions? webOptions, AppleOptions? mOptions, WindowsOptions? wOptions}) async {
    if (refusing) throw StateError('the keychain refused');
    return _kept.read(key: key);
  }

  @override
  Future<void> write({required String key, required String? value, AppleOptions? iOptions, AndroidOptions? aOptions,
      LinuxOptions? lOptions, WebOptions? webOptions, AppleOptions? mOptions, WindowsOptions? wOptions}) async {
    if (refusing) throw StateError('the keychain refused');
    await _kept.write(key: key, value: value);
  }

  @override
  Future<void> delete({required String key, AppleOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions,
      WebOptions? webOptions, AppleOptions? mOptions, WindowsOptions? wOptions}) async {
    if (refusing) throw StateError('the keychain refused');
    await _kept.delete(key: key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
