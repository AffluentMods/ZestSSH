import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:zestssh/features/networks/engine/network_state.dart';
import 'package:zestssh/features/onboarding/data/display_text_sanitizer.dart';

/// The bounded scope of a local-network scan: a single /24 derived from the
/// device's current IPv4 address. Shown to the user BEFORE any probing starts
/// so they know exactly what will be touched.
class LanScanScope {
  const LanScanScope({required this.cidr, required this.hostCount, this.networkName});

  /// Human-readable range, e.g. `192.168.1.0/24`.
  final String cidr;

  /// Number of host addresses that will be probed (254 for a /24).
  final int hostCount;

  /// The Wi-Fi network's name where the system tells it; null otherwise.
  final String? networkName;
}

/// A host that answered on port 22.
class LanScanHit {
  const LanScanHit({required this.host, required this.latencyMs, this.banner, this.name});
  final String host;
  final int latencyMs;

  /// The server's identification line as it sent it, before any reply
  /// (`SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.5`), cleaned of what could
  /// disguise the text around it; null where none came in time.
  final String? banner;

  /// What the network itself calls the host: its multicast DNS name
  /// (`nas.local`), else its reverse DNS name; null where neither answered.
  final String? name;
}

/// What an SSH identification line says about the server that sent it.
class SshBannerInfo {
  const SshBannerInfo({required this.software, this.system, this.osIcon, this.routerGuess = false});

  /// The server program and its version, as people write it ("OpenSSH 9.6",
  /// "dropbear 2022.83").
  final String software;

  /// The system the line names, where it names one ("Ubuntu").
  final String? system;

  /// The host icon (lib/core/data/os_catalog.dart) for what it runs; null
  /// where the line does not say.
  final String? osIcon;

  /// The program is one that routers and other small devices run: worth a
  /// question mark, and not ticked to add by itself.
  final bool routerGuess;

  /// "OpenSSH 9.6, Ubuntu", or the program alone.
  String get summary => system == null ? software : '$software, $system';
}

/// Reads [banner] (an SSH identification line, `SSH-2.0-software comments`)
/// into what it says: the program and version, and the system where the line
/// names one. Null for a line that is no SSH identification.
SshBannerInfo? describeSshBanner(String? banner) {
  if (banner == null) return null;
  final m = RegExp(r'^SSH-(\d+\.\d+)-(\S+)(?:\s+(.*))?$').firstMatch(banner.trim());
  if (m == null) return null;
  final software = m.group(2)!;
  final comments = m.group(3) ?? '';
  final all = '$software $comments';

  ({String name, String icon})? systemIn(String text) {
    final t = text.toLowerCase();
    if (t.contains('ubuntu')) return (name: 'Ubuntu', icon: 'ubuntu');
    if (t.contains('raspbian')) return (name: 'Raspberry Pi OS', icon: 'raspberry_pi');
    if (t.contains('debian') || RegExp(r'\bdeb\d+u').hasMatch(t)) return (name: 'Debian', icon: 'debian');
    if (t.contains('freebsd')) return (name: 'FreeBSD', icon: 'freebsd');
    if (t.contains('netbsd')) return (name: 'NetBSD', icon: 'netbsd');
    if (t.contains('openbsd')) return (name: 'OpenBSD', icon: 'openbsd');
    if (t.contains('windows')) return (name: 'Windows', icon: 'windows');
    return null;
  }

  final openssh = RegExp(r'^OpenSSH_(?:for_Windows_)?(\d+(?:\.\d+)*)', caseSensitive: false).firstMatch(software);
  if (openssh != null) {
    final system = systemIn(all);
    return SshBannerInfo(software: 'OpenSSH ${openssh.group(1)}', system: system?.name, osIcon: system?.icon);
  }
  final dropbear = RegExp(r'^dropbear(?:_(\S+))?', caseSensitive: false).firstMatch(software);
  if (dropbear != null) {
    final version = dropbear.group(1);
    return SshBannerInfo(
        software: version == null ? 'dropbear' : 'dropbear $version', osIcon: 'router', routerGuess: true);
  }
  if (software.toUpperCase() == 'ROSSSH') {
    return const SshBannerInfo(software: 'MikroTik RouterOS', osIcon: 'router', routerGuess: true);
  }
  if (software.toLowerCase().startsWith('cisco')) {
    return const SshBannerInfo(software: 'Cisco', osIcon: 'router', routerGuess: true);
  }
  // Any other program: as it names itself, its parts apart.
  final named = software.replaceAll('_', ' ');
  final system = systemIn(comments);
  return SshBannerInfo(
    software: named.length > 40 ? named.substring(0, 40) : named,
    system: system?.name,
    osIcon: system?.icon,
  );
}

