import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zestssh/services/backup_service.dart';

void main() {
  test('a backup that gives more than the limit is refused, and reading ends there', () async {
    var asked = 0;
    Stream<List<int>> grows() async* {
      while (true) {
        asked++;
        yield List.filled(10, asked);
      }
    }

    expect(await BackupService.readAtMost(grows(), 25), isNull);
    expect(asked, 3);
  });

  test('one of exactly the limit is read whole', () async {
    final got = await BackupService.readAtMost(
        Stream.fromIterable([
          [1, 2],
          [3, 4, 5],
        ]),
        5);
    expect(got, [1, 2, 3, 4, 5]);
  });

  test('a read that fails says so', () {
    expect(BackupService.readAtMost(Stream.error(StateError('gone')), 5), throwsStateError);
  });
}
