import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show SecretKey;

import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';
import 'package:zestssh/services/sync/sync_backend.dart';
import 'package:zestssh/services/sync/zest_server_backend.dart';
import 'package:zestssh/services/sync_service.dart' show SyncException;

/// A sync server's answer of 200 that is not what the app reads (a field missing or of another
/// type, text that is not JSON, base64 that is not) was read with unguarded casts, so it failed as a
/// TypeError or a FormatException: said as a failure on this device, with nothing of the server in
/// it. It is now a SyncException that says the server's answer could not be read.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  setUpAll(() {
    PackageInfo.setMockInitialValues(
        appName: 'ZestSSH', packageName: 'demo', version: '5.0.0', buildNumber: '1', buildSignature: '');
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  tearDown(() => ZestServerBackend.debugHttpClient = null);

  ZestServerBackend own() => ZestServerBackend(
        baseUrl: 'https://sync.example.com/v1',
        kind: SyncBackendKind.custom,
        staticToken: 'demo-token',
        requiresEntitlement: false,
      );

  void answers(String body, {int status = 200}) =>
      ZestServerBackend.debugHttpClient = MockClient((request) async => http.Response(body, status));

  Matcher unreadable(String what) => isA<SyncException>()
      .having((e) => e.message, 'message', en.syncStoreAnswerUnreadable)
      .having((e) => e.detail, 'detail', contains(what));

  final pulled = {
    'encrypted_data': base64Encode([1, 2, 3]),
    'salt': base64Encode([4, 5, 6]),
    'version': 3,
    'updated_at': '2026-11-30T10:00:00Z',
  };

  test('a pull answer with a field missing, of another type, or not base64 is said as unreadable', () async {
    for (final body in [
      jsonEncode({...pulled}..remove('version')),
      jsonEncode({...pulled, 'version': 'three'}),
      jsonEncode({...pulled, 'encrypted_data': 'not base64 !!'}),
      jsonEncode({...pulled, 'updated_at': 'yesterday'}),
      jsonEncode({...pulled, 'argon2_params': 'strong'}),
      jsonEncode([1, 2, 3]),
      '<html>not json</html>',
    ]) {
      answers(body);
      await expectLater(own().pull(), throwsA(unreadable('Pull')), reason: body);
    }
  });

  test('a status, a push acknowledgement and a verification the same', () async {
    answers(jsonEncode({'has_data': 'yes', 'version': 1, 'blob_size': 2}));
    await expectLater(own().getStatus(), throwsA(unreadable('Status check')));

    answers(jsonEncode({'ok': true}));
    await expectLater(
        own().push(
            data: const {'connections': []},
            dek: SecretKey(List.filled(32, 7)),
            salt: Uint8List(16),
            verificationHash: Uint8List(32),
            expectedVersion: 0),
        throwsA(unreadable('Push')));

    answers(jsonEncode({'valid': 'maybe'}));
    await expectLater(own().verifyPassword(SecretKey(List.filled(32, 7))), throwsA(unreadable('Verification')));
  });

  test('a well-formed pull is read as before', () async {
    answers(jsonEncode(pulled));
    final result = await own().pull();
    expect(result.version, 3);
    expect(result.encryptedData, [1, 2, 3]);
    expect(result.updatedAt, DateTime.utc(2026, 11, 30, 10));
  });
}
