import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:zestssh/features/scripting/script_host.dart';
import 'package:zestssh/features/scripting/ssh_script_host.dart';
import 'package:zestssh/services/ssh_service.dart';

/// A shell a test drives (5.0 scripting, step 2's tests): what it "prints" is pushed by the test;
/// what the host types is kept. With [echo] it prints back what is typed, as a shell at its prompt
/// does, except while [hidden] (a password prompt, which echoes nothing). [onLine] answers each
/// line typed (its Enter, a carriage return, as the host types one).
class ScriptedShell implements ShellService {
  ScriptedShell({this.echo = true});

  final _out = StreamController<Uint8List>();
  final _state = StreamController<bool>.broadcast();
  final typed = <String>[];
  bool echo;
  bool hidden = false;
  void Function(ScriptedShell shell, String line)? onLine;
  var disconnected = false;
  var _line = '';

  void print(String text) {
    if (!_out.isClosed) _out.add(Uint8List.fromList(utf8.encode(text)));
  }

  /// Something listens to what it prints.
  bool get listened => _out.hasListener;

  @override
  Future<void> connect() async {}

  @override
  Future<void> disconnect() async {
    disconnected = true;
    if (!_out.isClosed) await _out.close();
  }

  @override
  Stream<Uint8List> get stdout => _out.stream;

  @override
  Stream<Uint8List> get stderr => const Stream.empty();

  @override
  void write(Uint8List data) {
    final text = utf8.decode(data);
    typed.add(text);
    for (final c in text.split('')) {
      if (c == '\r') {
        final line = _line;
        _line = '';
        final wasHidden = hidden;
        if (echo && !wasHidden) {
          print('\r\n');
        } else if (wasHidden) {
          // A password prompt ends its line when Enter is pressed, and shows nothing of what was typed.
          print('\r\n');
        }
        onLine?.call(this, line);
      } else {
        _line += c;
        if (echo && !hidden) print(c);
      }
    }
  }

  @override
  void resize(int width, int height) {}

  @override
  bool get isConnected => !disconnected;

  @override
  Stream<bool> get connectionState => _state.stream;

  @override
  bool get exitedCleanly => false;

  @override
  bool get isEncryptedSsh => true;
}

/// What a POSIX shell prints for a line run typed (session.run's marker in it): [output], then
/// the marker with [code], then the prompt. The line itself is echoed by [ScriptedShell].
void answerRun(ScriptedShell shell, String line, {String output = '', int code = 0}) {
  final nonce = RegExp(r"' ([a-z0-9]+) ").firstMatch(line)?.group(1);
  if (nonce == null) return;
  shell.print(output);
  shell.print('\r\n#$nonce $code\r\n$kPrompt');
}

/// The prompt of [ScriptedShell]'s pretend host.
const kPrompt = 'deploy@web-01:~\$ ';

/// A connector that gives the shells [make] makes, and keeps them.
class TestConnector implements ScriptConnector {
  TestConnector(this.make);

  final Future<ShellService> Function(ScriptHostInfo host) make;
  final shells = <ShellService>[];
  var asked = 0;

  /// Told of a shell once the run listens to it.
  void Function(ShellService shell)? onListen;

  @override
  Future<ShellService> connect(ScriptHostInfo host, {bool Function()? ended, void Function(ShellService shell)? listen}) async {
    asked++;
    final s = await make(host);
    shells.add(s);
    if (onListen != null) {
      listen?.call(s);
      onListen!(s);
    }
    return s;
  }
}

/// A host list of [hosts].
class TestHosts implements ScriptHostDirectory {
  TestHosts(this.hosts);

  final List<ScriptHostInfo> hosts;

  @override
  Future<List<ScriptHostInfo>> list() async => hosts;
}

/// A made-up host of the demo fleet.
const kWeb = ScriptHostInfo(id: 'h1', name: 'web-01', address: '192.168.10.11', port: 22, protocol: 'ssh', user: 'deploy');
