// SPDX-License-Identifier: MIT
import 'package:zest_ssh_core/dartssh2.dart';

import 'package:test/test.dart';

void main() {
  test('SSHPem.decode works', () {
    final pem = SSHPem.decode(r'''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACBZnnnYZjFQ7Zt0gMyJ2YYmDINTucLFWY81/Wuv2aOIpAAAAKBQ6gOSUOoD
kgAAAAtzc2gtZWQyNTUxOQAAACBZnnnYZjFQ7Zt0gMyJ2YYmDINTucLFWY81/Wuv2aOIpA
AAAEAP8fq0hjlR3jhL7pg+26PSaMiC1V/RrinVbo/4eBMRNFmeedhmMVDtm3SAzInZhiYM
g1O5wsVZjzX9a6/Zo4ikAAAAGWpmb3V0dHNAVVNBSkZPVVRUU00ubG9jYWwBAgME
-----END OPENSSH PRIVATE KEY-----''');

    expect(pem.type, 'OPENSSH PRIVATE KEY');
  });

  test('SSHPem.decode works with crlf not just lf', () {
    final pem = SSHPem.decode('-----BEGIN OPENSSH PRIVATE KEY-----\r\n'
        'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW\r\n'
        'QyNTUxOQAAACBZnnnYZjFQ7Zt0gMyJ2YYmDINTucLFWY81/Wuv2aOIpAAAAKBQ6gOSUOoD\r\n'
        'kgAAAAtzc2gtZWQyNTUxOQAAACBZnnnYZjFQ7Zt0gMyJ2YYmDINTucLFWY81/Wuv2aOIpA\r\n'
        'AAAEAP8fq0hjlR3jhL7pg+26PSaMiC1V/RrinVbo/4eBMRNFmeedhmMVDtm3SAzInZhiYM\r\n'
        'g1O5wsVZjzX9a6/Zo4ikAAAAGWpmb3V0dHNAVVNBSkZPVVRUU00ubG9jYWwBAgME\r\n'
        '-----END OPENSSH PRIVATE KEY-----\r\n');

    expect(pem.type, 'OPENSSH PRIVATE KEY');
  });

  test('SSHPem.decode can parse header', () {
    final pem = SSHPem.decode(r'''-----BEGIN OPENSSH PRIVATE KEY-----
Header1: Value1
Header2: Value2
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACBZnnnYZjFQ7Zt0gMyJ2YYmDINTucLFWY81/Wuv2aOIpAAAAKBQ6gOSUOoD
kgAAAAtzc2gtZWQyNTUxOQAAACBZnnnYZjFQ7Zt0gMyJ2YYmDINTucLFWY81/Wuv2aOIpA
AAAEAP8fq0hjlR3jhL7pg+26PSaMiC1V/RrinVbo/4eBMRNFmeedhmMVDtm3SAzInZhiYM
g1O5wsVZjzX9a6/Zo4ikAAAAGWpmb3V0dHNAVVNBSkZPVVRUU00ubG9jYWwBAgME
-----END OPENSSH PRIVATE KEY-----''');

    expect(pem.headers, {
      'Header1': 'Value1',
      'Header2': 'Value2',
    });
  });

  test('SSHPem.decode throws on invalid PEM', () {
    expect(() => SSHPem.decode(''), throwsA(isA<FormatException>()));
  });

  test('SSHPem.decode keeps a header value that holds colons, and encode writes the headers back', () {
    final text = ['-----BEGIN RSA PRIVATE KEY-----', 'Proc-Type: 4,ENCRYPTED', 'Comment: made at 12:30:45 on host: db-01',
      'DEK-Info: AES-128-CBC,FB1AD0F158BF11B3E14A5331C6D14A6D', '', 'AAECAwQFBgcICQoLDA0ODw==', '-----END RSA PRIVATE KEY-----', ''].join(String.fromCharCode(10));
    final pem = SSHPem.decode(text);
    expect(pem.headers['Comment'], 'made at 12:30:45 on host: db-01');
    expect(pem.headers['DEK-Info'], 'AES-128-CBC,FB1AD0F158BF11B3E14A5331C6D14A6D');
    final again = SSHPem.decode(pem.encode());
    expect(again.headers, pem.headers, reason: 'an encrypted legacy key keeps its headers through a round trip');
    expect(again.content, pem.content);
    expect(again.type, 'RSA PRIVATE KEY');
  });

}
