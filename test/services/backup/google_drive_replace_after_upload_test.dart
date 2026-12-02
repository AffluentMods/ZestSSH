import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zestssh/services/backup/google_drive_destination.dart';
import 'package:zestssh/services/google_desktop_oauth.dart';

/// A computer's browser sign-in, played: connected, with a token.
class _OAuth extends GoogleDesktopOAuth {
  _OAuth() : super(clientId: 'desktop-client.apps.googleusercontent.example');

  @override
  Future<bool> isConnected(Iterable<String> scopes) async => true;

  @override
  Future<String> accessToken(List<String> scopes) async => 'ya29.played-token';
}

/// Drive with a backup folder that already holds `zest-backup.zest` (id old-1).
class _Drive {
  _Drive({required this.uploadStatus});

  final int uploadStatus;
  final calls = <String>[];

  Future<http.Response> serve(http.Request request) async {
    final q = request.url.queryParameters['q'] ?? '';
    if (request.method == 'GET' && q.contains('application/vnd.google-apps.folder')) {
      return http.Response(jsonEncode({
        'files': [
          {'id': 'folder-1', 'name': 'ZestSSH Backups'},
        ],
      }), 200);
    }
    if (request.method == 'GET') {
      calls.add('look up');
      return http.Response(jsonEncode({
        'files': [
          {'id': 'old-1'},
        ],
      }), 200);
    }
    if (request.method == 'POST') {
      calls.add('upload');
      return uploadStatus == 200
          ? http.Response(jsonEncode({'id': 'new-1', 'name': 'zest-backup.zest', 'size': '5'}), 200)
          : http.Response('{"error":"backend error"}', uploadStatus);
    }
    if (request.method == 'DELETE') {
      calls.add('delete ${request.url.pathSegments.last}');
      return http.Response('', 204);
    }
    return http.Response('', 404);
  }
}

/// A backup made again under the same name replaces the copy in Drive only once the new one is
/// there. The old copy was deleted first, so an upload that failed (Drive busy, the line dropped)
/// left no backup of that name at all.
void main() {
  late Directory dir;
  late File file;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('drive_replace_');
    file = File('${dir.path}/zest-backup.zest')..writeAsBytesSync([1, 2, 3, 4, 5]);
  });
  tearDown(() => dir.delete(recursive: true));

  GoogleDriveBackupDestination destination() =>
      GoogleDriveBackupDestination(desktopOAuth: _OAuth(), useDesktopFlow: true);

  test('an upload that fails leaves the copy already in Drive', () async {
    final drive = _Drive(uploadStatus: 500);
    await expectLater(
      http.runWithClient(() => destination().uploadBackup(file, 'zest-backup.zest'), () => MockClient(drive.serve)),
      throwsA(isA<HttpException>()),
    );
    expect(drive.calls, ['look up', 'upload'], reason: 'nothing deleted');
  });

  test('the copy already in Drive is deleted after the new one is uploaded, never the new one', () async {
    final drive = _Drive(uploadStatus: 200);
    await http.runWithClient(
        () => destination().uploadBackup(file, 'zest-backup.zest'), () => MockClient(drive.serve));
    expect(drive.calls, ['look up', 'upload', 'delete old-1']);
  });
}
