import 'dart:convert';
import 'dart:io';

import 'package:zestssh/utils/type_name.dart';

/// Error thrown when a plugin network request violates HTTPS, domain allowlist, or SSRF rules.
class PluginNetworkBlockedException implements Exception, HasTypeName {
  const PluginNetworkBlockedException(this.code, this.message);

  final String code;
  final String message;

  @override
  String get typeName => 'PluginNetworkBlockedException';

  @override
  String toString() => 'PluginNetworkBlockedException($code): $message';
}

/// Resolver hook for dependency injection in SSRF / DNS-rebinding unit tests.
typedef DnsLookupFn = Future<List<InternetAddress>> Function(String host);

/// Checks whether [address] is a loopback, private, link-local, unspecified, CGNAT, ULA,
/// multicast, or IPv4-mapped private IPv6 address that MUST be blocked from plugin `network` calls.
bool isBlockedPluginIp(InternetAddress address) {
  if (address.type == InternetAddressType.IPv4) {
    return _isBlockedIpv4Bytes(address.rawAddress);
  }
  if (address.type == InternetAddressType.IPv6) {
    final b = address.rawAddress;
    if (b.length != 16) return true;
    // :: (unspecified) and ::1 (loopback)
    final allZeroPrefix15 = b.sublist(0, 15).every((x) => x == 0);
    if (allZeroPrefix15 && (b[15] == 0 || b[15] == 1)) return true;
    // IPv4-mapped IPv6 ::ffff:a.b.c.d (RFC 4291) - MUST unwrap and check IPv4 rules!
    final isV4Mapped = b.sublist(0, 10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
    if (isV4Mapped) {
      return _isBlockedIpv4Bytes(b.sublist(12, 16));
    }
    // IPv4-compatible ::a.b.c.d
    final isV4Compat = b.sublist(0, 12).every((x) => x == 0);
    if (isV4Compat) {
      return _isBlockedIpv4Bytes(b.sublist(12, 16));
    }
    // NAT64 64:ff9b::/96 (RFC 6052): a gateway on the network dials the IPv4 address in its
    // last 4 bytes, one on the person's own network as well.
    final isNat64 = b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b && b.sublist(4, 12).every((x) => x == 0);
    if (isNat64) {
      return _isBlockedIpv4Bytes(b.sublist(12, 16));
    }
    // Local-use NAT64 64:ff9b:1::/48 (RFC 8215): where the IPv4 address sits depends on the
    // network's own prefix length, so none of it is dialed.
    if (b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b && b[4] == 0x00 && b[5] == 0x01) return true;
    // 6to4 2002::/16 (RFC 3056): the IPv4 address in bytes 2 to 5.
    if (b[0] == 0x20 && b[1] == 0x02) {
      return _isBlockedIpv4Bytes(b.sublist(2, 6));
    }
    // Teredo 2001::/32 (RFC 4380): a tunnel to an IPv4 address, refused as a whole.
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x00 && b[3] == 0x00) return true;
    // Unique Local Addresses fc00::/7 (fc00..fdff)
    if ((b[0] & 0xfe) == 0xfc) return true;
    // Link-local fe80::/10
    if (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) return true;
    // Site-local deprecated fec0::/10
    if (b[0] == 0xfe && (b[1] & 0xc0) == 0xc0) return true;
    // Multicast ff00::/8
    if (b[0] == 0xff) return true;
    // Documentation 2001:db8::/32
    if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8) return true;
    return false;
  }
  return true;
}

bool _isBlockedIpv4Bytes(List<int> b) {
  if (b.length != 4) return true;
  final a = b[0], c = b[1];
  // 0.0.0.0/8 (this network)
  if (a == 0) return true;
  // 10.0.0.0/8 (RFC 1918 private)
  if (a == 10) return true;
  // 100.64.0.0/10 (CGNAT / Tailscale / carrier private)
  if (a == 100 && c >= 64 && c <= 127) return true;
  // 127.0.0.0/8 (loopback)
  if (a == 127) return true;
  // 169.254.0.0/16 (link-local + cloud metadata 169.254.169.254)
  if (a == 169 && c == 254) return true;
  // 172.16.0.0/12 (RFC 1918 private)
  if (a == 172 && c >= 16 && c <= 31) return true;
  // 192.168.0.0/16 (RFC 1918 private)
  if (a == 192 && c == 168) return true;
  // 224.0.0.0/4 (multicast) and 240.0.0.0/4 (reserved/broadcast)
  if (a >= 224) return true;
  return false;
}

