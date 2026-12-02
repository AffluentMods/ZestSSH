import 'package:zestssh/features/hosts/local_program.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/utils/host_address.dart';

/// What an imported proxy setting becomes (5.0): a proxy of the host's own
/// ([proxy]), a jump host ([jumpHost], an OpenSSH `ProxyJump`-style value:
/// `ssh -W %h:%p bastion` is a jump host and is linked as one), or nothing
/// the app can run, kept as a line of the host's note ([noteLine]) so that
/// nothing is lost without a word.
typedef ImportedProxy = ({ProxySetting? proxy, String? jumpHost, String? noteLine});

const ImportedProxy _nothing = (proxy: null, jumpHost: null, noteLine: null);

/// An OpenSSH `ProxyCommand` as the app takes it. Common forms of a proxy
/// (`nc -X connect -x proxy:3128 %h %p`, `nc -X 5 -x ...`, `ncat --proxy
/// ... --proxy-type ...`, `connect -H/-S ...`) become an HTTP or a SOCKS5
/// proxy, which every device can use; `ssh -W %h:%p bastion` becomes a jump
/// host; anything else that runs without a shell becomes a proxy command
/// (computers only); what needs a shell, or OpenSSH tokens the app does not
/// fill (%n, %C, %d...), is kept in the note.
ImportedProxy proxyFromOpenSsh(String? raw) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty || value.toLowerCase() == 'none') return _nothing;
  if (value.length > ProxySetting.maxCommand || value.codeUnits.any((c) => c < 0x20 || c == 0x7f)) {
    return (proxy: null, jumpHost: null, noteLine: null);
  }
  var argv = LocalProgram.splitArguments(value);
  if (argv.isNotEmpty && argv.first == 'exec') argv = argv.sublist(1);
  if (argv.isEmpty) return _nothing;
  final program = _baseName(argv.first);

  final network = _networkProxyOf(program, argv);
  if (network != null) return (proxy: network, jumpHost: null, noteLine: null);

  final jump = program == 'ssh' ? _sshJumpOf(argv) : null;
  if (jump != null) return (proxy: null, jumpHost: jump, noteLine: null);

  final command = value.startsWith('exec ') ? value.substring(5).trim() : value;
  if (ProxyCommandLine.problemOf(command) == null) {
    return (proxy: ProxySetting(kind: ProxyKind.command, command: command.trim()), jumpHost: null, noteLine: null);
  }
  return (proxy: null, jumpHost: null, noteLine: 'ProxyCommand: $value');
}

