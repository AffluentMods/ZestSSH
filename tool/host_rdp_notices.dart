// Writes host/windows/THIRD-PARTY-zestssh-host-rdp.txt: the licence of every Rust crate in the ZestSSH
// Host's own screen server (host/rdp, version B), which the Host's MSI installs beside it. The same rules
// as the app's own (tool/rust_notices.dart): the crates `cargo tree` gives for the one target it ships to
// (x86_64-pc-windows-msvc), normal dependencies only and no proc-macros, without zestssh-host-rdp itself;
// each crate's licence files from cargo's own copy of it (~/.cargo/registry/src), as published; a crate
// the Host forks (host/rdp/vendor/<name>, through [patch.crates-io]) gives its licences from that folder
// with its NOTICE-ZESTSSH; identical texts listed once with every crate they cover; a crate with no
// licence file stops the tool, named. Long dashes in a text are written as plain hyphens (this repository
// keeps none).
//
//   dart tool/host_rdp_notices.dart           writes the file (cargo must be installed; no network)
//   dart tool/host_rdp_notices.dart --check   changes nothing; fails when the file is not current
//
// Run it after any change to host/rdp/Cargo.lock.
import 'dart:io';

const outPath = 'host/windows/THIRD-PARTY-zestssh-host-rdp.txt';
const crateDir = 'host/rdp';
const crateName = 'zestssh-host-rdp';
const target = 'x86_64-pc-windows-msvc';
const forksDir = '$crateDir/vendor';
const forkNotice = 'NOTICE-ZESTSSH';

/// Where the licence files of a crate published without them are kept, by the crate's name (each crate's
/// manifest says MIT or Apache-2.0): ironrdp-echo, IronRDP's two, as its other crates publish them;
/// winscard, sspi-rs's two, as sspi publishes them (both as the app keeps them,
/// packages/zest_native/rust/licences); yasna, its repository's LICENSE-MIT and the Apache-2.0 text its
/// LICENSE-APACHE holds.
const keptLicences = '$crateDir/licences';

final separator = '\n${'-' * 80}\n';
final _licenceFile = RegExp(r'^(licen[cs]e|copying|unlicense)([-._].*)?$', caseSensitive: false);

String get _cargoHome =>
    Platform.environment['CARGO_HOME'] ??
    '${Platform.environment['USERPROFILE'] ?? Platform.environment['HOME']}${Platform.pathSeparator}.cargo';

String _cargo() {
  for (final c in ['$_cargoHome/bin/cargo.exe', '$_cargoHome/bin/cargo']) {
    if (File(c).existsSync()) return c;
  }
  return 'cargo';
}

/// The crates the program is built from, (name, version), sorted.
Future<List<(String, String)>> shippedCrates() async {
  final r = await Process.run(
    _cargo(),
    ['tree', '--locked', '--offline', '-e', 'normal,no-proc-macro', '--prefix', 'none', '--format', '{p}', '--target', target],
    workingDirectory: crateDir,
  );
  if (r.exitCode != 0) throw StateError('cargo tree failed: ${r.stderr}');
  final out = <(String, String)>{};
  for (final line in (r.stdout as String).split(RegExp(r'\r?\n'))) {
    final m = RegExp(r'^(\S+) v(\S+)').firstMatch(line.trim());
    if (m == null || m.group(1) == crateName) continue;
    out.add((m.group(1)!, m.group(2)!));
  }
  return out.toList()..sort((a, b) => a.$1.compareTo(b.$1));
}

String _plainDashes(String text) =>
    text.replaceAll(String.fromCharCode(0x2014), '-').replaceAll(String.fromCharCode(0x2013), '-');

List<String> _textsIn(Directory dir) {
  final files = dir.listSync().whereType<File>().where((f) => _licenceFile.hasMatch(f.uri.pathSegments.last)).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return [for (final f in files) _plainDashes(f.readAsStringSync().replaceAll('\r\n', '\n').trimRight())];
}

/// [name] [version]'s licence texts: from the Host's fork of it when there is one, else from cargo's copy.
List<String> licenceTexts(String name, String version) {
  final fork = Directory('$forksDir/$name');
  if (fork.existsSync()) {
    final manifest = File('${fork.path}/Cargo.toml').readAsStringSync();
    final forked = RegExp(r'^version = "([^"]+)"', multiLine: true).firstMatch(manifest)?.group(1);
    if (forked != version) throw StateError('$forksDir/$name is $forked, Cargo.lock has $version');
    final notice = File('${fork.path}/$forkNotice');
    if (!notice.existsSync()) throw StateError('$forksDir/$name has no $forkNotice');
    return [..._textsIn(fork), _plainDashes(notice.readAsStringSync().replaceAll('\r\n', '\n').trimRight())];
  }
  final registry = Directory('$_cargoHome/registry/src');
  for (final index in registry.listSync().whereType<Directory>()) {
    final dir = Directory('${index.path}/$name-$version');
    if (!dir.existsSync()) continue;
    final texts = _textsIn(dir);
    final kept = Directory('$keptLicences/$name');
    return texts.isEmpty && kept.existsSync() ? _textsIn(kept) : texts;
  }
  throw StateError('$name $version is not in $registry (cargo fetch in $crateDir)');
}

String notices(List<(String, String)> crates) {
  final byText = <String, Set<String>>{};
  final missing = <String>[];
  for (final (name, version) in crates) {
    final texts = licenceTexts(name, version);
    if (texts.isEmpty) missing.add('$name $version');
    for (final t in texts) {
      byText.putIfAbsent(t, () => <String>{}).add(name);
    }
  }
  if (missing.isNotEmpty) throw StateError('no licence file in: ${missing.join(', ')}');
  final sections = [
    for (final e in byText.entries) (names: (e.value.toList()..sort()), text: e.key),
  ]..sort((a, b) {
      final n = a.names.first.compareTo(b.names.first);
      return n != 0 ? n : a.text.compareTo(b.text);
    });
  final head = 'The licences of the Rust crates the ZestSSH Host\'s own screen server (zestssh-host-rdp.exe) is '
      'built from, ${crates.length} crates, each section the crates it covers and then the text. Written by '
      'tool/host_rdp_notices.dart from host/rdp/Cargo.lock.';
  return '$head$separator${sections.map((s) => '${s.names.join('\n')}\n\n${s.text}').join(separator)}\n';
}

Future<void> main(List<String> args) async {
  final crates = await shippedCrates();
  final text = notices(crates);
  final file = File(outPath);
  if (args.contains('--check')) {
    final now = file.existsSync() ? file.readAsStringSync().replaceAll('\r\n', '\n') : '';
    if (now != text) {
      stderr.writeln('$outPath is not current: run dart tool/host_rdp_notices.dart');
      exit(1);
    }
    stdout.writeln('${crates.length} crates, $outPath is current');
    return;
  }
  file.writeAsStringSync(text);
  stdout.writeln('${crates.length} crates written to $outPath');
}
