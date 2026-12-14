/// The in-app AI's model providers (5.0): one interface, [AiClient], that streams a model's answer,
/// with a client for the Anthropic Messages API (ai_anthropic.dart) and one for OpenAI's Chat
/// Completions (ai_openai.dart), which "another compatible service" also uses at the address the
/// person typed.
///
/// What a client sends is the conversation, the system prompt and the tools; the provider's key goes
/// in a header only, never in a body, a log line or Copy details. What the conversation does with an
/// answer (asking the person before each tool runs) is ai_conversation.dart's.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException, HttpDate, SocketException;
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:zestssh/core/errors/error_codes.dart';
import 'package:zestssh/utils/error_report.dart';
import 'package:zestssh/utils/report_scrub.dart';
import 'package:zestssh/utils/type_name.dart';

// ── Providers ────────────────────────────────────────────────────────

/// Which service answers. Anthropic is first: Claude is the default.
///
/// A provider that signs in with the person's ZestSSH account and needs no key (built-in credits)
/// would be one more value here, with [needsKey] false and its own client made by [AiClientFactory];
/// nothing else in the conversation or the panel depends on which provider answers.
enum AiProviderKind {
  anthropic('anthropic', 'Anthropic'),
  openai('openai', 'OpenAI'),
  compatible('compatible', '');

  const AiProviderKind(this.key, this.brand);

  /// Its name in the settings store.
  final String key;

  /// The company's name as the person reads it; empty for a compatible service (its address is shown).
  final String brand;

  /// Whether the person pastes a key for it.
  bool get needsKey => true;

  /// Whether the person types the service's address.
  bool get typedAddress => this == AiProviderKind.compatible;

  /// The model a new conversation uses until the person picks one; empty where the person must pick.
  String get defaultModel => switch (this) {
        AiProviderKind.anthropic => kAnthropicDefaultModel,
        AiProviderKind.openai => '',
        AiProviderKind.compatible => '',
      };

  static AiProviderKind fromKey(String? key) =>
      values.where((k) => k.key == key).firstOrNull ?? AiProviderKind.anthropic;
}

/// Claude Opus 5.5.
const kAnthropicDefaultModel = 'claude-opus-5-5';

const kAnthropicBase = 'https://api.anthropic.com';
const kOpenAiBase = 'https://api.openai.com';

/// Whether [raw] is an address a compatible service may be reached at: https, or http only to this
/// computer or a private address (a model on the person's own network, Ollama or LM Studio).
/// Null where it may, else why not ([AiAddressProblem]).
AiAddressProblem? aiAddressProblem(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return AiAddressProblem.notAnAddress;
  if (uri.userInfo.isNotEmpty) return AiAddressProblem.notAnAddress;
  if (uri.scheme == 'https') return null;
  if (uri.scheme != 'http') return AiAddressProblem.notAnAddress;
  return aiHostIsLocal(uri.host) ? null : AiAddressProblem.httpNotPrivate;
}

enum AiAddressProblem { notAnAddress, httpNotPrivate }

/// Whether [host] is this computer or an address of a private network: localhost, 127/8, 10/8,
/// 172.16/12, 192.168/16, 169.254/16, 100.64/10 (carrier-grade NAT, Tailscale), ::1, fc00::/7, fe80::/10.
bool aiHostIsLocal(String host) {
  final h = host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
  if (h == 'localhost' || h.endsWith('.localhost')) return true;
  final v4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$').firstMatch(h);
  if (v4 != null) {
    final o = [for (var i = 1; i <= 4; i++) int.parse(v4.group(i)!)];
    if (o.any((n) => n > 255)) return false;
    return o[0] == 127 ||
        o[0] == 10 ||
        (o[0] == 172 && o[1] >= 16 && o[1] <= 31) ||
        (o[0] == 192 && o[1] == 168) ||
        (o[0] == 169 && o[1] == 254) ||
        (o[0] == 100 && o[1] >= 64 && o[1] <= 127);
  }
  if (h.contains(':')) {
    if (h == '::1') return true;
    final first = int.tryParse(h.split(':').first, radix: 16);
    if (first == null) return false;
    return (first & 0xfe00) == 0xfc00 || (first & 0xffc0) == 0xfe80;
  }
  return false;
}