/// Reads an SSH server's identification line from [incoming] and nothing
/// more: the server speaks first, so nothing is ever written. Lines before it
/// (a server may send some) are passed over; at most 255 bytes a line and a
/// few lines are read. Null where the line does not come within [timeout].
Future<String?> readSshBanner(Stream<List<int>> incoming, {Duration timeout = const Duration(milliseconds: 1200)}) async {
  final done = Completer<String?>();
  final line = <int>[];
  var lines = 0;
  void finish(String? value) {
    if (!done.isCompleted) done.complete(value);
  }

  final sub = incoming.listen(
    (chunk) {
      for (final b in chunk) {
        if (done.isCompleted) return;
        if (b == 0x0A) {
          final text = utf8.decode(line, allowMalformed: true).replaceAll('\r', '');
          if (text.startsWith('SSH-')) return finish(sanitizeDisplayText(text, maxLen: 255));
          line.clear();
          if (++lines >= 8) return finish(null);
        } else {
          line.add(b);
          if (line.length > 255) return finish(null);
        }
      }
    },
    onError: (Object _) => finish(null),
    onDone: () => finish(null),
    cancelOnError: true,
  );
  final out = await done.future.timeout(timeout, onTimeout: () => null);
  await sub.cancel();
  return out;
}

/// The reverse lookup name of an IPv4 address (`9.10.168.192.in-addr.arpa`).
String reverseNameOf(String ipv4) => '${ipv4.split('.').reversed.join('.')}.in-addr.arpa';

