import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/hosts/host_sign_ins.dart';

/// A host's other sign-ins (5.4), as they are read from its `sign_ins`
/// column and its other keys (`host_accounts`): the rules of
/// `readOtherSignIns`, what the column holds, and what a session is told to
/// sign in with.
void main() {
  /// [names]: the host names a user of its own (deploy), or [user] where
  /// given; [keyUser]: the default key's own user, where the reader has it.
  List<String> read({
    String? column,
    List<String> accounts = const [],
    String? d = 'ops',
    bool names = false,
    String? user,
    String? keyUser,
  }) =>
      [
        for (final s in readOtherSignIns(
          column: column,
          accounts: accounts,
          defaultKey: d,
          defaultUser: user ?? (names ? 'deploy' : null),
          defaultKeyUser: keyUser,
        ))
          s.username.isEmpty ? s.identityId : '${s.identityId} as ${s.username}',
      ];

  String column(List<HostSignIn> signIns) => encodeHostSignIns(signIns);

  group('what a host\'s other sign-ins are', () {
    test('no column: its other keys, each as its own user, exactly as before', () {
      expect(read(accounts: ['build', 'backup']), ['build', 'backup']);
      expect(read(accounts: []), isEmpty);
      // Whatever the table holds is what there is, as it was (a key that
      // is the default too is not judged here).
      expect(read(accounts: ['ops', 'build']), ['ops', 'build']);
    });

    test('a column lists them in its order, a key twice with two users, and the default key again', () {
      final c = column(const [HostSignIn('ops', 'postgres'), HostSignIn('build'), HostSignIn('build', 'release')]);
      expect(read(column: c, accounts: ['build'], names: true), ['ops as postgres', 'build', 'build as release']);
    });

    test('a key the host no longer lists is no sign-in: it was taken off where the column was not known', () {
      final c = column(const [HostSignIn('build', 'release'), HostSignIn('backup')]);
      expect(read(column: c, accounts: ['backup']), ['backup']);
      expect(read(column: c, accounts: []), isEmpty);
    });

    test('a key the host lists that the column does not name is one, as its own user, after the others', () {
      final c = column(const [HostSignIn('ops', 'postgres')]);
      expect(read(column: c, accounts: ['build']), ['ops as postgres', 'build']);
    });

    test('the default key with no user is the default itself, unless the host names a user', () {
      final c = column(const [HostSignIn('ops'), HostSignIn('ops', 'postgres')]);
      expect(read(column: c), ['ops as postgres']);
      expect(read(column: c, names: true), ['ops', 'ops as postgres'],
          reason: 'the default signs in as the host\'s user: the key\'s own user is another sign-in');
    });

    // Found in review: such an entry stood twice under Connect as.
    test('a sign-in that is the default over again is not another one: the default key as the user the host '
        'names', () {
      final c = column(const [HostSignIn('ops', 'deploy'), HostSignIn('ops', 'postgres'), HostSignIn('build', 'deploy')]);
      expect(read(column: c, accounts: ['build'], names: true), ['ops as postgres', 'build as deploy']);
      expect(read(column: c, accounts: ['build'], user: 'postgres'), ['ops as deploy', 'build as deploy']);
      expect(read(column: c, accounts: ['build']), ['ops as deploy', 'ops as postgres', 'build as deploy'],
          reason: 'the host names none: both are other users than the key\'s own, as far as is known here');
    });

    test('with the default key\'s own user known, a sign-in that comes to the default\'s user is the default too, '
        'as the editor refuses it: none named beside a host that names the key\'s own, and the key\'s own named '
        'beside a host that names none', () {
      final c = column(const [HostSignIn('ops'), HostSignIn('ops', 'root'), HostSignIn('ops', 'postgres')]);
      // The host names root, which is the key's own.
      expect(read(column: c, user: 'root', keyUser: 'root'), ['ops as postgres']);
      // The host names none: it signs in as root, the key's own.
      expect(read(column: c, keyUser: 'root'), ['ops as postgres']);
      // The host names deploy: the key as its own user, with none named or written out, is another sign-in.
      // (The two are one to the editor, which refuses the second; the reader keeps what is written.)
      expect(read(column: c, user: 'deploy', keyUser: 'root'), ['ops', 'ops as root', 'ops as postgres']);
      // The key's user not known (a key of a vault this device cannot see): only the names are compared.
      expect(read(column: c, user: 'root'), ['ops', 'ops as postgres']);
      // A key the host lists that is the default too, and no sign-in of its own.
      expect(read(column: '[]', accounts: ['ops', 'build'], user: 'root', keyUser: 'root'), ['build']);
    });

    test('whether a sign-in is the default over again', () {
      bool same(HostSignIn s, {String? user, String? keyUser}) =>
          isDefaultSignIn(s, defaultKey: 'ops', defaultUser: user, defaultKeyUser: keyUser);
      expect(same(const HostSignIn('ops')), isTrue);
      expect(same(const HostSignIn('ops'), user: ''), isTrue, reason: 'a user name taken away is none');
      expect(same(const HostSignIn('ops', 'deploy'), user: 'deploy'), isTrue);
      expect(same(const HostSignIn('ops', 'deploy'), user: ' deploy '), isTrue, reason: 'as the host\'s is read');
      expect(same(const HostSignIn('ops', 'deploy')), isFalse);
      expect(same(const HostSignIn('ops'), user: 'deploy'), isFalse);
      expect(same(const HostSignIn('build', 'deploy'), user: 'deploy'), isFalse, reason: 'another key');
      expect(same(const HostSignIn('ops', 'root'), keyUser: 'root'), isTrue);
      expect(same(const HostSignIn('ops'), user: 'root', keyUser: 'root'), isTrue);
      expect(same(const HostSignIn('ops', 'root'), user: 'deploy', keyUser: 'root'), isFalse);
      expect(same(const HostSignIn('ops'), keyUser: ''), isTrue, reason: 'a key with no user of its own');
    });

    test('a key that became the default keeps the sign-ins that name a user', () {
      final c = column(const [HostSignIn('build', 'release'), HostSignIn('build')]);
      expect(read(column: c, accounts: ['ops'], d: 'build'), ['build as release', 'ops']);
    });

    test('a column that cannot be read is no column', () {
      for (final bad in ['', 'nope', '{}', '[1]', '[{"user":"x"}]', '[{"key":""}]', '[{"key":"a\\nb"}]']) {
        expect(decodeHostSignIns(bad), isNull, reason: bad);
        expect(read(column: bad, accounts: ['build']), ['build'], reason: bad);
      }
      final many = column([for (var i = 0; i <= kMaxHostSignIns; i++) HostSignIn('k$i')]);
      expect(decodeHostSignIns(many), isNull);
      expect(decodeHostSignIns(column([for (var i = 0; i < kMaxHostSignIns; i++) HostSignIn('k$i')])), hasLength(64));
    });

    test('a user name that is none reads as the key\'s own user, never cut or cleaned', () {
      expect(decodeHostSignIns('[{"key":"ops","user":"dep\\nloy"}]'), [const HostSignIn('ops')]);
      expect(decodeHostSignIns('[{"key":"ops","user":"${'a' * 256}"}]'), [const HostSignIn('ops')]);
      expect(decodeHostSignIns('[{"key":"ops","user":" deploy "}]'), [const HostSignIn('ops', 'deploy')]);
      expect(decodeHostSignIns('[{"key":"ops","user":7}]'), [const HostSignIn('ops')]);
      // The same sign-in twice is one.
      expect(decodeHostSignIns('[{"key":"ops","user":"a"},{"key":"ops","user":"a"}]'), [const HostSignIn('ops', 'a')]);
    });
  });

  test('the column is the same text for the same list, with no user where there is none', () {
    expect(column(const [HostSignIn('ops', 'postgres'), HostSignIn('build')]),
        '[{"key":"ops","user":"postgres"},{"key":"build"}]');
    expect(column(const []), '[]');
    expect(hostSignInsColumn('[ {"user":"postgres","key":"ops"} ]'), '[{"key":"ops","user":"postgres"}]');
    expect(hostSignInsColumn('x'), isNull);
    expect(hostSignInsColumn(null), isNull);
  });

  test('the other keys of a list: each once, in order, never the default', () {
    const list = [HostSignIn('ops', 'postgres'), HostSignIn('build'), HostSignIn('build', 'release'), HostSignIn('b')];
    expect(otherKeysOf(list, 'ops'), ['build', 'b']);
  });

  test('the column is needed only for what a plain list of keys cannot say', () {
    expect(signInsNeedColumn(const [HostSignIn('build'), HostSignIn('backup')], 'ops'), isFalse);
    expect(signInsNeedColumn(const [], 'ops'), isFalse);
    expect(signInsNeedColumn(const [HostSignIn('build', 'release')], 'ops'), isTrue);
    expect(signInsNeedColumn(const [HostSignIn('ops')], 'ops'), isTrue);
    expect(signInsNeedColumn(const [HostSignIn('build'), HostSignIn('build')], 'ops'), isTrue);
  });

  group('what a session is told to sign in with', () {
    test('a sign-in with no user of its own is its key\'s id, as before; one with a user names it', () {
      expect(const HostSignIn('k-1').token, 'k-1');
      expect(const HostSignIn('k-1', 'postgres').token, 'k-1\npostgres');
      expect(HostSignIn.tryFromToken('k-1'), const HostSignIn('k-1'));
      expect(HostSignIn.tryFromToken('k-1\npostgres'), const HostSignIn('k-1', 'postgres'));
    });

    // Found in review: such a token read as its key alone, which on the default key is the default sign-in.
    test('a token that cannot be read names no sign-in, never its key alone', () {
      for (final bad in [
        '',
        'k-1\n',
        '\npostgres',
        'k-1\npost\u0007gres',
        'k-1\npost\ngres',
        'k-1\n${'a' * 256}',
        'k-1\n postgres',
        'k-1\npostgres ',
      ]) {
        expect(HostSignIn.tryFromToken(bad), isNull, reason: '${bad.length} characters');
      }
      expect(HostSignIn.tryFromToken('k-1\n${'a' * 255}'), HostSignIn('k-1', 'a' * 255));
    });

    test('the default sign-in itself is no other account', () {
      String? beside(String? asked, {String? hostUser}) =>
          accountBesideDefault(asked, defaultKey: 'ops', hostUser: hostUser);
      expect(beside(null), isNull);
      expect(beside('ops'), isNull);
      expect(beside('build'), 'build');
      expect(beside('ops\npostgres'), 'ops\npostgres');
      expect(beside('ops\ndeploy', hostUser: 'deploy'), isNull);
      expect(beside('ops', hostUser: 'deploy'), 'ops', reason: 'the key as its own user, beside the default');
      expect(beside('ops', hostUser: ''), isNull, reason: 'a user name taken away is none');
      // One that cannot be read is not the default: it is passed on as it is, and refused as a sign-in the
      // host does not have.
      for (final bad in ['ops\n', 'ops\nde\u0007ploy', 'ops\n${'a' * 256}']) {
        expect(beside(bad), bad);
        expect(beside(bad, hostUser: 'deploy'), bad);
      }
    });
  });

  test('keys are named again where a host goes: one with no name there is dropped, two that meet are one', () {
    final c = column(const [HostSignIn('a', 'x'), HostSignIn('b', 'x'), HostSignIn('c')]);
    expect(remapSignInKeys(c, (k) => {'a': 'A', 'b': 'A'}[k]), column(const [HostSignIn('A', 'x')]));
    expect(remapSignInKeys(null, (k) => k), isNull);
    expect(remapSignInKeys('nope', (k) => k), isNull);
  });

  test('a sign-in signs in as its own user, else as its key\'s', () {
    expect(signInUserOf(const HostSignIn('ops', 'postgres'), 'root'), 'postgres');
    expect(signInUserOf(const HostSignIn('ops'), 'root'), 'root');
    expect(signInUserOf(const HostSignIn('ops'), ''), '');
  });
}
