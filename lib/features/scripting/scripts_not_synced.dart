import 'package:zestssh/features/notifications/notification_center.dart';
import 'package:zestssh/l10n/l10n_global.dart';

/// Tells the person which scripts the last sync had no room for (5.0: a blob carries 4 MB of
/// scripts, SyncDataService.kScriptsSyncedMax), by [names] as the screen may show them (masked
/// while it is recorded): they stay on this device and on every device that has them, and none is
/// deleted for it. The app calls it once for each change of the list (AutoSyncService,
/// scriptsNotSynced).
String tellScriptsNotSynced(NotificationCenter center, String names) => center.warning(
      gl10n.syncScriptsNotSyncedTitle,
      body: gl10n.syncScriptsNotSyncedBody(names),
      dismissAfter: const Duration(seconds: 14),
    );