/// [raw] as the API's root, which the client adds `/messages`, `/chat/completions` or `/models` to:
/// no trailing slash, and no `/chat/completions` where the person typed the whole endpoint. An address
/// whose path names no version gets `/v1` (`https://api.openai.com`, `http://localhost:11434`,
/// `https://gateway.example/openai`, as before 5.2); a path that names one is used as typed
/// (`.../v1`, `https://openrouter.ai/api/v1`, and from 5.2 a service whose API is elsewhere, such as
/// `.../v1beta/openai`).
String aiBaseOf(String raw) {
  var b = raw.trim();
  while (b.endsWith('/')) {
    b = b.substring(0, b.length - 1);
  }
  if (b.endsWith('/chat/completions')) b = b.substring(0, b.length - '/chat/completions'.length);
  final path = Uri.tryParse(b)?.pathSegments ?? const <String>[];
  if (path.any(_versionSegment.hasMatch)) return b;
  return '$b/v1';
}

/// A path segment that names an API version: v1, v2, v1beta, v1alpha2.
final _versionSegment = RegExp(r'^v\d+[a-z0-9]*$');

// ── The conversation, as every provider gets it ──────────────────────

enum AiRole { user, assistant }

/// One piece of a message.
sealed class AiBlock {
  const AiBlock();
}

/// Text: the person's words, or the model's.
class AiTextBlock extends AiBlock {
  const AiTextBlock(this.text, {this.wire});

  final String text;

  /// The block exactly as the provider sent it (Anthropic: with what it carries beside the text),
  /// sent back as it is.
  final Map<String, Object?>? wire;
}

/// The model's thinking (Anthropic), kept with its signature and sent back unchanged: an edited one
/// is refused.
class AiThinkingBlock extends AiBlock {
  const AiThinkingBlock(this.thinking, {required this.wire});

  /// What it summarised, for the panel.
  final String thinking;
  final Map<String, Object?> wire;
}

/// A block the app does not read but keeps where it came (redacted thinking, a `fallback` block
/// where another model took over), sent back as it is.
class AiOpaqueBlock extends AiBlock {
  const AiOpaqueBlock(this.wire);

  final Map<String, Object?> wire;

  String get type => wire['type'] is String ? wire['type'] as String : '';
}

/// A tool the model asks to call. [input] is what it sent, parsed; null where it was not a JSON
/// object ([inputProblem] says why), and then the call is not run.
class AiToolCall extends AiBlock {
  const AiToolCall({required this.id, required this.name, required this.input, this.inputProblem, this.wire});

  final String id;
  final String name;
  final Map<String, Object?>? input;
  final String? inputProblem;
  final Map<String, Object?>? wire;
}

/// What a tool gave back, for the call [toolUseId].
class AiToolResultBlock extends AiBlock {
  const AiToolResultBlock({required this.toolUseId, required this.content, this.isError = false});

  final String toolUseId;
  final String content;
  final bool isError;
}

class AiMessage {
  const AiMessage(this.role, this.blocks);

  AiMessage.userText(String text) : this(AiRole.user, [AiTextBlock(text)]);

  final AiRole role;
  final List<AiBlock> blocks;

  List<AiToolCall> get toolCalls => [for (final b in blocks) if (b is AiToolCall) b];
}

/// A tool as every provider is told of it.
class AiToolSpec {
  const AiToolSpec({required this.name, required this.description, required this.inputSchema});

  final String name;
  final String description;
  final Map<String, Object?> inputSchema;
}

/// The tokens one answer used, as the provider counted them (none counted: 0). Kept per answer, so
/// that a later meter of credits has its numbers.
class AiUsage {
  const AiUsage({this.input = 0, this.output = 0, this.cacheRead = 0, this.cacheCreation = 0});

  final int input;
  final int output;
  final int cacheRead;
  final int cacheCreation;

  int get total => input + output + cacheRead + cacheCreation;

