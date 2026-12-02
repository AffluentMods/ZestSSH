import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zestssh/services/backup/google_drive_destination.dart';
import 'package:zestssh/services/google_desktop_oauth.dart';
import 'package:zestssh/ui/screens/settings/settings_screen.dart' show googleDriveBackupOffered;

const _driveFile = 'https://www.googleapis.com/auth/drive.file';

/// The browser sign-in Drive sync uses on a computer, played: what it is asked for, and what it holds.
class _OAuth extends GoogleDesktopOAuth {
  _OAuth() : super(clientId: 'desktop-client.apps.googleusercontent.example');

  final granted = <String>{};
  final signIns = <List<String>>[];
  final tokensAsked = <List<String>>[];

  @override
  Future<bool> isConnected(Iterable<String> scopes) async => granted.containsAll(scopes);

  @override
  Future<String> accessToken(List<String> scopes) async {
    tokensAsked.add(scopes);
    return 'ya29.played-token';
  }

  @override
  Future<String?> signIn(List<String> scopes) async {
    signIns.add(scopes);
    granted.addAll(scopes);
    return 'ops@example.com';
  }
}

/// Google Drive as a backup place on a computer (5.0): the Google plugin has no sign-in there, so a computer
/// had no Drive backup, though Drive sync signs computers in through the browser (platform parity audit,
/// November 2026). The place now uses that sign-in, for its own permission (the files it makes).
void main() {
  test('on a computer the place signs in through the browser, for the files it makes, and uses that token', () async {
    final oauth = _OAuth();
    final drive = GoogleDriveBackupDestination(desktopOAuth: oauth, useDesktopFlow: true);
    expect(await drive.isAuthenticated(), isFalse, reason: 'nothing connected yet');
    await drive.authenticate();
    expect(oauth.signIns, [
      [_driveFile],
    ]);
    expect(await drive.isAuthenticated(), isTrue);

    final asked = <http.Request>[];
    final listed = await http.runWithClient(
      () => drive.listBackups(),
      () => MockClient((request) async {
        asked.add(request);
        // The backup folder, looked up by its type; then the backups in it (none).
        if (request.url.queryParameters['q']?.contains('application/vnd.google-apps.folder') ?? false) {
          return http.Response(jsonEncode({
            'files': [
              {'id': 'folder-1', 'name': 'ZestSSH Backups'},
            ],
          }), 200);
        }
        return http.Response(jsonEncode({'files': []}), 200);
      }),
    );
    expect(listed, isEmpty);
    expect(asked, isNotEmpty);
    for (final r in asked) {
      expect(r.headers['Authorization'], 'Bearer ya29.played-token', reason: '${r.url}');
    }
    expect(oauth.tokensAsked.every((s) => s.length == 1 && s.single == _driveFile), isTrue,
        reason: 'the token asked for is the place\'s own permission');
  });

  test('a computer that never connected Drive for backups is not taken for one that did', () async {
    // Drive sync's own permission (the app's hidden folder) is not this place's.
    final oauth = _OAuth()..granted.add('https://www.googleapis.com/auth/drive.appdata');
    final drive = GoogleDriveBackupDestination(desktopOAuth: oauth, useDesktopFlow: true);
    expect(await drive.isAuthenticated(), isFalse);
    expect(oauth.tokensAsked, isEmpty);
  });

  test('offered on a phone, and on a computer whose build has the desktop Google client', () {
    expect(googleDriveBackupOffered(mobile: true, desktopFlow: false, desktopConfigured: false), isTrue);
    expect(googleDriveBackupOffered(mobile: false, desktopFlow: true, desktopConfigured: true), isTrue);
    expect(googleDriveBackupOffered(mobile: false, desktopFlow: true, desktopConfigured: false), isFalse,
        reason: 'a build with no client cannot sign in');
  });
}