String _baseName(String path) {
  final cut = path.replaceAll(r'\', '/').split('/').last.toLowerCase();
  return cut.endsWith('.exe') ? cut.substring(0, cut.length - 4) : cut;
}

/// `host:port` as a proxy's address, or null.
({String host, int port})? _hostPort(String text) {
  final split = splitHostPort(text);
  if (split == null || split.port == null) {
    return ProxySetting.proxyHostProblem(text) == null ? (host: text, port: 0) : null;
  }
  if (ProxySetting.proxyHostProblem(split.host) != null) return null;
  return (host: split.host, port: split.port!);
}

/// Whether [argv] ends by connecting to the host itself: `%h %p`.
bool _endsAtHost(List<String> argv) => argv.length >= 2 && argv[argv.length - 2] == '%h' && argv.last == '%p';

ProxySetting? _networkProxyOf(String program, List<String> argv) {
  if (!_endsAtHost(argv)) return null;
  String? valueAfter(String flag) {
    final i = argv.indexOf(flag);
    return i >= 0 && i + 1 < argv.length ? argv[i + 1] : null;
  }

  ProxySetting? make(ProxyKind kind, String? address) {
    if (address == null) return null;
    final at = _hostPort(address);
    if (at == null) return null;
    return ProxySetting(kind: kind, host: at.host, port: at.port);
  }

  switch (program) {
    case 'nc' || 'netcat' || 'nc.openbsd':
      final kind = switch (valueAfter('-X')) {
        'connect' => ProxyKind.http,
        '5' => ProxyKind.socks5,
        // nc's default with -x is SOCKS5.
        null => argv.contains('-x') ? ProxyKind.socks5 : null,
        _ => null,
      };
      return kind == null ? null : make(kind, valueAfter('-x'));
    case 'ncat':
      final kind = switch (valueAfter('--proxy-type')) {
        'http' => ProxyKind.http,
        'socks5' => ProxyKind.socks5,
        // ncat's default proxy type is HTTP.
        null => ProxyKind.http,
        _ => null,
      };
      return kind == null ? null : make(kind, valueAfter('--proxy'));
    case 'connect' || 'connect-proxy':
      if (argv.contains('-H')) return make(ProxyKind.http, valueAfter('-H'));
      if (argv.contains('-S')) return make(ProxyKind.socks5, valueAfter('-S'));
      return null;
  }
  return null;
}

/// The options of ssh that take a value.
const _sshOptionsWithValue = {'-b', '-c', '-D', '-E', '-e', '-F', '-I', '-i', '-J', '-L', '-l', '-m', '-O', '-o', '-p', '-Q', '-R', '-S', '-W', '-w'};

/// `ssh [options] -W %h:%p bastion` as a jump host's `user@host:port`, or null.
String? _sshJumpOf(List<String> argv) {
  final w = argv.indexOf('-W');
  if (w < 0 || w + 1 >= argv.length || (argv[w + 1] != '%h:%p' && argv[w + 1] != '[%h]:%p')) return null;
  String? user;
  int? port;
  String? host;
  for (var i = 1; i < argv.length; i++) {
    final a = argv[i];
    if (_sshOptionsWithValue.contains(a)) {
      if (i + 1 >= argv.length) return null;
      final v = argv[i + 1];
      if (a == '-l') user = v;
      if (a == '-p') port = int.tryParse(v);
      // A second jump inside, or another config file: more than one host can stand for.
      if (a == '-J' || a == '-F' || a == '-o') return null;
      i++;
    } else if (a.startsWith('-')) {
      continue;
    } else {
      if (host != null) return null;
      host = a;
    }
  }
  if (host == null || host.contains('%')) return null;
  final at = host.lastIndexOf('@');
  if (at >= 0) {
    user ??= host.substring(0, at);
    host = host.substring(at + 1);
  }
  if (host.isEmpty || host.startsWith('-')) return null;
  return [if (user != null && user.isNotEmpty) '$user@', host, if (port != null) ':$port'].join();
}

/// A PuTTY (or WinSCP) session's proxy (`ProxyMethod`, `ProxyHost`,
/// `ProxyPort`, `ProxyTelnetCommand`), as the registry or a `.reg` file holds
/// them ([values]; a number as `0x...` or plain hex digits). SOCKS5 and HTTP
/// become proxies; a local command (method 5) becomes a proxy command, its
/// `%host`, `%port` and `%user` put as `%h`, `%p` and `%r`. A proxy's
/// username and password are never taken: a sign-in is chosen in the app,
/// from a saved key. SOCKS4, Telnet and SSH proxies are kept in the note.
///
/// [decimal]: the numbers are written in decimal (WinSCP's settings), not as
/// the registry's hex DWORDs.
ImportedProxy proxyFromPutty(Map<String, String> values, {bool decimal = false}) {
  int? number(String key) {
    final raw = values[key]?.trim();
    if (raw == null || raw.isEmpty) return null;
    if (decimal) return int.tryParse(raw);
    final hex = raw.toLowerCase().startsWith('0x') ? raw.substring(2) : raw;
    return int.tryParse(hex, radix: 16);
  }

  final method = number('ProxyMethod') ?? 0;
  if (method == 0) return _nothing;
  final host = (values['ProxyHost'] ?? '').trim();
  final port = number('ProxyPort') ?? 0;
  switch (method) {
    case 2 || 3:
      if (ProxySetting.proxyHostProblem(host) != null) return _nothing;
      return (
        proxy: ProxySetting(
          kind: method == 2 ? ProxyKind.socks5 : ProxyKind.http,
          host: host,
          port: port > 0 && port <= 65535 ? port : 0,
        ),
        jumpHost: null,
        noteLine: null,
      );
    case 5:
      final raw = (values['ProxyTelnetCommand'] ?? '').trim();
      final command = raw.replaceAll('%host', '%h').replaceAll('%port', '%p').replaceAll('%user', '%r');
      if (command.isNotEmpty && ProxyCommandLine.problemOf(command) == null) {
        return (proxy: ProxySetting(kind: ProxyKind.command, command: command), jumpHost: null, noteLine: null);
      }
      return (proxy: null, jumpHost: null, noteLine: raw.isEmpty ? null : 'PuTTY proxy command: $raw');
    default:
      final kind = switch (method) { 1 => 'SOCKS4', 4 => 'Telnet', 6 => 'SSH', _ => 'method $method' };
      return (proxy: null, jumpHost: null, noteLine: 'PuTTY proxy ($kind): $host${port > 0 ? ':$port' : ''}');
  }
}
