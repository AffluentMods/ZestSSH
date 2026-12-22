import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:zestssh/features/plugins/plugin_manifest.dart';
import 'package:zestssh/features/plugins/plugin_schema.dart';

/// One listing returned by the ZestSSH Plugin Marketplace catalog (B7, B8).
class MarketplacePluginListing {
  const MarketplacePluginListing({
    required this.id,
    required this.name,
    required this.version,
    required this.publisherId,
    required this.author,
    required this.description,
    required this.trustTier,
    required this.packageDigestSha256,
    this.category = 'General',
    this.permissions = const [],
    this.domains = const [],
    this.aggregateDownloads = 0,
  });

  final String id;
  final String name;
  final String version;
  final String publisherId;
  final String author;
  final String description;
  final PluginTrustTier trustTier;
  final String packageDigestSha256;
  final String category;
  final List<PluginPermission> permissions;
  final List<String> domains;

  /// Aggregate anonymous download count only (zero per-user tracking).
  final int aggregateDownloads;
}

/// Result of querying the Marketplace catalog, supporting clean offline fallback.
class MarketplaceCatalogResult {
  const MarketplaceCatalogResult({
    required this.listings,
    required this.offline,
    this.notice,
  });

  final List<MarketplacePluginListing> listings;
  final bool offline;
  final String? notice;
}

/// Client interface for the Plugin Marketplace (real HTTP worker in production, stand-in in tests).
abstract interface class MarketplaceClient {
  Future<MarketplaceCatalogResult> fetchCatalog({String query = '', PluginTrustTier? tierFilter});
  Future<Uint8List> downloadPackage(String pluginId, String version);
  Future<String?> fetchSignedBlocklist();
}

/// In-memory stand-in Marketplace backend for end-to-end tests and offline simulation (B7, B8, D9).
class StandInMarketplaceClient implements MarketplaceClient {
  StandInMarketplaceClient({
    this.listings = const [],
    this.packages = const {},
    this.signedBlocklistJson,
    this.simulateOffline = false,
  });

  final List<MarketplacePluginListing> listings;
  final Map<String, Uint8List> packages;
  String? signedBlocklistJson;
  bool simulateOffline;

  @override
  Future<MarketplaceCatalogResult> fetchCatalog({String query = '', PluginTrustTier? tierFilter}) async {
    if (simulateOffline) {
      return const MarketplaceCatalogResult(
        listings: [],
        offline: true,
        notice: 'Marketplace is unreachable while offline. Your installed plugins continue working locally.',
      );
    }
    final q = query.trim().toLowerCase();
    final filtered = listings.where((l) {
      if (tierFilter != null && l.trustTier != tierFilter) return false;
      if (q.isEmpty) return true;
      return l.name.toLowerCase().contains(q) ||
          l.description.toLowerCase().contains(q) ||
          l.id.toLowerCase().contains(q) ||
          l.author.toLowerCase().contains(q);
    }).toList();
    return MarketplaceCatalogResult(listings: filtered, offline: false);
  }

  @override
  Future<Uint8List> downloadPackage(String pluginId, String version) async {
    if (simulateOffline) {
      throw StateError('Offline: cannot download plugin package.');
    }
    final key = '$pluginId@$version';
    final bytes = packages[key] ?? packages[pluginId];
    if (bytes == null) throw StateError('Package not found: $key');
    return bytes;
  }

  @override
  Future<String?> fetchSignedBlocklist() async {
    if (simulateOffline) return null;
    return signedBlocklistJson;
  }
}

