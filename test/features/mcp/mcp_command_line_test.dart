// An AI app's run_command is typed into a session's terminal, after whatever its command line
// holds, and run with it at its Enter. So it is asked about and typed only onto a line that holds
// nothing: text the person typed and did not enter, a key whose effect only the shell knows (Tab,
// an arrow), or a full-screen program (an editor, a pager) refuses it, with nothing asked; and
// anything typed while the person was asked refuses it after their Allow, with nothing typed.
//
// The sessions are the app's own, started the way the app does it, over a shell the test plays:
// the person's keys go through the terminal as typed keys do. Names and addresses are made up.

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xterm/xterm.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/broadcast/typed_line.dart';
import 'package:zestssh/features/mcp/mcp_protocol.dart';
import 'package:zestssh/features/mcp/mcp_requests.dart';
import 'package:zestssh/features/mcp/mcp_service.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';
import 'package:zestssh/providers/auth_providers.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/providers/network_providers.dart';
import 'package:zestssh/providers/purchase_providers.dart';
import 'package:zestssh/providers/security_providers.dart';
import 'package:zestssh/providers/terminal_providers.dart';
import 'package:zestssh/providers/work_tabs_provider.dart';
import 'package:zestssh/services/session_transcript_service.dart';
import 'package:zestssh/services/ssh_service.dart';

import '../sharing/share_fakes.dart' show until;
import 'mcp_test_support.dart';

class _Pro extends StateNotifier<bool> implements ProStatusNotifier {
  _Pro() : super(true);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// No networks are set up here: a host is reached as it is saved.
class _AsSaved implements ConnectionResolver {
  @override
  Future<ResolvedConnection> resolve(String hostId) async => throw StateError('no networks here');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The shell of a session the test plays: what it is sent is kept, and it shows what is typed,
/// as a shell at its prompt does.
class _Host extends ShellService {
  final sent = <int>[];
  final _out = StreamController<Uint8List>.broadcast();
  final _state = StreamController<bool>.broadcast();
  bool _connected = false;

  String get got => utf8.decode(sent, allowMalformed: true);

  /// The host prints [text].
  void prints(String text) => _out.add(Uint8List.fromList(utf8.encode(text)));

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
  void write(Uint8List data) {
    sent.addAll(data);
    _out.add(Uint8List.fromList([
      for (final b in data)
        if (b == 0x0d) ...[0x0d, 0x0a] else b,
    ]));
  }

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

final _toolsProvider = Provider<McpTools>(McpTools.new);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late ProviderContainer container;
  late AppDatabase db;
  late McpTools tools;
  final asked = <McpRequest>[];
  // What happens as a question comes up; Allow where none is set.
  void Function(McpRequest request)? onAsk;
  const caller = McpCaller(label: 'Claude Code', tokenId: kTokenA);

