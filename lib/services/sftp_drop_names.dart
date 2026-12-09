import 'package:zestssh/services/local_case_sensitivity.dart';
import 'package:zestssh/ui/screens/sftp/widgets/overwrite_conflict_dialog.dart' show uniqueRenameFor;
import 'package:zestssh/ui/screens/sftp/widgets/pane_file_source.dart' show LocalPaneFileSource, PaneFileSource;

/// The destination paths one drop (one transfer of files and folders between
/// the two panes) has given out, so that no two of its files are written to
/// one place.
///
/// Two names of the source can come to one name at the destination: a
/// server's `a:b` and `a_b` on Windows, `x` and `x.`, a name with a control
/// character and the same without it (safeChildName), and plain `Makefile`
/// and `makefile` where the destination's folder takes them for one name. The
/// files of a drop are written three at a time, so the first is not on the
/// disk yet when the second is looked at, and inside a folder the drop itself
/// just made nothing was looked at: the second replaced the first with no
/// question, and both wrote to one part file at once (found in a security
/// audit). The phone's batch download keeps such a set too.
///
/// A second claim of a path keeps both: it gets a name of its own, as "Keep
/// both" gives one, that neither the drop has given out nor the destination
/// holds.
class DropDestinationNames {
  /// [caseInsensitive]: the destination takes `A` and `a` for one name.
  /// [caseInsensitiveIn], where given, asks it of each folder instead, once
  /// per folder for the drop (5.3: this computer's disk was taken for one
  /// that ignores case on Windows and macOS alone, yet a folder there can
  /// tell `A` from `a`, and a disk elsewhere can ignore case). A folder whose
  /// answer fails is taken to ignore case, the safe side.
  DropDestinationNames({this.caseInsensitive = false, this.caseInsensitiveIn});

  /// The set for a drop onto [destination]: whether `A` and `a` are one
  /// name is asked of each folder of this computer it writes to; a host is
  /// taken at its word (its paths are told apart by case).
  factory DropDestinationNames.forDestination(PaneFileSource destination) => DropDestinationNames(
      caseInsensitiveIn: destination is LocalPaneFileSource ? localFolderIgnoresCase : null);

  final bool caseInsensitive;
  final Future<bool> Function(String dir)? caseInsensitiveIn;

  final _folders = <String, Future<bool>>{};

  /// Each place given out, by its name in lower case: the exact path, and
  /// whether its folder ignores case.
  final _taken = <String, List<({String path, bool ignoresCase})>>{};

  Future<bool> _ignoresCaseIn(String dir) {
    final ask = caseInsensitiveIn;
    if (ask == null) return Future.value(caseInsensitive);
    return _folders.putIfAbsent(dir, () async {
      try {
        return await ask(dir);
      } catch (_) {
        return true;
      }
    });
  }

  /// Whether this drop has given [path] out already: the very path, or one
  /// that differs only in case in a folder that ignores case.
  bool isTaken(String path) {
    final same = _taken[path.toLowerCase()];
    if (same == null) return false;
    return same.any((t) => t.path == path || t.ignoresCase);
  }

  /// Claims a place for [name] in [dir] and answers with the name to write
  /// to: [name] itself where the drop has not given it out, otherwise (or
  /// with [keepBoth], the person's answer for a file the destination holds)
  /// one of its own. [join] makes a path of the destination; [exists] asks
  /// the destination whether it holds one.
  Future<String> claim(
    String dir,
    String name, {
    required String Function(String dir, String name) join,
    required Future<bool> Function(String path) exists,
    bool keepBoth = false,
  }) async {
    final ignoresCase = await _ignoresCaseIn(dir);
    var claimed = name;
    if (keepBoth || isTaken(join(dir, name))) {
      claimed = await uniqueRenameFor(
        name,
        exists: (candidate) async {
          final path = join(dir, candidate);
          return isTaken(path) || await exists(path);
        },
      );
    }
    final path = join(dir, claimed);
    _taken.putIfAbsent(path.toLowerCase(), () => []).add((path: path, ignoresCase: ignoresCase));
    return claimed;
  }
}
