import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/host_cas/host_ca_patterns.dart';

/// The hosts a trusted host certificate authority vouches for, matched as
/// OpenSSH matches the patterns of an @cert-authority line (match.c): `*` and
/// `?`, a `!` pattern that leaves a host out whatever else matches, either
/// case, and `[name]:port` for a port other than 22.
void main() {
  bool covers(String patterns, String host, [int port = 22]) => hostCaPatternsCover(patterns, host, port);

  test('a wildcard covers the names under it, and not the domain itself', () {
    expect(covers('*.corp.example', 'web-01.corp.example'), isTrue);
    expect(covers('*.corp.example', 'a.b.corp.example'), isTrue, reason: '* is any run, dots too');
    expect(covers('*.corp.example', 'corp.example'), isFalse);
    expect(covers('*.corp.example', 'web-01.corp.example.evil'), isFalse, reason: 'the whole name is matched');
    expect(covers('*.corp.example', 'evilcorp.example'), isFalse);
  });

  test('? is one character', () {
    expect(covers('web-0?.corp.example', 'web-01.corp.example'), isTrue);
    expect(covers('web-0?.corp.example', 'web-010.corp.example'), isFalse);
    expect(covers('web-0?.corp.example', 'web-0.corp.example'), isFalse);
  });

  test('a negated pattern leaves a host out, wherever it stands', () {
    const p = '*.corp.example,!bastion.corp.example';
    expect(covers(p, 'web-01.corp.example'), isTrue);
    expect(covers(p, 'bastion.corp.example'), isFalse);
    expect(covers('!bastion.corp.example,*.corp.example', 'bastion.corp.example'), isFalse);
  });

  test('only negated patterns cover nothing', () {
    expect(covers('!bastion.corp.example', 'web-01.corp.example'), isFalse);
  });

  test('letters match either case; the name is held as a host name is', () {
    expect(covers('*.CORP.example', 'Web-01.corp.EXAMPLE'), isTrue);
    expect(covers('*.corp.example', 'web-01.corp.example.'), isTrue, reason: 'a trailing dot');
  });

  test('an address, and an IPv6 address with its brackets', () {
    expect(covers('10.50.0.*', '10.50.0.10'), isTrue);
    expect(covers('10.50.0.*', '192.168.20.10'), isFalse);
    expect(covers('fd00::*', '[fd00::10]'), isTrue);
  });

  test('another port than 22 is matched as [name]:port, as OpenSSH looks it up', () {
    expect(covers('*.corp.example', 'web-01.corp.example', 2222), isFalse);
    expect(covers('[*.corp.example]:2222', 'web-01.corp.example', 2222), isTrue);
    expect(covers('[*.corp.example]:2222', 'web-01.corp.example'), isFalse);
    expect(covers('[*.corp.example]:*', 'web-01.corp.example', 8022), isTrue);
  });

  test('spaces around the commas are left out; empty patterns are passed over', () {
    expect(covers(' web.corp.example , ,db.corp.example ', 'db.corp.example'), isTrue);
    expect(tidyHostCaPatterns(' *.corp.example , !bastion.corp.example, '), '*.corp.example,!bastion.corp.example');
  });

  test('what cannot be saved', () {
    expect(hostCaPatternsProblem(''), HostCaPatternsProblem.empty);
    expect(hostCaPatternsProblem(' , '), HostCaPatternsProblem.empty);
    expect(hostCaPatternsProblem('web corp.example'), HostCaPatternsProblem.blank);
    expect(hostCaPatternsProblem('!bastion.corp.example'), HostCaPatternsProblem.onlyNegated);
    expect(hostCaPatternsProblem('!'), HostCaPatternsProblem.onlyNegated);
    expect(hostCaPatternsProblem('*.corp.example,!bastion.corp.example'), isNull);
    expect(hostCaPatternsProblem('*'), isNull, reason: 'every host, as OpenSSH allows');
  });

  test('the glob itself', () {
    expect(globMatches('', '*'), isTrue);
    expect(globMatches('abc', '*'), isTrue);
    expect(globMatches('abc', 'a*c'), isTrue);
    expect(globMatches('abc', 'a*b'), isFalse);
    expect(globMatches('aXbYc', 'a*b*c'), isTrue);
    expect(globMatches('ab', 'a?b'), isFalse);
    expect(globMatches('abc', '***'), isTrue);
    expect(globMatches('', ''), isTrue);
    expect(globMatches('a', ''), isFalse);
  });
}
