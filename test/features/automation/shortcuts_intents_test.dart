import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/deep_link_service.dart';

/// The iOS Shortcuts actions "Run SSH Command" and "Run SSH Snippet", held
/// to what the app takes: a zestssh:// link that the app asks about ("Run
/// this from a link?") and then checks the automation API key of. They sent
/// no key, so the app refused every one of them (found in
/// a 3.0 docs review); now each has an API Key parameter that goes in the
/// link as `key`, exactly as an automation link's, and nothing is left in the
/// shared defaults (where a key would lie readable by the app's extensions).
/// Swift does not run here: what the actions build is read from the source.
void main() {
  final swift = File('ios/Runner/ZestSSHIntents.swift').readAsStringSync().replaceAll('\r\n', '\n');

  /// The source of the intent named [name], up to the next one.
  String intent(String name) {
    final start = swift.indexOf('struct $name: AppIntent');
    expect(start, isNonNegative, reason: name);
    final next = swift.indexOf('\n// MARK:', start);
    return swift.substring(start, next < 0 ? swift.length : next);
  }

  for (final (name, host) in [('ExecuteSSHCommandIntent', 'execute'), ('RunSSHSnippetIntent', 'snippet')]) {
    test('$name opens zestssh://$host with the API key it is given', () {
      final source = intent(name);
      expect(source, contains('components.host = "$host"'));
      expect(RegExp(r'@Parameter\(title: "API Key"[^\n]*\)\n\s*var apiKey: String').hasMatch(source), isTrue,
          reason: 'an API Key parameter');
      expect(source, contains('URLQueryItem(name: "key", value: apiKey)'));
      // Nothing is written beside the link: the app never reads it.
      expect(source, isNot(contains('pending_automation')));
      expect(source, isNot(contains('UserDefaults')));
      // A "+" in a command reaches the app as a "+".
      expect(source, contains('replacingOccurrences(of: "+", with: "%2B")'));
    });
  }

  // The platform parity audit (November 2026): Shortcuts had no way to run a workflow or one command on
  // several hosts, which Android's intents and the links have.
  test('RunWorkflowIntent opens zestssh://workflow with the name and the API key it is given', () {
    final source = intent('RunWorkflowIntent');
    expect(source, contains('components.host = "workflow"'));
    expect(source, contains('URLQueryItem(name: "name", value: workflowName)'));
    expect(RegExp(r'@Parameter\(title: "API Key"[^\n]*\)\n\s*var apiKey: String').hasMatch(source), isTrue);
    expect(source, contains('URLQueryItem(name: "key", value: apiKey)'));
    expect(source, contains('replacingOccurrences(of: "+", with: "%2B")'));
    expect(source, isNot(contains('UserDefaults')));
  });

  test('RunBatchCommandIntent opens zestssh://batch with its hosts, command, timeout, order and API key', () {
    final source = intent('RunBatchCommandIntent');
    expect(source, contains('components.host = "batch"'));
    for (final item in [
      'URLQueryItem(name: "connections", value: connectionNames)',
      'URLQueryItem(name: "command", value: command)',
      'URLQueryItem(name: "timeout", value: String(timeout))',
      'URLQueryItem(name: "parallel", value: parallel ? "true" : "false")',
      'URLQueryItem(name: "key", value: apiKey)',
    ]) {
      expect(source, contains(item));
    }
    expect(source, contains('replacingOccurrences(of: "+", with: "%2B")'));
    expect(source, isNot(contains('UserDefaults')));
  });

  test('Shortcuts offers every action', () {
    final provider = swift.substring(swift.indexOf('struct ZestSSHShortcutsProvider'));
    for (final name in ['ExecuteSSHCommandIntent', 'RunSSHSnippetIntent', 'ConnectSSHIntent', 'RunWorkflowIntent',
        'RunBatchCommandIntent']) {
      expect(provider, contains('intent: $name()'), reason: name);
    }
  });

  test("every action's words are in the app's twelve languages", () {
    Map<String, String> strings(String path) => {
          for (final m in RegExp(r'^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$', multiLine: true)
              .allMatches(File(path).readAsStringSync().replaceAll('\r\n', '\n')))
            m.group(1)!: m.group(2)!,
        };
    final words = {
      for (final m in RegExp(r'(?:title|description|categoryName|localized|shortTitle):\s*(?:LocalizedStringResource\s*=\s*)?"([^"]+)"')
          .allMatches(swift))
        m.group(1)!,
      for (final m in RegExp(r'IntentDescription\(\s*"([^"]+)"').allMatches(swift)) m.group(1)!,
    };
    final phrases = {
      for (final m in RegExp(r'^\s*"([^"\n]*\\\(\.applicationName\)[^"\n]*)",?$', multiLine: true).allMatches(swift))
        m.group(1)!.replaceAll(r'\(.applicationName)', r'${applicationName}'),
    };
    expect(words, containsAll(['Run Workflow', 'Run Command on Several Hosts', 'All at Once', 'Run on Several Hosts']));
    expect(phrases, containsAll([r'Run workflow with ${applicationName}', r'Run batch command with ${applicationName}']));
    for (final language in ['en', 'ar', 'de', 'es', 'fr', 'hi', 'it', 'ja', 'ko', 'pt', 'ru', 'zh-Hans']) {
      final localizable = strings('ios/Runner/$language.lproj/Localizable.strings');
      expect(words.where((w) => !localizable.containsKey(w)), isEmpty, reason: '$language: Localizable.strings');
      final siri = strings('ios/Runner/$language.lproj/AppShortcuts.strings');
      expect(phrases.where((p) => !siri.containsKey(p)), isEmpty, reason: '$language: AppShortcuts.strings');
      // Each Siri phrase names the app, as Siri needs.
      for (final p in phrases) {
        expect(siri[p], contains(r'${applicationName}'), reason: '$language: $p');
      }
    }
  });

  test('a batch link as the action builds it, once the person says yes, reaches automation with its key', () async {
    DeepLinkService.onAutomationRequested = (action, command, target, [variables = const {}]) async => true;
    addTearDown(() => DeepLinkService.onAutomationRequested = null);
    final batch = await DeepLinkService.extractAutomationParams(Uri.parse(
        'zestssh://batch?connections=web-1,web-2&command=date%20%2B%25s&timeout=30&parallel=false&key=k3yFromShortcuts'));
    expect(batch, isNotNull);
    expect(batch!['connection_ids'], ['web-1', 'web-2']);
    expect(batch['command'], 'date +%s');
    expect(batch['parallel'], isFalse);
    expect(batch['key'], 'k3yFromShortcuts');
    final workflow = await DeepLinkService.extractAutomationParams(
        Uri.parse('zestssh://workflow?name=Nightly%20deploy&key=k3yFromShortcuts'));
    expect(workflow!['workflow_name'], 'Nightly deploy');
    expect(workflow['key'], 'k3yFromShortcuts');
  });

  test('such a link, once the person says yes, reaches automation with its key', () async {
    DeepLinkService.onAutomationRequested = (action, command, target, [variables = const {}]) async => true;
    addTearDown(() => DeepLinkService.onAutomationRequested = null);
    // As URLComponents writes it, a "+" encoded.
    final exec = await DeepLinkService.extractAutomationParams(
        Uri.parse('zestssh://execute?connection=web-1&command=date%20%2B%25s&timeout=30&key=k3yFromShortcuts'));
    expect(exec, isNotNull);
    expect(exec!['key'], 'k3yFromShortcuts');
    expect(exec['command'], 'date +%s');
    final snippet = await DeepLinkService.extractAutomationParams(
        Uri.parse('zestssh://snippet?connection=web-1&name=Deploy&key=k3yFromShortcuts'));
    expect(snippet!['key'], 'k3yFromShortcuts');
    expect(snippet['snippet_name'], 'Deploy');
  });
}
