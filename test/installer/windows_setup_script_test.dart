// The Windows setup (installer/zestssh_setup.iss), read for what it does to a
// ZestSSH that runs, to other Windows accounts on the PC, and to a ZestSSH
// started while it replaces files; and compiled with Inno Setup where that is
// installed (compiled only: no setup is run here).
//
// What it did before: InitializeSetup, which runs before the first page and
// on a run that is then cancelled, ended every zestssh.exe on the PC by name
// (taskkill /F /IM, with /T for a run by hand or by winget: the whole process
// tree, this setup with it when it was started from a terminal tab of the
// app); an install for all accounts wrote the link handlers, the PATH and the
// start-up shortcut into the registry and profile of the account that
// answered the administrator prompt alone; and an update installed as the app
// quit looked once for a ZestSSH that was open again, then replaced files
// with nothing to stop one that started meanwhile.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');
  final iss = read('installer/zestssh_setup.iss');

  /// The text of the [Code] function or procedure [name], to its closing "end;".
  String body(String name) {
    final start = RegExp('^(?:function|procedure) $name\\b', multiLine: true).firstMatch(iss);
    expect(start, isNotNull, reason: '$name is in the script');
    final end = iss.indexOf('\nend;\n', start!.start);
    expect(end, greaterThan(start.start), reason: '$name ends');
    return iss.substring(start.start, end + 6);
  }

  /// The entries of [section], comments and blank lines left out.
  List<String> entries(String section) {
    final start = iss.indexOf('\n[$section]\n');
    expect(start, greaterThan(0), reason: '[$section] is in the script');
    final next = RegExp(r'^\[[A-Za-z]+\]$', multiLine: true).firstMatch(iss.substring(start + section.length + 4));
    final text = iss.substring(start + section.length + 4, start + section.length + 4 + (next?.start ?? 0));
    return [
      for (final l in text.split('\n'))
        if (l.trim().isNotEmpty && !l.startsWith(';')) l,
    ];
  }

  group('a ZestSSH that runs', () {
    test('nothing is closed or ended before the person chose Install: not in InitializeSetup, and never by name', () {
      final init = body('InitializeSetup');
      expect(init, isNot(contains('taskkill')));
      expect(init, isNot(contains('EndProcess')));
      expect(init, isNot(contains('TerminateProcess')));
      expect(init, isNot(contains('EndCopies')));
      // Nowhere a kill by image name, with or without the process tree.
      expect(iss, isNot(contains('taskkill')));
      expect(iss, isNot(contains('tasklist /')));
      // The only call that ends a process, and the only two that use it.
      expect('TerminateProcess('.allMatches(iss).length, 2, reason: 'its declaration and EndProcess');
      expect(body('EndProcess'), contains('if TerminateProcess(H, 1) then'));
      expect(RegExp(r'\bEndProcess\(').allMatches(iss).length, 3,
          reason: 'itself, EndCopiesStillRunning and EndCopiesOfOtherAccounts');
    });

    test('Setup itself asks it to close once Install is chosen, and what still runs is ended just before the first file', () {
      expect(iss, contains('\nCloseApplications=force\n'));
      final files = entries('Files');
      expect(files.first,
          r'Source: "{#BuildDir}\{#MyAppExeName}"; DestDir: "{app}"; Flags: ignoreversion; BeforeInstall: EndCopiesStillRunning',
          reason: 'the program is the first file replaced, and the hook runs before it');
      expect(files.where((f) => f.contains('BeforeInstall')), hasLength(1));
      final end = body('EndCopiesStillRunning');
      expect(end, contains('if not MayCloseTheApp() then\n    exit;'));
      expect(end, contains('EndProcess(Mine[I]);'));
      expect(end, isNot(contains('Others[')), reason: "another account's is not ended here");
    });

    test('only processes of the program in the folder being installed into, told apart by Windows session', () {
      final found = body('CopiesRunningFromHere');
      expect(found, contains(r"Here := ExpandConstant('{app}\{#MyAppExeName}');"));
      expect(found, contains('if CompareText(Path, Here) = 0 then'));
      expect(found, contains('if not ProcessIdToSessionId(GetCurrentProcessId(), MySession) then'));
      expect(found, contains('if Session = MySession then\n            AddPid(Mine, Pid)\n          else\n            AddPid(Others, Pid);'));
      // Windows not answering is not a reason to end anything.
      expect(found, contains('except\n    Log('));
    });

    test('never at a quit-time install, on a run told not to, or where the person chose not to close it', () {
      final may = body('MayCloseTheApp');
      expect(may, contains('Result := not IsInstallAtQuit();'));
      expect(may, contains("HasParam('/NOCLOSEAPPLICATIONS') and not HasParam('/CLOSEAPPLICATIONS')"));
      expect(may, contains('WizardForm.PreparingNoRadio.Checked'));
    });

    test("the app's own update waits for this session's ZestSSH by its mutex, not for any zestssh.exe on the PC", () {
      expect(body('AppIsRunning'), contains("Result := CheckForMutexes('{#AppMutex}');"));
      expect(body('InitializeSetup'), contains('while AppIsRunning() and (Waited < 120) and not UpdateCancelledByApp() do'));
    });

    test("another account's ZestSSH is ended only by an install for all accounts, after a question unless the run is silent", () {
      final others = body('EndCopiesOfOtherAccounts');
      expect(others, contains('if (not IsAdminInstallMode) or (not MayCloseTheApp()) then\n    exit;'));
      expect(others, contains('if GetArrayLength(Others) = 0 then\n    exit;'));
      final asks = others.indexOf('if not WizardSilent then\n    if SuppressibleMsgBox(');
      final ends = others.indexOf('EndProcess(Others[I]);');
      expect(asks, greaterThan(0));
      expect(ends, greaterThan(asks), reason: 'asked first');
      expect(others, contains('MB_YESNO or MB_DEFBUTTON2, IDYES) <> IDYES then'), reason: 'No is the default button');
      expect(others, isNot(contains('Mine[')));
      // Before Setup looks at what uses the files (PrepareToInstall), and not at a quit-time install.
      final prepare = body('PrepareToInstall');
      expect(prepare, contains('Result := EndCopiesOfOtherAccounts();'));
      expect(prepare.indexOf('if IsInstallAtQuit() then'), lessThan(prepare.indexOf('EndCopiesOfOtherAccounts')));
    });
  });

  group('an install for all accounts', () {
    // What the app writes for itself, per account, and the setup only removes.
    const perAccount = [
      r'Software\Classes\AppUserModelId\AffluentLabs.ZestSSH',
      r'Software\Microsoft\Windows\CurrentVersion\PushNotifications\Backup\AffluentLabs.ZestSSH',
    ];

    test('link handlers and the Default apps entry go to the registry of the mode (HKA), never to one account alone', () {
      final registry = entries('Registry');
      expect(registry, hasLength(greaterThan(20)));
      for (final e in registry) {
        final root = RegExp(r'^Root: (\w+); Subkey: "([^"]+)"').firstMatch(e);
        expect(root, isNotNull, reason: e);
        final key = root![2]!;
        if (perAccount.contains(key)) {
          expect(root[1], 'HKCU', reason: e);
          expect(e, contains('dontcreatekey'), reason: e);
        } else if (key == 'Environment') {
          expect(root[1], 'HKCU', reason: e);
        } else if (key == '{#MachineEnvironmentKey}') {
          expect(root[1], 'HKLM', reason: e);
        } else {
          expect(root[1], 'HKA', reason: e);
        }
      }
      for (final key in [
        r'Software\Classes\zestssh\shell\open\command',
        r'Software\Classes\ZestSSH.ssh\shell\open\command',
        r'Software\Classes\ssh\shell\open\command',
        r'Software\AffluentLabs\ZestSSH\Capabilities\URLAssociations',
        r'Software\RegisteredApplications',
      ]) {
        expect(registry.where((e) => e.startsWith('Root: HKA; Subkey: "$key"')), hasLength(1), reason: key);
      }
      // And the [Code] that reads and removes the ssh key uses the same root.
      expect(body('SshSchemeIsOurs'), contains(r"RegQueryStringValue(HKA, 'Software\Classes\ssh\shell\open\command'"));
      expect(body('RemoveSshSchemeIfOurs'), contains(r"RegDeleteKeyIncludingSubkeys(HKA, 'Software\Classes\ssh');"));
    });

    test('the start-up shortcut goes where the mode puts it', () {
      final icons = entries('Icons');
      expect(icons, contains(r'Name: "{autostartup}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: launchonstartup'));
      expect(icons.where((i) => i.contains('{user')), isEmpty, reason: 'no folder of one account in an install that can be for all');
    });

    test('Add to PATH writes the PATH of the mode, once', () {
      final registry = entries('Registry');
      expect(
          registry,
          contains(
              r'Root: HKCU; Subkey: "Environment"; ValueType: expandsz; ValueName: "Path"; ValueData: "{olddata};{app}"; Tasks: addtopath; Check: NeedsAddPath(False)'));
      expect(
          registry,
          contains(
              r'Root: HKLM; Subkey: "{#MachineEnvironmentKey}"; ValueType: expandsz; ValueName: "Path"; ValueData: "{olddata};{app}"; Tasks: addtopath; Check: NeedsAddPath(True)'));
      expect(iss, contains(r'#define MachineEnvironmentKey "SYSTEM\CurrentControlSet\Control\Session Manager\Environment"'));
      final needs = body('NeedsAddPath');
      expect(needs, contains('if ForAllAccounts <> IsAdminInstallMode then\n    exit;'));
      // A Check's parameter is not expanded by Inno: the folder is, here. (It
      // was compared as the text "{app}", never found, and added again at
      // every update.)
      expect(needs, contains("Uppercase(ExpandConstant('{app}'))"));
      expect(iss, isNot(contains("NeedsAddPath('{app}')")));
      final remove = body('RemoveFromPath');
      expect(remove, contains('RemoveFromPathOf(False, AppDir);'));
      expect(remove, contains('if IsAdminInstallMode then\n    RemoveFromPathOf(True, AppDir);'));
      expect(body('RemoveFromPathOf'), contains('until P = 0;'), reason: 'every time it is there');
    });
  });

  group('a ZestSSH started while files are replaced', () {
    test('the setup holds a mutex of its own from the install to its end, the one the runner looks for', () {
      final name = RegExp(r'#define SetupInstallingMutex "([^"]+)"').firstMatch(iss)![1]!;
      expect(name, startsWith(r'Local\'), reason: 'this Windows session: no other account can hold it against this one');
      final runner = read('windows/runner/single_instance.cpp');
      expect(runner, contains('constexpr wchar_t kSetupMutexName[] = L"${name.replaceAll(r'\', r'\\')}";'),
          reason: 'the name the release runner looks for');
      expect(body('InstallBegins'), contains("InstallingMutex := CreateMutexW(0, False, '{#SetupInstallingMutex}');"));
      final step = body('CurStepChanged');
      expect(step, contains('if CurStep = ssInstall then\n    InstallBegins()'));
      expect(step, contains('else if CurStep = ssPostInstall then\n    InstallIsDone();'));
      // The app this setup opens itself must not be turned away by it.
      final run = entries('Run');
      expect(run.where((r) => r.contains('Check: IsUpdateRelaunch')).single, endsWith('; BeforeInstall: InstallIsDone'));
    });

    test('a quit-time install says that it installs, then looks again for a ZestSSH, and installs nothing where one is', () {
      final prepare = body('PrepareToInstall');
      final begins = prepare.indexOf('InstallBegins();');
      final looks = prepare.indexOf("if CheckForMutexes('{#AppMutex}') or");
      expect(begins, greaterThan(0));
      expect(looks, greaterThan(begins), reason: 'said first, looked after: the app does the same the other way round');
      expect(prepare, contains('InstallIsDone();\n      Result := '));
      expect(prepare, contains('MarkInstallAtQuitSkipped(Result);'));
      expect(prepare, isNot(contains('EndProcess')));
    });
  });

  test('the script compiles (Inno Setup 6, where installed; nothing is installed or run)', () async {
    final local = Platform.environment['LOCALAPPDATA'] ?? '';
    final iscc = [
      Platform.environment['ISCC'] ?? '',
      p.join(local, 'Programs', 'Inno Setup 6', 'ISCC.exe'),
      r'C:\Program Files (x86)\Inno Setup 6\ISCC.exe',
      r'C:\Program Files\Inno Setup 6\ISCC.exe',
    ].firstWhere((c) => c.isNotEmpty && File(c).existsSync(), orElse: () => '');
    if (iscc.isEmpty) {
      markTestSkipped('Inno Setup 6 (ISCC.exe) is not installed');
      return;
    }
    final t = await Directory.systemTemp.createTemp('zest-setup-compiles-');
    addTearDown(() async {
      try {
        await t.delete(recursive: true);
      } catch (_) {}
    });
    // A build folder of placeholders: the script is compiled, never run.
    final build = Directory(p.join(t.path, 'build'))..createSync();
    for (final f in ['zestssh.exe', 'zestssh_updating.exe', 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll']) {
      File(p.join(build.path, f)).writeAsStringSync('placeholder');
    }
    Directory(p.join(build.path, 'data')).createSync();
    File(p.join(build.path, 'data', 'placeholder.txt')).writeAsStringSync('placeholder');
    final installer = p.absolute('installer');
    var s = iss;
    void swap(Pattern from, String to) {
      expect(from.allMatches(s).length, 1, reason: 'one "$from" in the script');
      s = s.replaceFirst(from, to);
    }

    swap(RegExp(r'#define BuildDir "[^"]+"'), '#define BuildDir "${build.path}"');
    swap('#define RuntimeDir AddBackslash(SourcePath) + BuildDir + "\\"', '#define RuntimeDir BuildDir + "\\"');
    swap('OutputDir=..\\dist', 'OutputDir=${p.join(t.path, 'out')}');
    swap('SetupIconFile=..\\assets\\app_icon.ico', 'SetupIconFile=${p.normalize(p.join(installer, '..', 'assets', 'app_icon.ico'))}');
    swap('WizardImageFile=images\\wizard_image.bmp', 'WizardImageFile=${p.join(installer, 'images', 'wizard_image.bmp')}');
    swap('WizardSmallImageFile=images\\wizard_small_image.bmp', 'WizardSmallImageFile=${p.join(installer, 'images', 'wizard_small_image.bmp')}');
    swap('LicenseFile=eula.txt', 'LicenseFile=${p.join(installer, 'eula.txt')}');
    // Quick to pack: this is about the script, not the archive.
    swap('Compression=lzma2/ultra64', 'Compression=zip');
    final script = File(p.join(t.path, 'zestssh_setup.iss'))..writeAsStringSync(s);
    // Not quiet: the compiler's warnings are in what it prints.
    final r = await Process.run(iscc, [script.path], runInShell: false);
    final said = '${r.stdout}${r.stderr}';
    expect(r.exitCode, 0, reason: said);
    expect(Directory(p.join(t.path, 'out')).listSync().whereType<File>().where((f) => f.path.endsWith('-Setup.exe')), hasLength(1));
    final warnings = [
      for (final l in said.split('\n'))
        if (l.toLowerCase().contains('warning') || l.toLowerCase().contains('hint:')) l.trim(),
    ];
    expect(warnings, isEmpty, reason: 'nothing of the [Code] or the entries is warned about');
  }, skip: !Platform.isWindows, timeout: const Timeout(Duration(minutes: 3)));
}