  setUp(() async {
    asked.clear();
    onAsk = null;
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(const {
      'mcp_host_scopes': '{"token:$kTokenA":{"kind":"all"}}',
    });
    final prefs = await SharedPreferences.getInstance();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      currentUserProvider.overrideWithValue(const UserProfile(uid: 'uid-me', email: 'me@example.com')),
      sharedPreferencesProvider.overrideWithValue(prefs),
      isProProvider.overrideWith((ref) => _Pro()),
      connectionResolverProvider.overrideWithValue(_AsSaved()),
    ]);
    container.read(databaseSessionProvider.notifier).seed(db);
    container.read(workTabsProvider);
    final at = DateTime(2026, 11, 23);
    await db.into(db.connections).insert(ConnectionsCompanion.insert(
          id: 'h1',
          label: 'web-01',
          host: '127.0.0.1',
          port: const Value(22),
          protocol: const Value('ssh'),
          createdAt: at,
          updatedAt: at,
        ));
    container.read(activeSessionsProvider.notifier).debugShellFor = (_) => _Host();
    container.listen<McpRequest?>(mcpRequestProvider, (_, request) {
      if (request == null) return;
      asked.add(request);
      if (onAsk != null) return onAsk!(request);
      request.reply(true);
    });
    container.read(isAppLockedProvider.notifier).state = false;
    tools = container.read(_toolsProvider);
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 40));
    SessionTranscriptService.forgetAll();
    container.dispose();
    await db.close();
  });

  Map<String, SessionState> sessions() => container.read(activeSessionsProvider);
  ActiveSessionsNotifier notifier() => container.read(activeSessionsProvider.notifier);
  Terminal term(String id) => sessions()[id]!.session!.terminal;
  _Host host(String id) => sessions()[id]!.session!.shell as _Host;
  McpTool tool(String name) => tools.all().singleWhere((t) => t.name == name);
  Future<McpToolResult> run(String id, String command) =>
      tool('run_command').run({'session_id': id, 'command': command, 'wait_seconds': 0}, caller);

  Future<String> open() async {
    final connection = (await db.connectionsDao.getById('h1'))!;
    final id = notifier().startSession(connection)!;
    await until(() => sessions()[id]?.status == SessionStatus.connected, what: 'the session');
    host(id).prints('deploy@web-01:~\$ ');
    await until(() => notifier().cursorLine(id)?.trimRight().endsWith('\$') ?? false, what: 'the prompt');
    return id;
  }

  test('text the person typed and did not enter: refused unasked, nothing typed; once the line is clear, '
      'the command alone is', () async {
    final id = await open();
    term(id).textInput('echo PREFIX; ');
    expect(host(id).got, 'echo PREFIX; ');

    final busy = await run(id, 'uptime');
    expect(busy.isError, isTrue);
    expect(busy.text, contains('command line holds something typed'));
    expect(busy.text, isNot(contains('PREFIX')), reason: 'what the line holds is not given to the app');
    expect(asked, isEmpty, reason: 'nothing is asked about a command that would run with other text');
    expect(host(id).got, 'echo PREFIX; ', reason: 'nothing more typed');

    // The person clears the line (Ctrl+C): the command is asked about and typed on its own line.
    term(id).textInput('\x03');
    host(id).sent.clear();
    final ran = await run(id, 'uptime');
    expect(ran.isError, isFalse, reason: ran.text);
    expect(asked, hasLength(1));
    expect(host(id).got, 'uptime\r');
  });

  test('a key whose effect only the shell knows (Tab) is refused too; Enter ends the line', () async {
    final id = await open();
    term(id).textInput('ech');
    term(id).keyInput(TerminalKey.tab);
    expect((await run(id, 'uptime')).isError, isTrue);
    expect(asked, isEmpty);
    term(id).keyInput(TerminalKey.enter);
    expect((await run(id, 'uptime')).isError, isFalse);
    expect(asked, hasLength(1));
  });

  test('a snippet the app sent without its Enter counts as text on the line', () async {
    final id = await open();
    notifier().sendInput(id, Uint8List.fromList(utf8.encode('echo PREFIX; ')));
    final busy = await run(id, 'uptime');
    expect(busy.isError, isTrue);
    expect(asked, isEmpty);
    expect(host(id).got, 'echo PREFIX; ');
  });

  test('typed while the person was asked: their Allow types nothing (text left on the line, or a line entered)',
      () async {
    final id = await open();
    onAsk = (request) {
      term(id).textInput('echo PREFIX; ');
      request.reply(true);
    };
    final left = await run(id, 'uptime');
    expect(left.isError, isTrue);
    expect(asked, hasLength(1));
    expect(host(id).got, 'echo PREFIX; ', reason: 'the command was not typed after it');

    term(id).textInput('\x03');
    host(id).sent.clear();
    // A whole line typed and entered while the question was up: the line is clear again, but it
    // may not be the one the person allowed the command onto (a program may have started).
    onAsk = (request) {
      term(id).textInput('python3');
      term(id).keyInput(TerminalKey.enter);
      request.reply(true);
    };
    final entered = await run(id, 'uptime');
    expect(entered.isError, isTrue);
    expect(entered.text, contains('typed into the session while the person was asked'));
    expect(host(id).got, 'python3\r');
  });

  test('a full-screen program (the alternate screen): refused unasked; its keys do not stay on the line',
      () async {
    final id = await open();
    host(id).prints('\x1b[?1049h');
    await until(() => term(id).isUsingAltBuffer, what: 'the alternate screen');
    final r = await run(id, 'uptime');
    expect(r.isError, isTrue);
    expect(r.text, contains('full-screen program'));
    expect(asked, isEmpty);
    // Keys for the program (less's space and q) are its own, not the shell's line.
    term(id).textInput(' q');
    host(id).prints('\x1b[?1049l');
    await until(() => !term(id).isUsingAltBuffer, what: 'the main screen');
    host(id).sent.clear();
    final after = await run(id, 'uptime');
    expect(after.isError, isFalse, reason: after.text);
    expect(host(id).got, 'uptime\r');
  });

  test('ShellLine: what is typed, entered, passed over, and keys a full-screen program takes', () {
    final line = ShellLine();
    expect(line.clear, isTrue);
    final first = line.stamp;
    line.feed('ls -la');
    expect(line.clear, isFalse);
    expect(line.stamp, isNot(first));
    line.feed('\r');
    expect(line.clear, isTrue);
    line.passOver();
    expect(line.clear, isFalse, reason: 'a saved password typed: only the shell knows the line');
    line.feed('\r');
    line.feed('vim notes', toProgram: true);
    expect(line.clear, isTrue);
    expect(ShellLine().stamp, isNot(line.stamp), reason: 'a new line (a session connected again) has its own');
  });
}
