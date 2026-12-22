import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/ui/screens/sftp/sftp_dual_pane_screen.dart';
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart';
import 'package:zestssh/ui/screens/sftp/widgets/transfer_queue_panel.dart';

class _StubRemoteSource extends Fake implements PaneFileSource {
  _StubRemoteSource(this.sourceId);

  @override
  final String sourceId;
}

void main() {
  test('dock and phone _thisDevice uploads and downloads resolve endpoints cleanly on Retry', () {
    final leftLocal = LocalPaneFileSource();
    final rightRemote = _StubRemoteSource('remote:s1');
    final deviceLocal = LocalPaneFileSource(); // fresh instance from _thisDevice(), not identical to leftLocal

    // Dock/phone upload: src is _thisDevice() (not identical to left or right), dst is right pane.
    final uploadSrcSide = paneSideOf(deviceLocal, left: leftLocal, right: rightRemote);
    final uploadDstSide = paneSideOf(rightRemote, left: leftLocal, right: rightRemote);
    expect(uploadSrcSide, isNull);
    expect(uploadDstSide, 1);

    final uploadItem = TransferItem(
      id: 't1',
      localPath: '/tmp/a.txt',
      remotePath: '/srv/a.txt',
      fileName: 'a.txt',
      direction: TransferDirection.upload,
      totalBytes: 10,
      srcSide: uploadSrcSide,
      dstSide: uploadDstSide,
      srcSourceId: deviceLocal.sourceId,
      dstSourceId: rightRemote.sourceId,
    );
    final uploadResolved = resolveRetryTransferEndpoints(
      item: uploadItem,
      left: leftLocal,
      right: rightRemote,
    );
    expect(uploadResolved.src, isA<LocalPaneFileSource>());
    expect(uploadResolved.dst, same(rightRemote));

    // Dock/phone download: src is right pane, dst is _thisDevice().
    final downloadItem = TransferItem(
      id: 't2',
      localPath: '/srv/b.txt',
      remotePath: '/tmp/b.txt',
      fileName: 'b.txt',
      direction: TransferDirection.download,
      totalBytes: 10,
      srcSide: 1,
      dstSide: null,
      srcSourceId: rightRemote.sourceId,
      dstSourceId: deviceLocal.sourceId,
    );
    final downloadResolved = resolveRetryTransferEndpoints(
      item: downloadItem,
      left: leftLocal,
      right: rightRemote,
    );
    expect(downloadResolved.src, same(rightRemote));
    expect(downloadResolved.dst, isA<LocalPaneFileSource>());

    // If the remote pane switched to a different host, Retry must still refuse.
    final otherRemote = _StubRemoteSource('remote:s2');
    final changedResolved = resolveRetryTransferEndpoints(
      item: uploadItem,
      left: leftLocal,
      right: otherRemote,
    );
    expect(changedResolved.src, isNull);
    expect(changedResolved.dst, isNull);

    // Ensure sftp_dual_pane_screen.dart uses paneSideOf and resolveRetryTransferEndpoints.
    final src = File('lib/ui/screens/sftp/sftp_dual_pane_screen.dart').readAsStringSync();
    expect(src, contains('paneSideOf('));
    expect(src, contains('resolveRetryTransferEndpoints('));
  });
}
