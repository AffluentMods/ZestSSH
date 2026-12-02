// The app icon's shortcuts on a phone (its recent hosts, and Android's three
// fixed ones) name icons the build has. The recent hosts named
// ic_shortcut_connect on Android and ConnectIcon on an iPhone, which were in
// neither build (platform parity audit, November 2026). The native builds
// cannot run here, so this reads what they are made from.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final service = File('lib/services/shortcut_service.dart').readAsStringSync();
  final named = RegExp(r"(?:Platform\.isAndroid|\bandroid) \? '(\w+)' : '(\w+)'").firstMatch(service);

  test('the recent hosts name their icon in one place, one for each phone', () {
    expect(named, isNotNull);
  });

  test("Android's icon for a recent host is a drawable of the build", () {
    final xml = File('android/app/src/main/res/drawable/${named!.group(1)}.xml');
    expect(xml.existsSync(), isTrue, reason: xml.path);
    expect(xml.readAsStringSync(), contains('<vector'));
    // Only Dart names it, where the release's resource shrinking does not look: it is kept by name.
    final keep = File('android/app/src/main/res/raw/keep.xml').readAsStringSync();
    expect(RegExp('tools:keep="[^"]*@drawable/${named.group(1)}[,"]').hasMatch(keep), isTrue);
  });

  test("an iPhone's icon for a recent host is an image of the asset catalog, drawn as a template", () {
    final set = Directory('ios/Runner/Assets.xcassets/${named!.group(2)}.imageset');
    final contents = File('${set.path}/Contents.json');
    expect(contents.existsSync(), isTrue, reason: contents.path);
    final json = jsonDecode(contents.readAsStringSync()) as Map<String, dynamic>;
    final files = [for (final image in json['images'] as List) (image as Map)['filename'] as String?];
    expect(files, isNotEmpty);
    for (final file in files) {
      expect(file, isNotNull);
      expect(File('${set.path}/$file').existsSync(), isTrue, reason: file);
    }
    // A quick action's icon is drawn in the system's colour, from the image's shape.
    expect((json['properties'] as Map)['template-rendering-intent'], 'template');
  });

  test("Android's fixed shortcuts name drawables of the build", () {
    final xml = File('android/app/src/main/res/xml/shortcuts.xml').readAsStringSync();
    final icons = [for (final m in RegExp(r'android:icon="@drawable/(\w+)"').allMatches(xml)) m.group(1)!];
    expect(icons, hasLength(3));
    for (final icon in icons) {
      expect(File('android/app/src/main/res/drawable/$icon.xml').existsSync(), isTrue, reason: icon);
    }
  });
}
