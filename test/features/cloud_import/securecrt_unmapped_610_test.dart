import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/features/cloud_import/csv/other_app_hosts.dart';
import 'package:zestssh/features/cloud_import/securecrt_import.dart';

/// The review of a SecureCRT import lists the session settings it leaves
/// untouched. Port forwards, logon actions, the terminal's emulation, colors
/// and font and the log file were left out of that list, as if they came in,
/// and no host the import makes has any of them: a person was told a tunnel
/// came in that did not. The ports of SFTP and FTPS, which do come in, were
/// listed as left out.
void main() {
  const ini = 'S:"Protocol Name"=SSH2\r\n'
      'S:"Hostname"=web-01.example.com\r\n'
      'D:"[SSH2] Port"=00000016\r\n'
      'D:"[SFTP] Port"=00000016\r\n'
      'D:"[FTPS] Port"=00000015\r\n'
      'S:"Emulation"=Xterm\r\n'
      'S:"Color Scheme"=Solarized\r\n'
      'S:"Normal Font V2"=Consolas,-12,0\r\n'
      'S:"Log Filename V2"=C:\\logs\\%S.log\r\n'
      'Z:"Port Forward Table V2"=00000001\r\n'
      ' db,127.0.0.1,5432,0,db.internal,5432\r\n'
      'Z:"Login Script V3"=00000002\r\n'
      ' E:#\r\n'
      ' S:show version\r\n';

  test('what a SecureCRT import does not bring in is said to be left untouched', () {
    final session = parseSecureCrtExport(ini).sessions.single;
    expect(
      session.unmappedFields,
      containsAll(['Emulation', 'Color Scheme', 'Normal Font V2', 'Log Filename V2', 'Port Forward Table V2', 'Login Script V3']),
    );
    expect(session.unmappedFields, isNot(anyOf(contains('[SFTP] Port'), contains('[FTPS] Port'))));
    // (Nothing of them is on the host that comes in.)
    final row = readSecureCrtHosts(ini).rows.single;
    expect(row.note, isNull);
  });
}
