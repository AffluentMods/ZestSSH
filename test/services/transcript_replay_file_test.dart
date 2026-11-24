import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/session_transcript_service.dart';
import 'package:zestssh/services/transcript_file.dart';

/// A recording saved encrypted keeps its output's timing after its text, so
/// Transcripts can offer it as a replay and Replay can play it; its header
/// says the host, the address, when and how long, which the list reads from
/// the file's first few kilobytes. One saved as plain text stays the words
/// alone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory folder;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    folder = Directory.systemTemp.createTempSync('zest_replay_file_');
  });

  tearDown(() {
    SessionTranscriptService.forgetAll();
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  });

  String under(String name) => '${folder.path}${Platform.pathSeparator}$name';

  test('the address says who and where, with the port only when it is not 22', () {
    expect(SessionTranscriptService.recordingAddress(username: 'deploy', host: '192.168.10.21', port: 22),
        'deploy@192.168.10.21');
    expect(SessionTranscriptService.recordingAddress(username: 'deploy', host: '192.168.10.21', port: 2222),
        'deploy@192.168.10.21:2222');
    expect(SessionTranscriptService.recordingAddress(host: '2001:db8::1', port: 2200), '[2001:db8::1]:2200');
    expect(SessionTranscriptService.recordingAddress(username: 'deploy', host: null), '');
  });

  test('saved encrypted: the header says it all and the timing follows the text; as plain text, the words alone',
      () async {
    SessionTranscriptService.startRecording('s1', 'web-01', address: 'deploy@192.168.10.21');
    SessionTranscriptService.appendOutput('s1', 'deploy@web-01:~\$ ');
    SessionTranscriptService.appendOutput('s1', 'uptime\r\n');
    SessionTranscriptService.appendOutput('s1', ' 09:12:01 up 6 days\r\n');

    final encrypted = await SessionTranscriptService.saveToPath('s1', under('web-01.zesttx'), encrypt: true);
    final whole = (await SessionTranscriptService.readFromFile(encrypted!))!;
    final header = TranscriptHeader.parse(whole)!;
    expect(header.host, 'web-01');
    expect(header.address, 'deploy@192.168.10.21');
    expect(header.hasReplay, isTrue);
    expect(header.startedAt, isNotNull);
    expect(header.duration, isNotNull);
    final frames = TranscriptFile.frames(whole)!;
    expect([for (final (_, data) in frames) data], ['deploy@web-01:~\$ ', 'uptime\r\n', ' 09:12:01 up 6 days\r\n']);
    // What a person reads is the text without the timing.
    final text = TranscriptFile.text(whole);
    expect(text, contains('uptime\r\n 09:12:01 up 6 days'));
    expect(text, isNot(contains(TranscriptFile.replayMarker)));

    final plain = await SessionTranscriptService.saveToPath('s1', under('web-01.txt'), encrypt: false);
    final plainText = (await SessionTranscriptService.readFromFile(plain!))!;
    expect(TranscriptFile.frames(plainText), isNull);
    expect(TranscriptHeader.parse(plainText)!.hasReplay, isFalse);
    expect(TranscriptHeader.parse(plainText)!.address, 'deploy@192.168.10.21');
  });

  test('the marker printed by a session in its text does not cut it: the last one counts', () {
    final out = StringBuffer('${TranscriptFile.firstLine}\nConnection: web-01\n${'=' * 72}\n\n');
    out.write('cat notes\r\n\n${TranscriptFile.replayMarker}\nnot a frame\r\n');
    TranscriptFile.writeFrames(out, [(const Duration(milliseconds: 1500), 'a "quoted"\nline')]);
    final whole = out.toString();
    expect(TranscriptFile.frames(whole), [(const Duration(milliseconds: 1500), 'a "quoted"\nline')]);
    expect(TranscriptFile.text(whole), contains('not a frame'));
  });

  test('a header from before the timing was kept, and a snapshot, read as text', () {
    final old = TranscriptHeader.parse('${TranscriptFile.firstLine}\nConnection: db-primary\nSession ID: s\n'
        'Started: 2026-11-19T23:05:00.000\nDuration: 0:12:08\n\nSECURITY WARNING\n${'=' * 72}\n')!;
    expect(old.host, 'db-primary');
    expect(old.duration, const Duration(minutes: 12, seconds: 8));
    expect(old.startedAt, DateTime(2026, 11, 19, 23, 5));
    expect(old.hasReplay, isFalse);
    final snap = TranscriptHeader.parse('${TranscriptFile.firstLine} (snapshot of the terminal)\n'
        'Connection: log-store\nSaved: 2026-11-10T17:40:00.000\n')!;
    expect(snap.snapshot, isTrue);
    expect(snap.when, DateTime(2026, 11, 10, 17, 40));
    expect(TranscriptHeader.parse('just some text'), isNull);
  });

  test('the list reads each header from the start of its file, encrypted or not; one from elsewhere has none',
      () async {
    String header(String host, String started, {bool replay = false}) =>
        '${TranscriptFile.firstLine}\nConnection: $host\nAddress: deploy@192.168.10.21\nSession ID: s\n'
        'Started: $started\nDuration: 0:04:31\n${replay ? '${TranscriptFile.replayHeader}\n' : ''}\n${'=' * 72}\n';
    // A long one: its header is read without reading the rest.
    final long = StringBuffer(header('web-01', '2026-11-20T09:12:00.000', replay: true));
    long.write('x' * 200000);
    await SessionTranscriptService.saveTextToPath(long.toString(), under('a.zesttx'), encrypt: true);
    await SessionTranscriptService.saveTextToPath(header('db-primary', '2026-11-19T23:05:00.000'), under('b.txt'),
        encrypt: false);
    // A short encrypted one: the whole file is less than what is read.
    await SessionTranscriptService.saveTextToPath(header('log-store', '2026-11-10T17:40:00.000'), under('c.zesttx'),
        encrypt: true);
    final random = Random(3);
    File(under('d.zesttx')).writeAsBytesSync([1, for (var i = 0; i < 90; i++) random.nextInt(256)]);
    File(under('d.zesttx')).setLastModifiedSync(DateTime(2026, 11, 15));

    final listed = await SessionTranscriptService.listSaved(folder: folder);
    expect([for (final t in listed) t.name], ['a.zesttx', 'b.txt', 'd.zesttx', 'c.zesttx'],
        reason: 'newest first, by when each was recorded');
    expect([for (final t in listed) t.header?.host], ['web-01', 'db-primary', null, 'log-store']);
    expect([for (final t in listed) t.canReplay], [true, false, false, false]);
    expect(listed.first.header!.duration, const Duration(minutes: 4, seconds: 31));
  });
}
