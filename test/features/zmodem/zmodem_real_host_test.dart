import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zest_ssh_core/dartssh2.dart';
import 'package:zestssh/features/zmodem/zmodem_files.dart';
import 'package:zestssh/features/zmodem/zmodem_gate.dart';
import 'package:zestssh/features/zmodem/zmodem_protocol.dart';
import 'package:zestssh/features/zmodem/zmodem_session.dart';
import 'package:zestssh/services/ssh_service.dart';

/// ZMODEM (5.0) against a REAL OpenSSH server's shell and the real lrzsz (the
/// WSL test sshd on 127.0.0.1:2299, with `sz` and `rz` installed; the test
/// skips itself when either is missing; ZESTSSH_TEST_SSHD_HOST / _PORT /
/// _USER / _DIR say where it is). The terminal's output goes through the
/// gate as in the app: files come with sz and go with rz, whole (their
/// SHA-256 on both sides), nothing of the binary frames reaches the screen,
/// the shell's prompt does once it is over, and Cancel ends the host's sz
/// at once.
void main() {
  final env = Platform.environment;
  final host = env['ZESTSSH_TEST_SSHD_HOST'] ?? '127.0.0.1';
  final port = int.tryParse(env['ZESTSSH_TEST_SSHD_PORT'] ?? '') ?? 2299;
  final user = env['ZESTSSH_TEST_SSHD_USER'] ?? env['USERNAME'] ?? env['USER'] ?? '';
  final dir = env['ZESTSSH_TEST_SSHD_DIR'] ?? '//wsl.localhost/Ubuntu/home/$user/zestssh-sshd-test';
  late bool up;
  SSHKeyPair? key;

  setUpAll(() async {
    try {
      final s = await Socket.connect(host, port, timeout: const Duration(seconds: 2));
      s.destroy();
      final file = File('$dir/client_ed25519');
      up = file.existsSync();
      if (up) key = SSHKeyPair.fromPem(file.readAsStringSync()).single;
    } catch (_) {
      up = false;
    }
  });

  Future<_Term?> open() async {
    final ssh = SshService(host: host, port: port, username: user, keyPairs: [key!], onHostKeyVerify: (_, _, _) async => true);
    final term = _Term(ssh);
    await ssh.connect();
    addTearDown(term.close);
    // A shell that prints a marker once it is ready, and has lrzsz.
    term.type('export PS1="ZPROMPT> "; command -v sz rz >/dev/null && echo LRZ-\$((6*7)) || echo LRZ-\$((6*6))\n');
    final said = await term.waitFor(RegExp(r'LRZ-(42|36)'));
    if (said == null || said.contains('LRZ-36')) return null;
    return term;
  }

  test('sz on the host: the files come whole, and the screen shows no frame', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final term = await open();
    if (term == null) return markTestSkipped('no lrzsz on the test host');
    final local = await Directory.systemTemp.createTemp('zm-down-');
    addTearDown(() => local.delete(recursive: true));
    term.delegate.folder = local.path;
    // Two files: one of random bytes (every byte value, escapes and all), one empty.
    term.type('rm -rf ~/zm-t && mkdir -p ~/zm-t && cd ~/zm-t && head -c 700000 /dev/urandom > a.bin && : > empty.txt && '
        'sha256sum a.bin && echo SUMS-\$((1+1))\n');
    final sums = await term.waitFor(RegExp(r'SUMS-2'));
    expect(sums, isNotNull);
    final remoteSum = RegExp(r'([0-9a-f]{64})\s+a\.bin').firstMatch(term.text)!.group(1);
    term.clear();
    term.type('sz a.bin empty.txt; echo SZ-EXIT=\$?\n');
    final exit = await term.waitFor(RegExp(r'SZ-EXIT=\d+'), timeout: const Duration(seconds: 60));
    expect(exit, contains('SZ-EXIT=0'), reason: term.text);
    expect(term.delegate.ends, [ZmodemEnd.done]);
    final got = File('${local.path}/a.bin');
    expect(sha256.convert(await got.readAsBytes()).toString(), remoteSum);
    expect(File('${local.path}/empty.txt').lengthSync(), 0);
    expect(local.listSync().where((e) => e.path.endsWith('.zestpart')), isEmpty);
    // Nothing of the frames was drawn: no ZDLE, no hex header.
    expect(term.shown.contains(Zm.zdle), isFalse);
    expect(term.text, isNot(contains('B00000000000000')));
    expect(term.text, contains('ZPROMPT>'));
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('sz again into the same folder: the file is kept, the new one is "name (1)"', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final term = await open();
    if (term == null) return markTestSkipped('no lrzsz on the test host');
    final local = await Directory.systemTemp.createTemp('zm-again-');
    addTearDown(() => local.delete(recursive: true));
    File('${local.path}/note.txt').writeAsStringSync('mine');
    term.delegate.folder = local.path;
    term.type('mkdir -p ~/zm-t && cd ~/zm-t && printf "from the host" > note.txt && sz note.txt; echo SZ-EXIT=\$?\n');
    final exit = await term.waitFor(RegExp(r'SZ-EXIT=\d+'), timeout: const Duration(seconds: 60));
    expect(exit, contains('SZ-EXIT=0'), reason: term.text);
    expect(File('${local.path}/note.txt').readAsStringSync(), 'mine');
    expect(File('${local.path}/note (1).txt').readAsStringSync(), 'from the host');
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('rz on the host: the files go whole', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final term = await open();
    if (term == null) return markTestSkipped('no lrzsz on the test host');
    final local = await Directory.systemTemp.createTemp('zm-up-');
    addTearDown(() => local.delete(recursive: true));
    final rnd = Random(7);
    final big = Uint8List.fromList(List.generate(900000, (_) => rnd.nextInt(256)));
    // Every byte that is escaped, in a row.
    final edge = Uint8List.fromList([for (var r = 0; r < 300; r++) ...[0x18, 0x10, 0x90, 0x11, 0x91, 0x13, 0x93, 0x40, 0x0d, 0x8d, 0x7f, 0xff, 0x2a, 0x2a]]);
    File('${local.path}/big.bin').writeAsBytesSync(big);
    File('${local.path}/edge.bin').writeAsBytesSync(edge);
    term.delegate.uploads = [
      await ZmodemPathSource.open('big.bin', '${local.path}/big.bin'),
      await ZmodemPathSource.open('edge.bin', '${local.path}/edge.bin'),
    ];
    term.type('rm -rf ~/zm-up && mkdir -p ~/zm-up && cd ~/zm-up && rz; echo RZ-EXIT=\$?\n');
    final exit = await term.waitFor(RegExp(r'RZ-EXIT=\d+'), timeout: const Duration(seconds: 60));
    expect(exit, contains('RZ-EXIT=0'), reason: term.text);
    expect(term.delegate.ends, [ZmodemEnd.done]);
    term.clear();
    term.type('sha256sum big.bin edge.bin; echo SUMS-\$((1+1))\n');
    await term.waitFor(RegExp(r'SUMS-2'));
    expect(term.text, contains('${sha256.convert(big)}  big.bin'));
    expect(term.text, contains('${sha256.convert(edge)}  edge.bin'));
    expect(term.shown.contains(Zm.zdle), isFalse);
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('Cancel in the middle of an sz: the host ends it, nothing is kept, the prompt is back', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final term = await open();
    if (term == null) return markTestSkipped('no lrzsz on the test host');
    final local = await Directory.systemTemp.createTemp('zm-cancel-');
    addTearDown(() => local.delete(recursive: true));
    term.delegate.folder = local.path;
    term.delegate.cancelAfter = 200000;
    term.type('mkdir -p ~/zm-t && cd ~/zm-t && head -c 30000000 /dev/urandom > huge.bin && sz huge.bin; echo SZ-EXIT=\$?\n');
    final exit = await term.waitFor(RegExp(r'SZ-EXIT=\d+'), timeout: const Duration(seconds: 60));
    expect(exit, allOf(isNotNull, isNot(contains('SZ-EXIT=0'))), reason: term.text);
    expect(term.delegate.ends, [ZmodemEnd.cancelled]);
    // Typed afterwards: the line is the shell's again.
    term.clear();
    term.type('echo AFTER-\$((40+2))\n');
    expect(await term.waitFor(RegExp(r'AFTER-42')), isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(local.listSync(), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('Declining an rz: the host ends it at once and the prompt is back', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final term = await open();
    if (term == null) return markTestSkipped('no lrzsz on the test host');
    term.delegate.decline = true;
    term.type('cd /tmp && rz; echo RZ-EXIT=\$?\n');
    final exit = await term.waitFor(RegExp(r'RZ-EXIT=\d+'), timeout: const Duration(seconds: 30));
    expect(exit, allOf(isNotNull, isNot(contains('RZ-EXIT=0'))), reason: term.text);
    expect(term.delegate.ends, [ZmodemEnd.declined]);
    term.clear();
    term.type('echo AFTER-\$((40+2))\n');
    expect(await term.waitFor(RegExp(r'AFTER-42')), isNotNull);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('The connection ends in the middle of an sz: it ends as lost, and nothing is kept', () async {
    if (!up) return markTestSkipped('no test sshd at $host:$port');
    final term = await open();
    if (term == null) return markTestSkipped('no lrzsz on the test host');
    final local = await Directory.systemTemp.createTemp('zm-lost-');
    addTearDown(() => local.delete(recursive: true));
    term.delegate.folder = local.path;
    term.delegate.onBytes = (n) {
      if (n > 300000) unawaited(term.ssh.disconnect());
    };
    term.type('mkdir -p ~/zm-t && cd ~/zm-t && head -c 30000000 /dev/urandom > huge.bin && sz huge.bin\n');
    for (var i = 0; i < 100 && term.delegate.ends.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(term.delegate.ends, [ZmodemEnd.connectionLost]);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(local.listSync(), isEmpty);
  }, timeout: const Timeout(Duration(seconds: 120)));
}

/// A terminal as the app wires one: the shell's output through the gate,
/// what passes it gathered as the screen would get it.
class _Term {
  _Term(this.ssh) {
    gate = ZmodemGate(
      passthrough: (b) {
        shown.addAll(b);
        _changed();
      },
      enabled: () => true,
      onStart: (direction) {
        late ZmodemSession s;
        s = ZmodemSession(
          direction: direction,
          write: (b) => ssh.write(b),
          delegate: delegate..session = (() => s),
          onOver: (text) => gate.released(s, text),
        );
        return s;
      },
    );
    _sub = ssh.stdout.listen(gate.addBytes, onDone: gate.connectionEnded);
    // (As the app does: a connection that drops says so here.)
    _state = ssh.connectionState.listen((on) {
      if (!on) gate.connectionEnded();
    });
  }

  late final StreamSubscription<bool> _state;

  final SshService ssh;
  late final ZmodemGate gate;
  late final StreamSubscription<Uint8List> _sub;
  final delegate = _Delegate();
  final shown = <int>[];
  final _waiters = <void Function()>[];

  String get text => utf8.decode(shown, allowMalformed: true);

  void clear() => shown.clear();

  void type(String s) => ssh.write(Uint8List.fromList(utf8.encode(s)));

  void _changed() {
    for (final w in List.of(_waiters)) {
      w();
    }
  }

  Future<String?> waitFor(RegExp what, {Duration timeout = const Duration(seconds: 20)}) async {
    final done = Completer<String?>();
    void check() {
      final m = what.firstMatch(text);
      if (m != null && !done.isCompleted) done.complete(m.group(0));
    }

    _waiters.add(check);
    check();
    final timer = Timer(timeout, () {
      if (!done.isCompleted) done.complete(null);
    });
    final r = await done.future;
    timer.cancel();
    _waiters.remove(check);
    return r;
  }

  Future<void> close() async {
    await _sub.cancel();
    await _state.cancel();
    gate.dispose();
    await ssh.disconnect();
  }
}

class _Delegate implements ZmodemDelegate {
  String? folder;
  List<ZmodemSource>? uploads;
  bool decline = false;
  int? cancelAfter;
  void Function(int n)? onBytes;
  late ZmodemSession Function() session;
  final ends = <ZmodemEnd>[];

  @override
  Future<ZmodemAnswer> downloadAsked() async => decline ? ZmodemAnswer.decline : ZmodemAnswer.accept;

  @override
  Future<({ZmodemAnswer answer, List<ZmodemSource>? files})> uploadAsked() async =>
      decline ? (answer: ZmodemAnswer.decline, files: null) : (answer: ZmodemAnswer.accept, files: uploads);

  @override
  Future<ZmodemSink?> offered(ZmodemFileOffer offer) async {
    final name = zmodemSaveName(offer.name).name;
    if (name == null) return null;
    return ZmodemFileSink.open(folder!, name, allowed: (_) => true);
  }

  @override
  void fileStarted(int index, String name, int? length) {}

  @override
  void fileProgress(int done) {
    onBytes?.call(done);
    final at = cancelAfter;
    if (at != null && done > at) {
      cancelAfter = null;
      session().cancel();
    }
  }

  @override
  void fileFinished({bool skippedByHost = false}) {}

  @override
  void ended(ZmodemEnd end, {String? detail}) => ends.add(end);
}
