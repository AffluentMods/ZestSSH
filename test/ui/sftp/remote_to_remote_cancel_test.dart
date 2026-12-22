import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/sftp_service.dart';
import 'package:zestssh/services/transfer_cancel_token.dart';
import 'package:zestssh/ui/screens/sftp/sftp_dual_pane_screen.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';

class _RecordingSftpService extends Fake implements SftpService {
  TransferCancelToken? downloadCancelToken;
  TransferCancelToken? uploadCancelToken;
  bool uploaded = false;

  @override
  Future<void> downloadFileToPath(
    String remotePath,
    String localPath, {
    SftpProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
    bool allowResume = true,
    bool preserveTimestamp = true,
    int? maxBytes,
    bool useTransferChannel = false,
  }) async {
    downloadCancelToken = cancelToken;
    cancelToken?.cancel();
    if (cancelToken?.isCancelled ?? false) {
      throw const TransferCancelledException();
    }
    await File(localPath).writeAsBytes(const [1, 2, 3]);
  }

  @override
  Future<void> uploadFileFromPath(
    String localPath,
    String remotePath, {
    SftpProgressCallback? onProgress,
    TransferCancelToken? cancelToken,
    bool preserveTimestamp = true,
    bool preservePermissions = true,
    bool useTransferChannel = false,
  }) async {
    uploadCancelToken = cancelToken;
    uploaded = true;
  }
}

void main() {
  test('remote-to-remote SFTP transfers forward cancelToken and abort before upload when cancelled', () async {
    final srcSvc = _RecordingSftpService();
    final dstSvc = _RecordingSftpService();
    final src = RemotePaneFileSource(service: srcSvc, sourceId: 'remote:a');
    final dst = RemotePaneFileSource(service: dstSvc, sourceId: 'remote:b');
    final token = TransferCancelToken();

    await expectLater(
      bridgeRemoteSftpTransfer(
        src: src,
        dst: dst,
        srcPath: '/a.bin',
        destPath: '/b.bin',
        progress: (_, _) {},
        cancelToken: token,
      ),
      throwsA(isA<TransferCancelledException>()),
    );
    expect(srcSvc.downloadCancelToken, same(token));
    expect(dstSvc.uploaded, isFalse);

    // Ensure sftp_dual_pane_screen.dart forwards cancelToken in both
    // same-host and cross-host remote-to-remote branches.
    final sourceCode = File('lib/ui/screens/sftp/sftp_dual_pane_screen.dart').readAsStringSync();
    expect(sourceCode, contains('bridgeRemoteSftpTransfer('));
    expect(sourceCode, isNot(contains('Future<void> _remoteToRemoteSameHost(')));
    expect(sourceCode, isNot(contains('Future<void> _remoteToRemoteBridged(')));
  });
}