  AiUsage operator +(AiUsage o) => AiUsage(
        input: input + o.input,
        output: output + o.output,
        cacheRead: cacheRead + o.cacheRead,
        cacheCreation: cacheCreation + o.cacheCreation,
      );

  /// This with the counts [o] gives where it gives one (a later event of the same answer repeats or
  /// updates them).
  AiUsage merged({int? input, int? output, int? cacheRead, int? cacheCreation}) => AiUsage(
        input: input ?? this.input,
        output: output ?? this.output,
        cacheRead: cacheRead ?? this.cacheRead,
        cacheCreation: cacheCreation ?? this.cacheCreation,
      );

  Map<String, int> toJson() =>
      {'input_tokens': input, 'output_tokens': output, 'cache_read_input_tokens': cacheRead, 'cache_creation_input_tokens': cacheCreation};

  @override
  String toString() => 'AiUsage(in $input, out $output, cache read $cacheRead, cache write $cacheCreation)';
}

/// Why an answer ended.
enum AiStop {
  /// It said what it had to.
  endTurn,

  /// It asks for tools to run.
  toolUse,

  /// It ran out of room for its answer (max_tokens): a tool call in it may be cut short.
  maxTokens,

  /// The provider declined to answer ([AiReply.refusal]).
  refusal,

  /// The provider paused a long turn: sent again as it is, it goes on.
  pauseTurn,

  /// Anything else (a stop sequence, a filter).
  other,
}

/// What the provider said when it declined to answer: its category (cyber, bio, ...) and its words,
/// where it gave them.
class AiRefusal {
  const AiRefusal({this.category, this.explanation});

  final String? category;
  final String? explanation;
}

/// A whole answer.
class AiReply {
  const AiReply({required this.blocks, required this.stop, required this.usage, this.model, this.refusal});

  /// Every block as it came, in order: sent back unchanged in the history.
  final List<AiBlock> blocks;
  final AiStop stop;
  final AiUsage usage;

  /// The model that answered, as the provider named it.
  final String? model;
  final AiRefusal? refusal;

  String get text => [for (final b in blocks) if (b is AiTextBlock) b.text].join();

  /// The tool calls to run: those after the last `fallback` block, where another model took over in
  /// the middle of the answer (what came before it is kept in the history, never run).
  List<AiToolCall> get toolCalls {
    final lastFallback = blocks.lastIndexWhere((b) => b is AiOpaqueBlock && b.type == 'fallback');
    return [for (var i = lastFallback + 1; i < blocks.length; i++) if (blocks[i] is AiToolCall) blocks[i] as AiToolCall];
  }
}

/// What the panel shows while an answer comes.
sealed class AiEvent {
  const AiEvent();
}

class AiTextDelta extends AiEvent {
  const AiTextDelta(this.text);
  final String text;
}

/// A piece of the model's thinking summary.
class AiThinkingDelta extends AiEvent {
  const AiThinkingDelta(this.text);
  final String text;
}

/// The model began a tool call: its name is known, its arguments still coming.
class AiToolCallStarted extends AiEvent {
  const AiToolCallStarted(this.id, this.name);
  final String id;
  final String name;
}

/// The answer is complete. Always the last event of a stream that did not fail.
class AiReplyDone extends AiEvent {
  const AiReplyDone(this.reply);
  final AiReply reply;
}

/// A model the person may pick, as the provider lists it.
class AiModelInfo {
  const AiModelInfo({required this.id, this.displayName, this.maxInputTokens, this.maxOutputTokens});

  final String id;
  final String? displayName;
  final int? maxInputTokens;
  final int? maxOutputTokens;

  String get shownName => displayName == null || displayName!.isEmpty ? id : displayName!;
}

/// One provider's client.
abstract class AiClient {
  AiProviderKind get kind;

  /// Streams one answer to [messages]: deltas as they come, then [AiReplyDone]. Throws
  /// [AiFailure] (as the stream's error) where no whole answer came. Cancelling the subscription
  /// ends the request.
  Stream<AiEvent> send({
    required String model,
    required String system,
    required List<AiMessage> messages,
    required List<AiToolSpec> tools,
  });