/// Validates every plugin HTTPS request AND every redirect hop against:
/// 1. HTTPS-only scheme (no http, file, ftp, data)
/// 2. No embedded credentials (`user:pass@host`)
/// 3. Exact case-insensitive hostname match against manifest-declared `domains` (no wildcards)
/// 4. No raw IP literals
/// 5. Live DNS resolution checking EVERY returned IPv4/IPv6 (and IPv4-mapped IPv6) against
///    [isBlockedPluginIp] to stop SSRF and DNS-rebinding attacks.
class PluginNetworkGuard {
  PluginNetworkGuard({
    required Set<String> allowedDomains,
    DnsLookupFn? lookup,
  })  : _allowedDomains = {for (final d in allowedDomains) d.trim().toLowerCase()},
        _lookup = lookup ?? InternetAddress.lookup;

  final Set<String> _allowedDomains;
  final DnsLookupFn _lookup;

  /// Validates [rawUrl] and resolves safe target IP(s), throwing [PluginNetworkBlockedException]
  /// if any check fails. Must be invoked on the initial URL AND on every HTTP redirect hop.
  Future<({Uri uri, List<InternetAddress> addresses})> validateAndResolve(String rawUrl) async {
    final Uri uri;
    try {
      uri = Uri.parse(rawUrl);
    } on FormatException {
      throw const PluginNetworkBlockedException('bad_url', 'Invalid URL syntax.');
    }

    if (uri.scheme.toLowerCase() != 'https') {
      throw PluginNetworkBlockedException(
        'https_required',
        'Plugin network calls must use https:// (got "${uri.scheme}").',
      );
    }
    if (uri.userInfo.isNotEmpty) {
      throw const PluginNetworkBlockedException(
        'credentials_in_url',
        'Plugin network URLs must not contain embedded userinfo credentials.',
      );
    }
    final host = uri.host.trim().toLowerCase();
    if (host.isEmpty) {
      throw const PluginNetworkBlockedException('bad_url', 'URL has no hostname.');
    }
    // Reject raw IP literals even if somehow listed.
    if (InternetAddress.tryParse(host) != null) {
      throw const PluginNetworkBlockedException(
        'ip_literal_blocked',
        'Plugin network calls cannot target raw IP addresses.',
      );
    }
    if (!_allowedDomains.contains(host)) {
      throw PluginNetworkBlockedException(
        'domain_not_allowed',
        'Domain "$host" is not declared in this plugin\'s approved domains list.',
      );
    }

    final List<InternetAddress> resolved;
    try {
      resolved = await _lookup(host);
    } catch (_) {
      throw PluginNetworkBlockedException('dns_failed', 'Could not resolve domain "$host".');
    }
    if (resolved.isEmpty) {
      throw PluginNetworkBlockedException('dns_failed', 'Domain "$host" resolved to no addresses.');
    }
    for (final addr in resolved) {
      if (isBlockedPluginIp(addr)) {
        throw PluginNetworkBlockedException(
          'ssrf_blocked',
          'Domain "$host" resolved to blocked local/private address (${addr.address}).',
        );
      }
    }
    return (uri: uri, addresses: resolved);
  }
}

/// Maximum number of HTTP redirects followed by [GuardedPluginHttpClient].
const int kPluginMaxHttpRedirects = 5;

/// What a redirect to another server takes along of a request's headers.
const _headersForAnyServer = {'accept', 'accept-language', 'content-type', 'user-agent'};

/// The headers of a request redirected [from] one address [to] another: what was for one server (a
/// token, a key in a header of its own name) is not sent to another.
Map<String, String>? pluginHeadersAfterRedirect(Map<String, String>? headers, Uri from, Uri to) =>
    headers == null || from.origin == to.origin
        ? headers
        : {
            for (final e in headers.entries)
              if (_headersForAnyServer.contains(e.key.toLowerCase())) e.key: e.value,
          };

/// The request that follows a redirect ([status]) [from] one address [to] another. What a plugin
/// sends one server is not sent on to another because that one says so: with a body still to send,
/// a redirect to another server is refused, and the plugin may ask the new address itself.
({String method, String? body, Map<String, String>? headers}) pluginRequestAfterRedirect({
  required int status,
  required Uri from,
  required Uri to,
  required String method,
  String? body,
  Map<String, String>? headers,
}) {
  final asGet = status == HttpStatus.seeOther;
  final left = asGet ? null : body;
  if (left != null && left.isNotEmpty && from.origin != to.origin) {
    throw PluginNetworkBlockedException(
      'redirect_with_body',
      '${from.host} redirected a request that sends data to another server (${to.host}). Send it to that address itself.',
    );
  }
  return (method: asGet ? 'GET' : method, body: left, headers: pluginHeadersAfterRedirect(headers, from, to));
}

