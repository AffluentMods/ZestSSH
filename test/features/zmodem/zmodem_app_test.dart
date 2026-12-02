// ZMODEM (5.0) in the app's own sessions: what a host's sz or rz prints is
// taken out of the terminal's output before it is drawn, the person is asked
// in the strip, the files go through the transfer queue, what is typed meanwhile
// does not reach the host (Ctrl+C stops it), the terminal is the host's again
// afterwards, a locked app refuses at once, and the setting turns it off.
//
// The hosts are played by the test: what they print is given to the session,
// what they are sent is read off them.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/features/zmodem/zmodem_link.dart';
import 'package:zestssh/features/zmodem/zmodem_protocol.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';
import 'package:zestssh/features/zmodem/zmodem_strip.dart';
import 'package:zestssh/l10n/generated/app_localizations_en.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/settings_providers.dart';
import 'package:zestssh/providers/sftp_transfers_provider.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/ssh_service.dart';
import 'package:zestssh/ui/screens/sftp/widgets/transfer_queue_panel.dart';
import 'package:zestssh/utils/redactor.dart';

import '../sharing/share_fakes.dart' show until;

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lock extends StateNotifier<bool> implements AppLockNotifier {
  _Lock() : super(false);

  void set(bool on) => state = on;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A host the test plays: what it is sent is kept, nothing is echoed (sz and
/// rz put the line in raw mode).
class _Host extends ShellService {
  final sent = <int>[];
  final _out = StreamController<Uint8List>.broadcast();
  final _state = StreamController<bool>.broadcast();
  bool _connected = false;

  void prints(List<int> bytes) => _out.add(Uint8List.fromList(bytes));

  void drops() {
    _connected = false;
    _state.add(false);
  }

  @override
  Future<void> connect() async {
    _connected = true;
    _state.add(true);
  }

  @override
  Future<void> disconnect() async {
    if (!_connected) return;
    _connected = false;
    _state.add(false);
  }

  @override
  Stream<Uint8List> get stdout => _out.stream;

  @override
  Stream<Uint8List> get stderr => const Stream.empty();

  @override
  void write(Uint8List data) => sent.addAll(data);

  @override
  void resize(int width, int height) {}

  @override
  bool get isConnected => _connected;

  @override
  Stream<bool> get connectionState => _state.stream;

  @override
  bool get exitedCleanly => false;

  @override
  bool get isEncryptedSsh => true;
}

// What lrzsz's sz sends.
final _szStart = latin1.encode('rz\r**\x18B00000000000000\r\x8a\x11');

List<int> _bin32(int type, [int pos = 0]) {
  final h = ZmodemHeader.at(type, pos);
  final five = [h.type, h.p0, h.p1, h.p2, h.p3];
  final crc = zmCrc32(five);
  final out = BytesBuilder()..add([Zm.zpad, Zm.zdle, Zm.zbin32]);
  final esc = ZmodemEscaper();
  for (final x in [...five, crc & 0xff, (crc >> 8) & 0xff, (crc >> 16) & 0xff, (crc >> 24) & 0xff]) {
    esc.add(out, x);
  }
  return out.takeBytes();
}

List<int> _sub32(List<int> data, int end) {
  final out = BytesBuilder();
  final esc = ZmodemEscaper();
  var crc = 0xffffffff;
  for (final x in data) {
    esc.add(out, x);
    crc = zmCrc32Byte(crc, x);
  }
  crc = (~zmCrc32Byte(crc, end)) & 0xffffffff;
  out
    ..addByte(Zm.zdle)
    ..addByte(end);
  for (final x in [crc & 0xff, (crc >> 8) & 0xff, (crc >> 16) & 0xff, (crc >> 24) & 0xff]) {
    esc.add(out, x);
  }
  return out.takeBytes();
}

List<ZmodemHeader> _headersIn(List<int> sent) {
  final found = <ZmodemHeader>[];
  ZmodemReader((e) {
    if (e is ZmodemHeaderEvent) found.add(e.header);
  }).feed(Uint8List.fromList(sent));
  return found;
}

bool _hasAbort(List<int> sent) {
  for (var i = 0; i + 5 <= sent.length; i++) {
    if (sent.sublist(i, i + 5).every((x) => x == Zm.can)) return true;
  }
  return false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late ProviderContainer container;
  late AppDatabase db;
  late _Lock lock;
  late Directory folder;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {});
    final prefs = await SharedPreferences.getInstance();
    folder = await Directory.systemTemp.createTemp('zm-app-');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    lock = _Lock();
    container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      isAppLockedProvider.overrideWith((ref) => lock),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(workTabsProvider);
    final at = DateTime(2026, 11, 24);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'build-01',
          host: '10.50.0.21',
          port: const Value(22),
          protocol: const Value('ssh'),
          createdAt: at,
          updatedAt: at,
        ));
    container.read(activeSessionsProvider.notifier).debugShellFor = (connection) => _Host();
    debugZmodemCarriedBy = (shell) => shell is _Host;
  });

  tearDown(() async {
    debugZmodemCarriedBy = null;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    container.dispose();
    await db.close();
    if (await folder.exists()) await folder.delete(recursive: true);
  });

  Map<String, SessionState> sessions() => container.read(activeSessionsProvider);
  ActiveSessionsNotifier notifier() => container.read(activeSessionsProvider.notifier);
  _Host host(String id) => sessions()[id]!.session!.shell as _Host;
  Terminal term(String id) => sessions()[id]!.session!.terminal;
  ZmodemView? view(String id) => container.read(zmodemViewProvider(id));
  String screen(String id) => term(id).buffer.getText();

  Future<String> open() async {
    final connection = (await db.connectionsDao.getById('h1'))!;
    final id = notifier().startSession(connection)!;
    await until(() => sessions()[id]?.status == SessionStatus.connected, what: 'the session');
    return id;
  }

  test('sz: asked, the file saved through the queue, nothing of the frames on screen, the prompt after', () async {
    final id = await open();
    final h = host(id);
    h.prints(latin1.encode('user@box:~\$ sz notes.txt\r\n'));
    h.prints(_szStart);
    await until(() => view(id)?.stage == ZmodemStage.asking, what: 'the question');
    expect(view(id)!.direction, ZmodemDirection.download);
    expect(h.sent, isEmpty, reason: 'nothing is answered before the person does');

    // Typed while it is asked: not the host's.
    term(id).textInput('ls\r');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.sent, isEmpty);

    notifier().zmodemOf(id)!.acceptDownload(folder.path);
    await until(() => _headersIn(h.sent).any((x) => x.type == Zm.zrinit), what: 'the ZRINIT');
    h.sent.clear();

    final content = utf8.encode('the notes of the host\n' * 200);
    h.prints([
      ..._bin32(Zm.zfile),
      ..._sub32([...'notes.txt'.codeUnits, 0, ...'${content.length} 0 100644 0 1 ${content.length}'.codeUnits, 0], Zm.zcrcw),
    ]);
    await until(() => _headersIn(h.sent).any((x) => x.type == Zm.zrpos), what: 'the ZRPOS');
    h.prints([
      ..._bin32(Zm.zdata, 0),
      ..._sub32(content.sublist(0, 2048), Zm.zcrcg),
      ..._sub32(content.sublist(2048), Zm.zcrce),
      ..._bin32(Zm.zeof, content.length),
    ]);
    await until(() => view(id)?.finished == 1, what: 'the file');
    expect(File('${folder.path}/notes.txt').readAsBytesSync(), content);

    final queued = container.read(sftpTransfersProvider.notifier).findById('zmodem:$id:1:0');
    expect(queued, isNotNull);
    expect(queued!.status, TransferStatus.completed);
    expect(queued.retryable, isFalse);
    expect(queued.transferredBytes, content.length);

    h.prints(const ZmodemHeader(Zm.zfin).hex());
    await until(() => _headersIn(h.sent).any((x) => x.type == Zm.zfin), what: 'our ZFIN');
    h.prints(latin1.encode('OOuser@box:~\$ '));
    await until(() => view(id)?.stage == ZmodemStage.ended, what: 'the end');
    expect(view(id)!.end, ZmodemEnd.done);
    expect(view(id)!.finished, 1);
    await until(() => screen(id).contains('user@box:~\$ sz notes.txt') && screen(id).trimRight().endsWith('user@box:~\$'),
        what: 'the prompt');
    expect(screen(id), isNot(contains('B0000')));
    expect(screen(id), isNot(contains('OO')));

    // The terminal is the host's again.
    h.sent.clear();
    term(id).textInput('ls');
    await until(() => utf8.decode(h.sent) == 'ls', what: 'what is typed after');
  });

  test('Ctrl+C typed in the middle stops it: the abort sequence, the part file goes, the queue row is cancelled',
      () async {
    final id = await open();
    final h = host(id);
    h.prints(_szStart);
    await until(() => view(id)?.stage == ZmodemStage.asking, what: 'the question');
    notifier().zmodemOf(id)!.acceptDownload(folder.path);
    await until(() => h.sent.isNotEmpty, what: 'the ZRINIT');
    h.prints([..._bin32(Zm.zfile), ..._sub32([...'big.bin'.codeUnits, 0, ...'100000'.codeUnits, 0], Zm.zcrcw)]);
    await until(() => _headersIn(h.sent).any((x) => x.type == Zm.zrpos), what: 'the ZRPOS');
    h.prints([..._bin32(Zm.zdata, 0), ..._sub32(List.filled(1024, 7), Zm.zcrcg)]);
    await until(() => (view(id)?.done ?? 0) > 0 || folder.listSync().isNotEmpty, what: 'the first bytes');
    h.sent.clear();
    term(id).textInput('\x03');
    await until(() => view(id)?.end == ZmodemEnd.cancelled, what: 'the stop');
    expect(_hasAbort(h.sent), isTrue);
    await until(() => folder.listSync().isEmpty, what: 'the part file to go');
    expect(container.read(sftpTransfersProvider.notifier).findById('zmodem:$id:1:0')!.status, TransferStatus.cancelled);
    // What sz still sends, then the shell: shown once it is quiet.
    h.prints([...List.filled(10, Zm.can), ...List.filled(10, Zm.bs), ...latin1.encode('\r\nuser@box:~\$ ')]);
    await until(() => screen(id).trimRight().endsWith('user@box:~\$'), what: 'the prompt');
  });

  test('locked: refused at once with the abort sequence, nothing asked', () async {
    final id = await open();
    final h = host(id);
    lock.set(true);
    h.prints(_szStart);
    await until(() => view(id)?.end == ZmodemEnd.locked, what: 'the refusal');
    expect(_hasAbort(h.sent), isTrue);
  });

  test('the connection drops in the middle: ended as lost, with its code', () async {
    final id = await open();
    final h = host(id);
    h.prints(_szStart);
    await until(() => view(id)?.stage == ZmodemStage.asking, what: 'the question');
    notifier().zmodemOf(id)!.acceptDownload(folder.path);
    await until(() => h.sent.isNotEmpty, what: 'the ZRINIT');
    h.prints([..._bin32(Zm.zfile), ..._sub32([...'big.bin'.codeUnits, 0, ...'100000'.codeUnits, 0], Zm.zcrcw)]);
    await until(() => _headersIn(h.sent).any((x) => x.type == Zm.zrpos), what: 'the ZRPOS');
    h.drops();
    await until(() => view(id)?.end == ZmodemEnd.connectionLost, what: 'the end');
    final text = zmodemStripText(AppLocalizationsEn(), view(id)!, phone: false);
    expect(text, contains('ZS-1025'));
    await until(() => folder.listSync().isEmpty, what: 'the part file to go');
  });

  test('the setting off: nothing is looked for, the header shows as text', () async {
    await container.read(settingsUpdaterProvider).setZmodemDetect(false);
    final id = await open();
    final h = host(id);
    h.prints(_szStart);
    await until(() => screen(id).contains('B00000000000000'), what: 'the header as text');
    expect(view(id), isNull);
    expect(notifier().zmodemOf(id)!.active, isFalse);
  });

  test('rz: the chosen file goes, the strip says how many went', () async {
    final id = await open();
    final h = host(id);
    h.prints(latin1.encode('rz waiting to receive.**\x18B0100000023be50\r\x8a\x11'));
    await until(() => view(id)?.stage == ZmodemStage.asking, what: 'the question');
    expect(view(id)!.direction, ZmodemDirection.upload);
    final file = File('${folder.path}/up.txt')..writeAsStringSync('to the host');
    notifier().zmodemOf(id)!.acceptUpload([await ZmodemPathSourceForTest.open(file.path)]);
    await until(() => _headersIn(h.sent).any((x) => x.type == Zm.zfile), what: 'the ZFILE');
    h.sent.clear();
    h.prints(ZmodemHeader.at(Zm.zrpos, 0).hex());
    await until(() => _headersIn(h.sent).any((x) => x.type == Zm.zeof), what: 'the ZEOF');
    final data = <int>[];
    ZmodemReader((e) {
      if (e is ZmodemDataEvent) data.addAll(e.data);
    }).feed(Uint8List.fromList(h.sent));
    expect(utf8.decode(data), 'to the host');
    h.sent.clear();
    h.prints(const ZmodemHeader(Zm.zrinit, 0, 0, 0, 0x23).hex());
    await until(() => _headersIn(h.sent).any((x) => x.type == Zm.zfin), what: 'our ZFIN');
    h.prints(const ZmodemHeader(Zm.zfin).hex());
    await until(() => view(id)?.end == ZmodemEnd.done, what: 'the end');
    expect(zmodemStripText(AppLocalizationsEn(), view(id)!, phone: false), 'Sent 1 file to the host');
  });

  test('recording mode masks the strip as SFTP masks its own: the folder, and an address in a name', () {
    const running = ZmodemView(
        direction: ZmodemDirection.download,
        stage: ZmodemStage.running,
        fileName: 'backup-10.50.0.21.tar',
        fileNumber: 1,
        done: 10,
        length: 100);
    const done = ZmodemView(
        direction: ZmodemDirection.download,
        stage: ZmodemStage.ended,
        end: ZmodemEnd.done,
        finished: 2,
        folder: '/home/alex/Downloads');
    final before = Redactor.instance.enabled;
    addTearDown(() => Redactor.instance.enabled = before);
    Redactor.instance.enabled = false;
    expect(zmodemStripText(AppLocalizationsEn(), running, phone: false), contains('10.50.0.21'));
    expect(zmodemStripText(AppLocalizationsEn(), done, phone: false), 'Received 2 files in /home/alex/Downloads');
    Redactor.instance.enabled = true;
    expect(zmodemStripText(AppLocalizationsEn(), running, phone: false), isNot(contains('10.50.0.21')));
    expect(zmodemStripText(AppLocalizationsEn(), done, phone: false), isNot(contains('alex')));
  });
}

/// A file of this device as the strip hands it over.
abstract final class ZmodemPathSourceForTest {
  static Future<ZmodemSource> open(String path) async {
    final f = File(path);
    final bytes = await f.readAsBytes();
    return _Src(f.uri.pathSegments.last, bytes);
  }
}

class _Src implements ZmodemSource {
  _Src(this.name, this.bytes);
  @override
  final String name;
  final Uint8List bytes;
  @override
  int get length => bytes.length;
  @override
  DateTime? get modified => null;
  @override
  Future<Uint8List> read(int offset, int count) async => Uint8List.sublistView(bytes, offset, offset + count);
  @override
  Future<void> close() async {}
}