  /// The models the key may use. Throws [AiFailure].
  Future<List<AiModelInfo>> models();
}

/// Makes the client for a provider, its key and (a compatible service) its address.
typedef AiClientFactory = AiClient Function(AiProviderKind kind, {required String key, String? baseUrl});

// ── Failures ─────────────────────────────────────────────────────────

enum AiFailureKind {
  /// 401, 403: the key was refused, or may not do this.
  keyRefused,

  /// 404: no such model (or no such address on a compatible service).
  notFound,

  /// 400, 413, 422: the request was refused as it was.
  badRequest,

  /// 429, 529, and an overloaded error: too many requests, or the service is too busy, after retries.
  busy,

  /// 500 and up: the service failed, after retries.
  serviceDown,

  /// No connection, a TLS failure, or no answer in time, after retries.
  unreachable,

  /// The answer could not be read (not the format the provider speaks), or its stream ended early.
  badAnswer,

  /// The address of a compatible service is not one the app sends to (http to a public address).
  addressRefused,
}

/// A request that brought no whole answer. Its text never holds the key: the provider's own message
/// is scrubbed of it (and of what ReportScrub masks) before it is kept.
class AiFailure implements Exception, HasTypeName {
  const AiFailure(this.kind, {this.status, this.providerType, this.providerMessage, this.requestId, this.cause});

  final AiFailureKind kind;
  final int? status;

  /// The provider's error type (`overloaded_error`, `invalid_request_error`, ...).
  final String? providerType;

  /// The provider's words, scrubbed.
  final String? providerMessage;

  /// The provider's id for the request (`request-id`, `x-request-id`), for its support.
  final String? requestId;

  /// What failed underneath (a socket's error type), for Copy details.
  final String? cause;

  ErrorCode get code => switch (kind) {
        AiFailureKind.keyRefused => ErrorCodes.aiKeyRefused,
        AiFailureKind.notFound => ErrorCodes.aiModelNotFound,
        AiFailureKind.badRequest => ErrorCodes.aiRequestRefused,
        AiFailureKind.busy => ErrorCodes.aiBusy,
        AiFailureKind.serviceDown => ErrorCodes.aiServiceDown,
        AiFailureKind.unreachable => ErrorCodes.aiUnreachable,
        AiFailureKind.badAnswer => ErrorCodes.aiBadAnswer,
        AiFailureKind.addressRefused => ErrorCodes.aiAddressRefused,
      };

  @override
  String get typeName => 'AiFailure';

  @override
  String toString() {
    final parts = [
      kind.name,
      if (status != null) 'HTTP $status',
      ?providerType,
      if (requestId != null) 'request $requestId',
      if (cause != null) 'cause $cause',
      if (providerMessage != null) 'says: $providerMessage',
    ];
    return 'AiFailure(${parts.join(', ')})';
  }
}

/// What Copy details carries for [failure]: its code and what it means, the HTTP status, the
/// provider's error type, words and request id (each scrubbed of the key), and the app's last log lines,
/// scrubbed as every report is. Never the key: it is in no failure.
String aiFailureDetails(AiFailure failure, {required String where}) =>
    ErrorReport.build(what: '${failure.code.code} ${failure.code.title}', where: where, error: failure);

/// [text] with [key] (and anything ReportScrub masks) taken out, cut to 500 characters.
String aiScrub(String text, String key) {
  var t = text;
  if (key.length >= 4) t = t.replaceAll(key, '[key]');
  t = ReportScrub.scrub(t);
  return t.length > 500 ? '${t.substring(0, 500)}...' : t;
}