/// Guarded HTTPS transport that pins TCP connections strictly to pre-vetted [InternetAddress]es
/// from [PluginNetworkGuard], disables automatic redirects, and re-validates every 3xx redirect
/// hop against [PluginNetworkGuard] before dialing (stopping DNS-rebinding & redirect-to-SSRF).
class GuardedPluginHttpClient {
  GuardedPluginHttpClient({
    this.maxRedirects = kPluginMaxHttpRedirects,
    this.timeout = const Duration(seconds: 15),
    this.maxResponseBytes = 2 * 1024 * 1024,
  });

  final int maxRedirects;
  final Duration timeout;
  final int maxResponseBytes;

  Future<Map<String, Object?>> fetch({
    required Uri initialUri,
    required List<InternetAddress> initialAddresses,
    required Future<({Uri uri, List<InternetAddress> addresses})> Function(Uri redirectTarget) validateRedirect,
    String method = 'GET',
    Map<String, String>? headers,
    String? body,
  }) async {
    var currentUri = initialUri;
    var currentAddrs = initialAddresses;
    var currentMethod = method.toUpperCase();
    var currentBody = body;
    var currentHeaders = headers;

    for (var hop = 0; hop <= maxRedirects; hop++) {
      if (currentAddrs.isEmpty) {
        throw const PluginNetworkBlockedException('dns_failed', 'No vetted IP addresses available for HTTPS request.');
      }
      for (final addr in currentAddrs) {
        if (isBlockedPluginIp(addr)) {
          throw PluginNetworkBlockedException(
            'ssrf_blocked',
            'Refused to dial blocked IP address (${addr.address}).',
          );
        }
      }

      final pinnedIp = currentAddrs.first;
      final client = HttpClient()..connectionTimeout = timeout;
      // Pin TCP dialing strictly to the pre-vetted IP while preserving TLS SNI + certificate
      // hostname validation for currentUri.host (closes DNS-rebinding TOCTOU completely).
      client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
        final port = uri.hasPort ? uri.port : 443;
        final rawTask = await Socket.startConnect(pinnedIp, port);
        final secured = rawTask.socket.then((sock) async {
          if (isBlockedPluginIp(sock.remoteAddress)) {
            sock.destroy();
            throw PluginNetworkBlockedException(
              'ssrf_blocked',
              'Connected peer IP (${sock.remoteAddress.address}) is blocked.',
            );
          }
          return SecureSocket.secure(sock, host: uri.host);
        });
        return ConnectionTask.fromSocket(secured, rawTask.cancel);
      };

      try {
        final req = await client.openUrl(currentMethod, currentUri).timeout(timeout);
        req.followRedirects = false;
        req.persistentConnection = false;
        currentHeaders?.forEach((k, v) => req.headers.set(k, v));
        if (currentBody != null && currentMethod != 'GET' && currentMethod != 'HEAD') {
          req.add(utf8.encode(currentBody));
        }
        final resp = await req.close().timeout(timeout);

        final isRedirect = resp.statusCode == 301 ||
            resp.statusCode == 302 ||
            resp.statusCode == 303 ||
            resp.statusCode == 307 ||
            resp.statusCode == 308;
        if (isRedirect) {
          final location = resp.headers.value(HttpHeaders.locationHeader);
          // Its body is not read: the connection is closed below, whatever it goes on sending.
          if (location == null || location.isEmpty) {
            throw const PluginNetworkBlockedException('bad_redirect', 'HTTP redirect missing Location header.');
          }
          if (hop >= maxRedirects) {
            throw const PluginNetworkBlockedException('too_many_redirects', 'HTTPS redirect limit exceeded.');
          }
          final nextTarget = currentUri.resolve(location);
          final nextValidated = await validateRedirect(nextTarget);
          final next = pluginRequestAfterRedirect(
            status: resp.statusCode,
            from: currentUri,
            to: nextValidated.uri,
            method: currentMethod,
            body: currentBody,
            headers: currentHeaders,
          );
          currentMethod = next.method;
          currentBody = next.body;
          currentHeaders = next.headers;
          currentUri = nextValidated.uri;
          currentAddrs = nextValidated.addresses;
          continue;
        }

        final chunks = <int>[];
        await for (final chunk in resp.timeout(timeout)) {
          chunks.addAll(chunk);
          if (chunks.length > maxResponseBytes) {
            throw const PluginNetworkBlockedException('response_too_large', 'HTTPS response exceeded 2 MB safety limit.');
          }
        }
        return {
          'status': resp.statusCode,
          'body': utf8.decode(chunks, allowMalformed: true),
        };
      } finally {
        client.close(force: true);
      }
    }

    throw const PluginNetworkBlockedException('too_many_redirects', 'HTTPS redirect limit exceeded.');
  }
}
