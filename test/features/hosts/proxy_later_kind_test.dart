import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/hosts/proxy_setting.dart';
import 'package:zestssh/features/networks/engine/connection_resolver.dart';

/// A proxy of a kind a later version made (5.0): kept as it came from sync
/// and a team's record, so that a connection refuses the host (ZS-1028)
/// instead of dialling it directly, while a known kind that does not read is
/// still none.
void main() {
  const later = '{"type":"quic-relay","host":"relay.example"}';

  test('a later kind is kept as it came; a known kind that does not read is none', () {
    expect(ProxySetting.isOfLaterKind(later), isTrue);
    expect(ProxySetting.keepFromOutside(later), later);
    expect(ProxySetting.keepFromOutside('{"type":"command","command":"nc %h %p | sh"}'), isNull);
    expect(ProxySetting.keepFromOutside('{"type":"socks5","host":"-oProxyCommand=x"}'), isNull);
    expect(ProxySetting.keepFromOutside('not json'), isNull);
    expect(ProxySetting.keepFromOutside('{"host":"relay.example"}'), isNull, reason: 'no kind at all');
    expect(ProxySetting.keepFromOutside(42), isNull);
    expect(ProxySetting.keepFromOutside('{"type":"none"}'), '{"type":"none"}');
  });

  test('a later kind past the length kept is none', () {
    final long = '{"type":"quic-relay","host":"${'a' * ProxySetting.maxUnreadableLength}"}';
    expect(ProxySetting.isOfLaterKind(long), isFalse);
    expect(ProxySetting.keepFromOutside(long), isNull);
  });

  test("a team's record keeps a later kind as it came, and never a command", () {
    expect(ProxySetting.forTeam(later), later);
    expect(ProxySetting.forTeam(const ProxySetting(kind: ProxyKind.command, command: 'nc %h %p').encode()), isNull);
  });

  test('a host with a later kind is refused, not dialled directly', () {
    expect(ConnectionResolver.effectiveProxy(later, null)?.unreadable, isTrue);
    expect(ConnectionResolver.effectiveProxy(later, ProxySetting.none.encode()), isNull,
        reason: "a network rule's None still stands");
  });
}