/// The failure an HTTP error answer stands for: its [status], and its body where it is the provider's
/// error JSON (Anthropic `{type: error, error: {type, message}}`, OpenAI `{error: {type, message, code}}`).
AiFailure aiFailureOf(int status, String body, Map<String, String> headers, {required String key}) {
  String? type;
  String? message;
  try {
    final json = jsonDecode(body);
    final error = json is Map ? json['error'] : null;
    if (error is Map) {
      type = error['type'] is String ? error['type'] as String : (error['code'] is String ? error['code'] as String : null);
      message = error['message'] is String ? error['message'] as String : null;
    }
  } catch (_) {}
  final kind = switch (status) {
    401 || 403 => AiFailureKind.keyRefused,
    404 => AiFailureKind.notFound,
    408 || 409 || 429 || 529 => AiFailureKind.busy,
    >= 500 => type == 'overloaded_error' ? AiFailureKind.busy : AiFailureKind.serviceDown,
    _ => AiFailureKind.badRequest,
  };
  return AiFailure(
    kind,
    status: status,
    providerType: type == null ? null : aiScrub(type, key),
    providerMessage: message == null ? null : aiScrub(message, key),
    requestId: headers['request-id'] ?? headers['x-request-id'],
  );
}

/// The failure an exception while sending stands for.
AiFailure aiFailureOfError(Object e) => switch (e) {
      AiFailure() => e,
      TimeoutException() => const AiFailure(AiFailureKind.unreachable, cause: 'TimeoutException'),
      HandshakeException() => const AiFailure(AiFailureKind.unreachable, cause: 'HandshakeException'),
      SocketException() => const AiFailure(AiFailureKind.unreachable, cause: 'SocketException'),
      http.ClientException() => const AiFailure(AiFailureKind.unreachable, cause: 'ClientException'),
      FormatException() => const AiFailure(AiFailureKind.badAnswer, cause: 'FormatException'),
      _ => AiFailure(AiFailureKind.unreachable, cause: e is HasTypeName ? e.typeName : 'error'),
    };

// ── Sending, with retries ────────────────────────────────────────────

/// How a client sends: its HTTP client, how long it waits, and how it waits between tries (tests
/// pass one that does not sleep).
class AiTransport {
  AiTransport({
    http.Client Function()? newClient,
    this.headersTimeout = const Duration(seconds: 60),
    this.idleTimeout = const Duration(seconds: 120),
    this.maxRetries = 2,
    Future<void> Function(Duration wait)? sleep,
    math.Random? random,
  })  : newClient = newClient ?? http.Client.new,
        sleep = sleep ?? Future<void>.delayed,
        _random = random ?? math.Random();

  final http.Client Function() newClient;

  /// How long the answer's status may take.
  final Duration headersTimeout;

  /// How long a stream may go without a byte (a provider pings to keep it open).
  final Duration idleTimeout;

  /// Tries after the first, for what may succeed when tried again.
  final int maxRetries;
  final Future<void> Function(Duration wait) sleep;
  final math.Random _random;

  /// The longest wait between tries, whatever the provider asks.
  static const maxWait = Duration(seconds: 60);

  /// Whether a failed answer of [status] is tried again: 408, 409, 429, 500 and up (529, overloaded,
  /// included), unless the provider says not to (`x-should-retry: false`). Never 400, 401, 403, 404.
  static bool retries(int status, Map<String, String> headers) {
    if (headers['x-should-retry'] == 'false') return false;
    return status == 408 || status == 409 || status == 429 || status >= 500;
  }

  /// How long to wait before try [attempt] (1 for the first retry): what `retry-after-ms` or
  /// `retry-after` asks (seconds or a date), at most [maxWait]; else half a second doubled each time,
  /// with a little jitter.
  Duration waitBefore(int attempt, Map<String, String>? headers, {DateTime? now}) {
    final ms = double.tryParse(headers?['retry-after-ms'] ?? '');
    if (ms != null && ms >= 0) return _capped(Duration(milliseconds: ms.round()));
    final after = headers?['retry-after'];
    if (after != null) {
      final seconds = double.tryParse(after);
      if (seconds != null && seconds >= 0) return _capped(Duration(milliseconds: (seconds * 1000).round()));
      try {
        final at = HttpDate.parse(after);
        final d = at.difference(now ?? DateTime.now());
        return _capped(d.isNegative ? Duration.zero : d);
      } catch (_) {}
    }
    final base = 500 * math.pow(2, attempt - 1);
    final jitter = 1 - 0.25 * _random.nextDouble();
    return _capped(Duration(milliseconds: (base * jitter).round()));
  }

  static Duration _capped(Duration d) => d > maxWait ? maxWait : d;