/// Real HTTP Marketplace client talking to the Cloudflare Worker backend (`GET /v1/catalog.json`,
/// `GET /v1/packages/<id>/<version>.zestplugin`, `GET /v1/blocklist.json`) with clean offline fallback
/// and strict 4 MiB download ceiling (B7, B8).
class HttpMarketplaceClient implements MarketplaceClient {
  HttpMarketplaceClient({
    required this.baseUrl,
    this.timeout = const Duration(seconds: 15),
    this.blocklistTimeout = const Duration(seconds: 5),
    this.maxPackageBytes = 4 * 1024 * 1024,
    this.maxBlocklistBytes = 1024 * 1024,
    this.maxCatalogBytes = 8 * 1024 * 1024,
    HttpClient Function()? httpClientFactory,
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final Uri baseUrl;
  final Duration timeout;
  final Duration blocklistTimeout;
  final int maxPackageBytes;
  final int maxBlocklistBytes;
  final int maxCatalogBytes;
  final HttpClient Function() _httpClientFactory;

  @override
  Future<MarketplaceCatalogResult> fetchCatalog({String query = '', PluginTrustTier? tierFilter}) async {
    final client = _httpClientFactory()..connectionTimeout = timeout;
    try {
      final uri = baseUrl.resolve('/v1/catalog.json');
      final req = await client.getUrl(uri).timeout(timeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != HttpStatus.ok) {
        return MarketplaceCatalogResult(
          listings: const [],
          offline: true,
          notice: 'Marketplace returned HTTP ${resp.statusCode}. Installed plugins remain available offline.',
        );
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(timeout)) {
        bytes.add(chunk);
        if (bytes.length > maxCatalogBytes) throw const FormatException('The catalog is too long.');
      }
      final body = utf8.decode(bytes.takeBytes());
      final decoded = jsonDecode(body);
      final rawList = (decoded is Map ? (decoded['listings'] ?? decoded['plugins']) : decoded) as List? ?? const [];
      final q = query.trim().toLowerCase();
      final listings = <MarketplacePluginListing>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final tier = PluginTrustTier.byId('${item['trustTier'] ?? item['reviewTier'] ?? ''}') ?? PluginTrustTier.unverified;
        if (tierFilter != null && tier != tierFilter) continue;
        final perms = <PluginPermission>[];
        for (final p in (item['permissions'] as List? ?? const [])) {
          final parsed = PluginPermission.byId('$p');
          if (parsed != null) perms.add(parsed);
        }
        final listing = MarketplacePluginListing(
          id: '${item['id'] ?? ''}',
          name: '${item['name'] ?? ''}',
          version: '${item['version'] ?? ''}',
          publisherId: '${item['publisherId'] ?? ''}',
          author: '${item['author'] ?? ''}',
          description: '${item['description'] ?? ''}',
          trustTier: tier,
          packageDigestSha256: '${item['packageDigestSha256'] ?? item['digest'] ?? ''}',
          category: '${item['category'] ?? 'General'}',
          permissions: perms,
          domains: [for (final d in (item['domains'] as List? ?? const [])) '$d'],
          aggregateDownloads: (item['aggregateDownloads'] as num?)?.toInt() ?? 0,
        );
        if (q.isNotEmpty &&
            !listing.name.toLowerCase().contains(q) &&
            !listing.description.toLowerCase().contains(q) &&
            !listing.id.toLowerCase().contains(q) &&
            !listing.author.toLowerCase().contains(q)) {
          continue;
        }
        listings.add(listing);
      }
      return MarketplaceCatalogResult(listings: listings, offline: false);
    } catch (_) {
      return const MarketplaceCatalogResult(
        listings: [],
        offline: true,
        notice: 'Marketplace is unreachable while offline. Your installed plugins continue working locally.',
      );
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<Uint8List> downloadPackage(String pluginId, String version) async {
    final safeId = Uri.encodeComponent(pluginId);
    final safeVer = Uri.encodeComponent(version);
    final client = _httpClientFactory()..connectionTimeout = timeout;
    try {
      final uri = baseUrl.resolve('/v1/packages/$safeId/$safeVer.zestplugin');
      final req = await client.getUrl(uri).timeout(timeout);
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != HttpStatus.ok) {
        throw HttpException('Marketplace download failed with HTTP ${resp.statusCode}', uri: uri);
      }
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in resp.timeout(timeout)) {
        total += chunk.length;
        if (total > maxPackageBytes) {
          throw const FormatException('Downloaded plugin package exceeds 4 MiB ceiling.');
        }
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<String?> fetchSignedBlocklist() async {
    final client = _httpClientFactory()..connectionTimeout = blocklistTimeout;
    try {
      // Plain anonymous GET with no account, device ID, cookies, or plugin list.
      final uri = baseUrl.resolve('/v1/blocklist.json');
      final req = await client.getUrl(uri).timeout(blocklistTimeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final resp = await req.close().timeout(blocklistTimeout);
      if (resp.statusCode != HttpStatus.ok) {
        return null;
      }
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in resp.timeout(blocklistTimeout)) {
        total += chunk.length;
        if (total > maxBlocklistBytes) {
          return null;
        }
        builder.add(chunk);
      }
      return utf8.decode(builder.takeBytes());
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