/// A multicast DNS question for [ipv4]'s name (a PTR question for its reverse
/// name, asking for the answer to come straight back).
Uint8List mdnsPtrQuery(String ipv4) {
  final out = BytesBuilder();
  // Header: id 0, flags 0, one question.
  out.add(const [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
  for (final label in reverseNameOf(ipv4).split('.')) {
    final bytes = ascii.encode(label);
    out.addByte(bytes.length);
    out.add(bytes);
  }
  out.addByte(0);
  // Type PTR (12); class IN with the unicast-response bit.
  out.add(const [0, 12, 0x80, 1]);
  return out.toBytes();
}

/// The name a multicast DNS reply [packet] gives for [queryName] (a PTR
/// answer whose owner is that name), or null. Every length and pointer is
/// checked: a reply is whatever arrived on the port.
String? mdnsPtrAnswer(Uint8List packet, String queryName) {
  if (packet.length < 12) return null;
  int u16(int at) => (packet[at] << 8) | packet[at + 1];
  // A reply, not a question.
  if (packet[2] & 0x80 == 0) return null;
  final questions = u16(4);
  final answers = u16(6) + u16(8) + u16(10);

  // A name at [at]: its text and where the record goes on after it.
  (String, int)? nameAt(int at) {
    final labels = <String>[];
    var pos = at;
    int? after;
    var jumps = 0;
    while (true) {
      if (pos >= packet.length) return null;
      final len = packet[pos];
      if (len == 0) {
        after ??= pos + 1;
        break;
      }
      if (len & 0xC0 == 0xC0) {
        if (pos + 1 >= packet.length || ++jumps > 16) return null;
        after ??= pos + 2;
        pos = ((len & 0x3F) << 8) | packet[pos + 1];
        continue;
      }
      if (len > 63 || pos + 1 + len > packet.length) return null;
      labels.add(latin1.decode(packet.sublist(pos + 1, pos + 1 + len)));
      pos += 1 + len;
      if (labels.length > 64) return null;
    }
    return (labels.join('.'), after);
  }

  var pos = 12;
  for (var i = 0; i < questions; i++) {
    final name = nameAt(pos);
    if (name == null) return null;
    pos = name.$2 + 4;
  }
  for (var i = 0; i < answers; i++) {
    final owner = nameAt(pos);
    if (owner == null || owner.$2 + 10 > packet.length) return null;
    pos = owner.$2;
    final type = u16(pos);
    final length = u16(pos + 8);
    final data = pos + 10;
    if (data + length > packet.length) return null;
    if (type == 12 && owner.$1.toLowerCase() == queryName.toLowerCase()) {
      final target = nameAt(data);
      if (target != null && target.$1.isNotEmpty) return target.$1;
    }
    pos = data + length;
  }
  return null;
}

/// Suffixes home routers give the names they hand out, left off a name read
/// by reverse DNS ("pihole.lan" is shown as "pihole").
const _kRouterSuffixes = ['.lan', '.home', '.localdomain', '.home.arpa', '.internal', '.fritz.box'];

/// A name from the network as it is shown: without its trailing dot (and,
/// for a reverse DNS name, the router's suffix), cleaned of what could
/// disguise the text around it, and short. Null where nothing is left.
String? cleanNetworkName(String? name, {bool reverse = false}) {
  if (name == null) return null;
  var n = name.trim();
  while (n.endsWith('.')) {
    n = n.substring(0, n.length - 1);
  }
  if (reverse) {
    final lower = n.toLowerCase();
    for (final s in _kRouterSuffixes) {
      if (lower.endsWith(s) && lower.length > s.length) {
        n = n.substring(0, n.length - s.length);
        break;
      }
    }
  }
  n = sanitizeDisplayText(n, maxLen: 63);
  return n.isEmpty ? null : n;
}

/// Probes the current /24 for SSH (TCP port 22).
///
/// Deliberately simple and self-contained:
///  * Scope is resolved from the active network's IPv4 address.
///  * Only ever a single /24 (254 hosts) - bounded by construction.
///  * A worker pool caps concurrency so we never open hundreds of sockets.
///  * [cancel] stops the scan promptly; in-flight probes are abandoned.
///  * A host that answers is asked nothing: its identification line, which an
///    SSH server sends first, is read and the connection closed. Nothing is
///    sent to it, so nothing signs in.
///  * Its name is asked of the network itself, with short timeouts: multicast
///    DNS (the host, then the local multicast group), else reverse DNS.
///
/// Nothing runs until [scan] is called - resolving the scope does no probing.
class LanScanService {
  LanScanService({
    this.concurrency = 32,
    this.timeout = const Duration(milliseconds: 400),
    this.port = 22,
    this.lookUpNames = true,
  });

  final int concurrency;
  final Duration timeout;

  /// The port probed: SSH's, 22 (another in tests).
  final int port;

  /// Whether the names of hosts that answer are asked of the network.
  final bool lookUpNames;

  bool _cancelled = false;

  void cancel() => _cancelled = true;

  bool get isCancelled => _cancelled;

  /// Resolve the /24 to scan from the device's current IPv4 address, or null
  /// when there's no usable local network (e.g. cellular-only, or offline).
  Future<LanScanScope?> resolveScope() async {
    final state = await readCurrentNetworkState();
    final ipv4 = state.localAddresses.firstWhere(
      _isScannableIpv4,
      orElse: () => '',
    );
    if (ipv4.isEmpty) return null;
    final parts = ipv4.split('.');
    if (parts.length != 4) return null;
    final base = '${parts[0]}.${parts[1]}.${parts[2]}';
    return LanScanScope(cidr: '$base.0/24', hostCount: 254, networkName: state.ssid);
  }

  /// Run the scan for [scope], invoking [onHit] as each host answers and
  /// [onProgress] after every probe completes. Resolves when the scan
  /// finishes or is cancelled.
  Future<void> scan({
    required LanScanScope scope,
    required void Function(LanScanHit hit) onHit,
    required void Function(int scanned, int total) onProgress,
  }) async {
    _cancelled = false;
    final base = scope.cidr.split('/').first; // a.b.c.0
    final prefix = base.substring(0, base.lastIndexOf('.'));
    final queue = Queue<String>.of(
      List.generate(254, (i) => '$prefix.${i + 1}'),
    );
    final total = queue.length;
    var scanned = 0;

    Future<void> worker() async {
      while (!_cancelled && queue.isNotEmpty) {
        final ip = queue.removeFirst();
        final hit = await probe(ip);
        scanned++;
        if (_cancelled) return;
        onProgress(scanned, total);
        if (hit != null) onHit(hit);
      }
    }

    final workerCount = concurrency < total ? concurrency : total;
    await Future.wait(List.generate(workerCount, (_) => worker()));
  }

  /// [host] on [port]: null where nothing answers; else how long it took,
  /// its identification line and its name on the network.
  Future<LanScanHit?> probe(String host) async {
    Socket? socket;
    int latency;
    String? banner;
    try {
      final sw = Stopwatch()..start();
      socket = await Socket.connect(host, port, timeout: timeout);
      sw.stop();
      latency = sw.elapsedMilliseconds;
      final names = lookUpNames ? lookUpName(host) : Future<String?>.value();
      banner = await readSshBanner(socket);
      socket.destroy();
      socket = null;
      return LanScanHit(host: host, latencyMs: latency, banner: banner, name: await names);
    } catch (_) {
      return null;
    } finally {
      socket?.destroy();
    }
  }

  /// What the network calls [ipv4]: its multicast DNS name, else its reverse
  /// DNS name; null where neither answers in time. Each is asked once.
  Future<String?> lookUpName(String ipv4) async {
    final mdns = await _mdnsName(ipv4);
    if (mdns != null) return cleanNetworkName(mdns);
    try {
      final found = await InternetAddress(ipv4).reverse().timeout(const Duration(milliseconds: 1200));
      if (found.host == ipv4) return null;
      return cleanNetworkName(found.host, reverse: true);
    } catch (_) {
      return null;
    }
  }

  /// Asks the host's own multicast DNS responder for its name, and the local
  /// multicast group (where a phone may send to it); the answer comes back to
  /// the port it was asked from.
  Future<String?> _mdnsName(String ipv4) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      final query = mdnsPtrQuery(ipv4);
      final name = reverseNameOf(ipv4);
      final answer = Completer<String?>();
      final sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final d = socket?.receive();
        if (d == null || answer.isCompleted) return;
        final found = mdnsPtrAnswer(d.data, name);
        if (found != null) answer.complete(found);
      });
      socket.send(query, InternetAddress(ipv4), 5353);
      // iOS lets an app send to a multicast group only with an entitlement it
      // does not have; the host itself was asked already.
      if (!Platform.isIOS) {
        try {
          socket.send(query, InternetAddress('224.0.0.251'), 5353);
        } catch (_) {}
      }
      final out = await answer.future.timeout(const Duration(milliseconds: 700), onTimeout: () => null);
      await sub.cancel();
      return out;
    } catch (_) {
      return null;
    } finally {
      socket?.close();
    }
  }

  /// Only scan private-looking IPv4 addresses - we never want to fan out a
  /// 254-socket sweep across a public range if the device reports one.
  static bool _isScannableIpv4(String addr) {
    if (!addr.contains('.') || addr.contains(':')) return false;
    final parts = addr.split('.');
    if (parts.length != 4) return false;
    final octets = parts.map(int.tryParse).toList();
    if (octets.any((o) => o == null || o < 0 || o > 255)) return false;
    final a = octets[0]!;
    final b = octets[1]!;
    // RFC1918 + link-local (skip link-local 169.254 as not useful to scan).
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    return false;
  }
}