  /// What [send] throws once the request was given up ([send]'s `isCancelled`): nobody reads it.
  static const cancelled = AiFailure(AiFailureKind.unreachable, cause: 'cancelled');

  /// Sends what [build] makes (a new request for every try) with [client], trying again as
  /// [retries] says; an answer of 2xx is returned with its body still to read. Throws [AiFailure].
  ///
  /// Once [isCancelled] says the request was given up (the person stopped, its client closed), it is
  /// not tried again, and a wait between tries ends as soon as [whenCancelled] completes.
  Future<http.StreamedResponse> send(
    http.Client client,
    http.BaseRequest Function() build, {
    required String key,
    bool Function()? isCancelled,
    Future<void>? whenCancelled,
  }) async {
    bool stopped() => isCancelled?.call() ?? false;
    Future<void> wait(Duration d) => whenCancelled == null ? sleep(d) : Future.any([sleep(d), whenCancelled]);
    var attempt = 0;
    while (true) {
      if (stopped()) throw cancelled;
      http.StreamedResponse response;
      try {
        response = await client.send(build()).timeout(headersTimeout);
      } catch (e) {
        if (stopped()) throw cancelled;
        final failure = aiFailureOfError(e);
        if (failure.kind == AiFailureKind.unreachable && attempt < maxRetries) {
          attempt++;
          await wait(waitBefore(attempt, null));
          continue;
        }
        throw failure;
      }
      if (response.statusCode >= 200 && response.statusCode < 300) return response;
      final body = await _bodyOf(response);
      if (retries(response.statusCode, response.headers) && attempt < maxRetries && !stopped()) {
        attempt++;
        await wait(waitBefore(attempt, response.headers));
        continue;
      }
      throw aiFailureOf(response.statusCode, body, response.headers, key: key);
    }
  }

  /// At most 64 KB of an error answer's body.
  static Future<String> _bodyOf(http.StreamedResponse r) async {
    final bytes = <int>[];
    try {
      await for (final chunk in r.stream.timeout(const Duration(seconds: 20))) {
        bytes.addAll(chunk);
        if (bytes.length > 65536) break;
      }
    } catch (_) {}
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// A JSON GET (a model list), with retries. Throws [AiFailure].
  Future<Object?> getJson(Uri url, Map<String, String> headers, {required String key}) async {
    final client = newClient();
    try {
      final r = await send(client, () => http.Request('GET', url)..headers.addAll(headers), key: key);
      final text = await r.stream.bytesToString().timeout(idleTimeout);
      try {
        return jsonDecode(text);
      } on FormatException {
        throw const AiFailure(AiFailureKind.badAnswer, cause: 'FormatException');
      }
    } finally {
      client.close();
    }
  }
}

// ── Server-sent events ───────────────────────────────────────────────

/// One server-sent event: its name (null where it gave none) and its data lines joined.
class SseEvent {
  const SseEvent(this.event, this.data);

  final String? event;
  final String data;

  @override
  String toString() => 'SseEvent($event, $data)';
}

/// The events in [bytes], however the bytes were cut (in the middle of a line, of a character):
/// `event:` and `data:` fields, a blank line ending each event, `:` lines (comments) left out.
Stream<SseEvent> parseSse(Stream<List<int>> bytes) async* {
  String? event;
  final data = <String>[];
  await for (final line in bytes.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.isEmpty) {
      if (data.isNotEmpty || event != null) yield SseEvent(event, data.join('\n'));
      event = null;
      data.clear();
      continue;
    }
    if (line.startsWith(':')) continue;
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    if (field == 'event') {
      event = value;
    } else if (field == 'data') {
      data.add(value);
    }
  }
  if (data.isNotEmpty) yield SseEvent(event, data.join('\n'));
}

/// [stream] that fails with [AiFailureKind.unreachable] where nothing came for [idle].
Stream<T> aiIdleLimited<T>(Stream<T> stream, Duration idle) => stream.timeout(idle, onTimeout: (sink) {
      sink.addError(const AiFailure(AiFailureKind.unreachable, cause: 'TimeoutException'));
      sink.close();
    });
