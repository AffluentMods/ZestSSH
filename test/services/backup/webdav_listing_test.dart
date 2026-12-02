import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zestssh/services/backup/webdav_destination.dart';

/// A WebDAV backup place answering a listing with [xml].
WebDavBackupDestination _place(String xml) => WebDavBackupDestination(
      serverUrl: 'https://dav.example.com/remote.php/dav',
      username: 'demo',
      password: 'demo-pass',
      client: MockClient((request) async => http.Response(xml, 207)),
    );

const _modified = 'Mon, 23 Nov 2026 10:15:00 GMT';

String _entry(String p, String name, {String? modified = _modified, String attrs = ''}) => '''
<${p}response$attrs>
  <${p}href>/remote.php/dav/ZestSSH/backups/$name</${p}href>
  <${p}propstat><${p}prop>
    <${p}getcontentlength>2048</${p}getcontentlength>
    ${modified == null ? '' : '<${p}getlastmodified>$modified</${p}getlastmodified>'}
  </${p}prop><${p}status>HTTP/1.1 200 OK</${p}status></${p}propstat>
</${p}response>''';

/// Listing a WebDAV backup place, as servers answer it. Only `<d:response>` and `<D:response>` with
/// no attributes were read, so a server using another prefix, the default namespace, or attributes
/// on the element listed nothing; and a date that was missing or not in the HTTP form threw, which
/// ended the listing and the clearing of old automatic backups with it. Reading the answer had no
/// time and no size of its own: only the headers had a time.
void main() {
  tearDown(() {
    webDavAnswerBase = const Duration(seconds: 30);
    webDavBodyLimit = webDavBodyLimitDefault;
  });

  test('the default namespace is read', () async {
    final listed = await _place('<?xml version="1.0"?><multistatus xmlns="DAV:">'
            '${_entry('', 'zestssh_auto_20261123T101500.zest')}</multistatus>')
        .listBackups();
    expect(listed.map((b) => b.filename), ['zestssh_auto_20261123T101500.zest']);
    expect(listed.single.sizeBytes, 2048);
    expect(listed.single.createdAt, HttpDate.parse(_modified));
  });

  test('any prefix bound to DAV:, with attributes on the elements, is read', () async {
    final listed = await _place('<?xml version="1.0"?><ns0:multistatus xmlns:ns0="DAV:" xmlns:oc="http://owncloud.org/ns">'
            '${_entry('ns0:', 'a.zest', attrs: ' xmlns:lp1="DAV:"')}'
            '${_entry('ns0:', 'b.zest')}</ns0:multistatus>')
        .listBackups();
    expect(listed.map((b) => b.filename).toSet(), {'a.zest', 'b.zest'});
  });

  test('a prefix bound to another namespace is not taken for DAV:', () async {
    final listed = await _place('<?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:x="urn:example">'
            '${_entry('d:', 'kept.zest')}'
            '<x:response><x:href>/remote.php/dav/ZestSSH/backups/other.zest</x:href></x:response>'
            '</d:multistatus>')
        .listBackups();
    expect(listed.map((b) => b.filename), ['kept.zest']);
  });

  test('a date that is missing or not in the HTTP form leaves the entry undated, and the rest are read',
      () async {
    final listed = await _place('<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">'
            '${_entry('d:', 'dated.zest')}'
            '${_entry('d:', 'missing.zest', modified: null)}'
            '${_entry('d:', 'iso.zest', modified: '2026-11-22T08:00:00Z')}'
            '${_entry('d:', 'garbled.zest', modified: 'yesterday-ish')}'
            '</d:multistatus>')
        .listBackups();
    final byName = {for (final b in listed) b.filename: b.createdAt};
    expect(byName.keys.toSet(), {'dated.zest', 'missing.zest', 'iso.zest', 'garbled.zest'});
    expect(byName['dated.zest'], HttpDate.parse(_modified));
    expect(byName['iso.zest'], DateTime.utc(2026, 11, 22, 8));
    expect(byName['missing.zest'], isNull);
    expect(byName['garbled.zest'], isNull);
    expect(listed.first.filename, 'dated.zest', reason: 'newest first, the undated last');
    expect(listed.last.createdAt, isNull);
  });

  test('an answer larger than the most it reads fails, and is not read to its end', () async {
    webDavBodyLimit = 1024;
    var sent = 0;
    final place = WebDavBackupDestination(
      serverUrl: 'https://dav.example.com',
      username: 'demo',
      password: 'demo-pass',
      client: MockClient.streaming((request, _) async {
        // Chunked: no length said, so only what is read can tell.
        final body = Stream<List<int>>.periodic(const Duration(milliseconds: 1), (_) {
          sent++;
          return utf8.encode('x' * 256);
        }).take(10000);
        return http.StreamedResponse(body, 207);
      }),
    );
    await expectLater(place.listBackups(), throwsA(isA<HttpException>()));
    expect(sent, lessThan(100));
  });

  test('an answer that says it is larger than the most it reads fails before it is read', () async {
    webDavBodyLimit = 1024;
    final place = WebDavBackupDestination(
      serverUrl: 'https://dav.example.com',
      username: 'demo',
      password: 'demo-pass',
      client: MockClient.streaming((request, _) async =>
          http.StreamedResponse(const Stream<List<int>>.empty(), 200, contentLength: 1 << 30)),
    );
    final dir = await Directory.systemTemp.createTemp('webdav_cap_');
    addTearDown(() => dir.delete(recursive: true));
    await expectLater(place.downloadBackup('a.zest', '${dir.path}/a.zest'), throwsA(isA<HttpException>()));
  });

  test('a server that sends the headers and then nothing fails the request in its time', () async {
    webDavAnswerBase = const Duration(milliseconds: 100);
    final place = WebDavBackupDestination(
      serverUrl: 'https://dav.example.com',
      username: 'demo',
      password: 'demo-pass',
      client: MockClient.streaming((request, _) async =>
          http.StreamedResponse(StreamController<List<int>>().stream, 207)),
    );
    final at = DateTime.now();
    await expectLater(place.listBackups(), throwsA(isA<TimeoutException>()));
    expect(DateTime.now().difference(at), lessThan(const Duration(seconds: 5)));
  });
}
