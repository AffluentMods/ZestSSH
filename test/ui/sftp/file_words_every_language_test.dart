import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/l10n/generated/app_localizations.dart';

/// Two sentences about a host's files that every language says its own way (they were checked in the
/// tests of the phone's own one-pane browser, which is gone; the sentences are not):
/// where a file saved on an iPhone or an iPad went, said of a file a host's sz sent, and that a file
/// could not be opened, said by the editor.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  test('the place named on an iPhone is the ZestSSH folder in every language (the Files app by the name iOS gives '
      'it there)', () {
    expect(en.sftpPlaceIosFiles, contains('Files'));
    for (final locale in AppLocalizations.supportedLocales) {
      expect(lookupAppLocalizations(locale).sftpPlaceIosFiles, contains('ZestSSH'), reason: '$locale');
    }
  });

  test('a file that could not be opened: every language says it its own way, with why', () {
    for (final locale in AppLocalizations.supportedLocales) {
      if (locale.languageCode == 'en') continue;
      final t = lookupAppLocalizations(locale);
      expect(t.sftpNotOpened('x'), isNot(en.sftpNotOpened('x')), reason: '$locale');
      expect(t.sftpNotOpened('x'), contains('x'));
    }
  });
}
