// A host's own user name (5.4): what it takes, what its column keeps, and
// the one order every sign-in takes its user in ([signInUsername]).
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/database/daos/connections_dao.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/hosts/sign_in_username.dart';

Connection _host({String? username, String? identityId}) {
  final at = DateTime.utc(2026);
  return Connection(
    id: 'h1',
    label: 'web-01',
    host: '192.0.2.10',
    port: 22,
    identityId: identityId,
    username: username,
    colorIndex: 0,
    protocol: 'ssh',
    zlibCompression: false,
    keepAliveSeconds: 0,
    envVars: '',
    forwardAgent: false,
    compatibilityMode: false,
    sortOrder: 0,
    sizeTier: 1,
    pinned: false,
    monitored: false,
    createdAt: at,
    updatedAt: at,
  );
}

Identity _key(String username) => Identity(
      id: 'k1',
      label: 'key',
      username: username,
      authMethod: 'publicKey',
      colorIndex: 0,
      isDefault: false,
      allowUnattended: false,
      usesAgent: false,
      passwordAfterKey: false,
      createdAt: DateTime.utc(2026),
    );

void main() {
  group('what a host user name takes', () {
    test('trimmed; empty, blank and what is no text are none', () {
      expect(sanitizeHostUsername('  deploy '), 'deploy');
      expect(sanitizeHostUsername('deploy'), 'deploy');
      expect(sanitizeHostUsername(r'CORP\alex'), r'CORP\alex');
      expect(sanitizeHostUsername('alex@corp.example'), 'alex@corp.example');
      expect(sanitizeHostUsername(''), isNull);
      expect(sanitizeHostUsername('   '), isNull);
      expect(sanitizeHostUsername(null), isNull);
      expect(sanitizeHostUsername(7), isNull);
      expect(sanitizeHostUsername(['deploy']), isNull);
    });

    test('at most 255 characters: a longer one is refused whole, never cut', () {
      expect(sanitizeHostUsername('a' * 255), 'a' * 255);
      expect(sanitizeHostUsername('a' * 256), isNull);
      // Counted after the blanks around it are gone.
      expect(sanitizeHostUsername(' ${'a' * 255} '), 'a' * 255);
    });

    test('no control character and no line end: refused whole, never cleaned', () {
      for (final bad in ['dep\nloy', 'deploy\r\nroot', 'dep\tloy', 'dep\x00loy', 'dep\x1bloy', 'dep\x7floy', 'dep\u0085loy']) {
        expect(sanitizeHostUsername(bad), isNull, reason: bad.codeUnits.toString());
        expect(hostUsernameHasControl(bad), isTrue);
      }
      // A line end at the very end is a blank around it: trimmed.
      expect(sanitizeHostUsername('deploy\n'), 'deploy');
      expect(hostUsernameHasControl('deploy'), isFalse);
    });
  });

  group('what the column keeps', () {
    test('from outside: a name, the empty text for one taken away, null for anything else', () {
      expect(hostUsernameColumn(' deploy '), 'deploy');
      expect(hostUsernameColumn(''), kHostUsernameTakenAway);
      expect(hostUsernameColumn('  '), kHostUsernameTakenAway);
      expect(hostUsernameColumn(null), isNull);
      expect(hostUsernameColumn('dep\nloy'), isNull);
      expect(hostUsernameColumn('a' * 256), isNull);
      expect(hostUsernameColumn(3), isNull);
    });

    test('from a form: empty on a host that never had one stays null; on one that had, it is taken away', () {
      expect(hostUsernameToKeep('deploy', null), 'deploy');
      expect(hostUsernameToKeep(' deploy ', 'root'), 'deploy');
      expect(hostUsernameToKeep('', null), isNull, reason: 'never had one: travels as before the column');
      expect(hostUsernameToKeep(null, null), isNull);
      expect(hostUsernameToKeep('', 'deploy'), '', reason: 'taken away, so that it travels');
      expect(hostUsernameToKeep(null, 'deploy'), '');
      expect(hostUsernameToKeep('', ''), '', reason: 'taken away before: still that');
    });

    test('a host reads as naming a user only where the column holds a name', () {
      expect(hostUsernameOf(_host(username: 'deploy')), 'deploy');
      expect(hostUsernameOf(_host()), isNull);
      expect(hostUsernameOf(_host(username: '')), isNull, reason: 'taken away');
      expect(hostUsernameOf(_host(username: 'dep\nloy')), isNull, reason: 'never used as it is');
    });
  });

  group('the order a sign-in takes its user in', () {
    test('every level, in order: each wins over all below it, and loses to the one above', () {
      // Lowest first; each step adds the level above and it wins.
      expect(signInUsername(fallback: 'root'), 'root');
      expect(signInUsername(typed: 'typed', fallback: 'root'), 'typed');
      expect(signInUsername(key: 'key', typed: 'typed', fallback: 'root'), 'key');
      expect(signInUsername(host: 'host', key: 'key', typed: 'typed', fallback: 'root'), 'host');
      expect(signInUsername(networkRule: 'rule', host: 'host', key: 'key', typed: 'typed', fallback: 'root'), 'rule');
      expect(
          signInUsername(
              chosenAccount: 'account', networkRule: 'rule', host: 'host', key: 'key', typed: 'typed', fallback: 'root'),
          'account');
    });

    test('each level alone is taken', () {
      expect(signInUsername(chosenAccount: 'account'), 'account');
      expect(signInUsername(networkRule: 'rule'), 'rule');
      expect(signInUsername(host: 'host'), 'host');
      expect(signInUsername(key: 'key'), 'key');
      expect(signInUsername(typed: 'typed'), 'typed');
      expect(signInUsername(), '');
    });

    test('pairs that matter: the host over its key and over a typed name; a rule and an account over the host', () {
      expect(signInUsername(host: 'deploy', key: 'root'), 'deploy');
      expect(signInUsername(host: 'deploy', typed: 'alex', fallback: 'root'), 'deploy');
      expect(signInUsername(networkRule: 'vpn-user', host: 'deploy', key: 'root'), 'vpn-user');
      expect(signInUsername(chosenAccount: 'alex', host: 'deploy', key: 'alex'), 'alex');
      expect(signInUsername(chosenAccount: 'alex', networkRule: 'vpn-user', key: 'alex'), 'alex',
          reason: 'an account chosen for the session signs in as its own user on any network, as before');
    });

    test('a host with no user name of its own signs in exactly as before the column', () {
      for (final none in [null, '', '   ']) {
        expect(signInUsername(host: none, key: 'root', typed: 'alex', fallback: 'ubuntu'), 'root');
        expect(signInUsername(host: none, typed: 'alex', fallback: 'ubuntu'), 'alex');
        expect(signInUsername(host: none, fallback: 'ubuntu'), 'ubuntu');
        expect(signInUsername(networkRule: 'vpn-user', host: none, key: 'root'), 'vpn-user');
      }
    });

    test('an empty rule name and an unusable host name are passed over; an empty key name still counts', () {
      expect(signInUsername(networkRule: '', host: 'deploy', key: 'root'), 'deploy');
      expect(signInUsername(host: 'dep\nloy', key: 'root'), 'root');
      expect(signInUsername(host: 'a' * 256, key: 'root'), 'root');
      expect(signInUsername(host: ' deploy ', key: 'root'), 'deploy', reason: 'used trimmed');
      // As before the column: a key with no user name signs in with none.
      expect(signInUsername(key: '', typed: 'alex', fallback: 'root'), '');
      expect(signInUsername(chosenAccount: '', host: 'deploy', key: ''), '');
    });
  });

  group('what a saved host is shown as', () {
    test("its own user name, else its key's, else none", () {
      expect(savedHostUser(_host(username: 'deploy'), 'root'), 'deploy');
      expect(savedHostUser(_host(username: 'deploy'), null), 'deploy');
      expect(savedHostUser(_host(), 'root'), 'root');
      expect(savedHostUser(_host(username: ''), 'root'), 'root');
      expect(savedHostUser(_host(), null), isNull);
    });

    test('a host with its details says the same', () {
      expect(ConnectionWithDetails(connection: _host(username: 'deploy', identityId: 'k1'), identity: _key('root')).signInUser,
          'deploy');
      expect(ConnectionWithDetails(connection: _host(identityId: 'k1'), identity: _key('root')).signInUser, 'root');
      expect(ConnectionWithDetails(connection: _host()).signInUser, isNull);
    });
  });
}
