import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:zestssh/database/database.dart';
import 'package:zestssh/providers/core_providers.dart';
import 'package:zestssh/services/identity_secret_store.dart';

/// A password a script may type by its name (zest.secret, a security review): the saved
/// password of one of the person's own sign-ins (a key of their Tree's), by its label; null where
/// there is none, or more than one by that name (which one is meant is not known). Never a team's.
typedef ScriptSecretOf = Future<String?> Function(String name);

ScriptSecretOf treeScriptSecrets(AppDatabase tree, FlutterSecureStorage storage) => (name) async {
      final ids = [for (final i in await tree.identitiesDao.getAll()) if (i.label == name) i.id];
      if (ids.length != 1) return null;
      final value = await IdentitySecretStore.forDatabase(tree, storage).read(ids.single, IdentitySecret.password);
      return value == null || value.isEmpty ? null : value;
    };

/// The secrets of the person's own runs.
final scriptSecretsProvider =
    Provider<ScriptSecretOf>((ref) => treeScriptSecrets(ref.watch(treeDatabaseProvider), ref.watch(secureStorageProvider)));
