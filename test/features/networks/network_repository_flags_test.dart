import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/features/networks/data/network_repository.dart';
import 'package:zestssh/features/networks/models/network.dart';
import 'package:zestssh/features/networks/models/network_trigger.dart';
import 'package:zestssh/core/theme/group_color.dart';

/// How the repository keeps a network's two flags of 5.5 (only this network
/// while it is on; keeps working through such a network): null in the row
/// until one is ever switched on, so a network nobody touched stays what 5.4
/// wrote; an explicit false once switched back off, so that travels; never
/// set on the Default network.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late NetworkRepository repo;
  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = NetworkRepository(db.networksDao);
  });
  tearDown(() => db.close());

  const office = Network(
    id: 'n-office',
    name: 'Office',
    color: GroupColor.blue,
    icon: LucideIcons.building,
    triggers: [SsidTrigger('office-wifi')],
    isFallback: false,
  );

  Future<(bool?, bool?)> columns(String id) async {
    final row = (await db.networksDao.getById(id))!;
    return (row.exclusive, row.overlay);
  }

  test('a new network with neither flag holds null for both, and reads as false', () async {
    await repo.create(office);
    expect(await columns('n-office'), (null, null));
    final read = (await repo.get('n-office'))!;
    expect(read.exclusive, isFalse);
    expect(read.overlay, isFalse);
  });

  test('saving a network again without either flag leaves both null', () async {
    await repo.create(office);
    await repo.update(office.copyWith(name: 'Office 2'));
    expect(await columns('n-office'), (null, null));
  });

  test('a flag switched on at creation is true, the other stays null', () async {
    await repo.create(office.copyWith(exclusive: true));
    expect(await columns('n-office'), (true, null));
    final read = (await repo.get('n-office'))!;
    expect(read.exclusive, isTrue);
    expect(read.overlay, isFalse);
  });

  test('each flag is true once switched on and an explicit false once switched back off, by itself', () async {
    await repo.create(office);

    await repo.update(office.copyWith(exclusive: true));
    expect(await columns('n-office'), (true, null));

    await repo.update(office.copyWith(exclusive: false, overlay: true));
    expect(await columns('n-office'), (false, true));
    var read = (await repo.get('n-office'))!;
    expect(read.exclusive, isFalse);
    expect(read.overlay, isTrue);

    await repo.update(office);
    expect(await columns('n-office'), (false, false));
    read = (await repo.get('n-office'))!;
    expect(read.exclusive, isFalse);
    expect(read.overlay, isFalse);

    // And stays an explicit false from then on.
    await repo.update(office.copyWith(name: 'Office 2'));
    expect(await columns('n-office'), (false, false));
  });

  test('the Default network never holds either flag, whatever it is saved with or its row holds', () async {
    await repo.ensureDefaultExists();
    expect(await columns(kDefaultNetworkId), (null, null));

    final fallback = (await repo.get(kDefaultNetworkId))!;
    await repo.update(fallback.copyWith(exclusive: true, overlay: true));
    expect(await columns(kDefaultNetworkId), (null, null));

    // A row that holds them all the same (another device, a changed blob)
    // reads as false.
    await db.customStatement(
        'UPDATE networks SET "exclusive" = 1, "overlay" = 1 WHERE id = ?', [kDefaultNetworkId]);
    final read = (await repo.get(kDefaultNetworkId))!;
    expect(read.exclusive, isFalse);
    expect(read.overlay, isFalse);
    await repo.update(read);
    expect(await columns(kDefaultNetworkId), (null, null));
  });
}
