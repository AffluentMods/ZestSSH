// Remote screens (4.0): "Open console" on a phone.
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:zestssh/database/database.dart' show Connection;
import 'package:zestssh/providers/terminal_providers.dart';

/// Opens [host]'s Proxmox console on a phone, as an X program is: a session
/// of its own, its screen pushed (nothing where the host names no guest).
Future<void> openConsoleOnPhone(BuildContext context, Connection host) async {
  final id = ProviderScope.containerOf(context, listen: false).read(activeSessionsProvider.notifier).startConsole(host);
  if (id == null) return;
  await context.push('/terminal/$id');
}
