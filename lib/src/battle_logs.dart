import 'dart:convert';
import 'dart:io';

import 'package:battle_backend/src/function_kit.dart';
import 'package:battle_backend/src/refused.dart';
import 'package:battle_backend/src/wars.dart';
import 'package:battle_stats/battle_stats.dart';
import 'package:crypto/crypto.dart';
import 'package:dart_appwrite/dart_appwrite.dart';
import 'package:hawkbee_schema/hawkbee_schema.dart';

/// The ID of the file of the whole log of the battle [battleId] in
/// `bt_battle_logs`: the same each time, and short enough for a file ID.
String battleLogFileId(String battleId) =>
    'l${sha256.convert(utf8.encode(jsonEncode([battleId])))}'.substring(0, 36);

/// The logs of the battles, by file ID (a port, stack decision 8).
abstract interface class BattleLogFiles {
  /// The text of the file [fileId]; null when there is none.
  Future<String?> read(String fileId);
}

/// The players' names (a port): their accounts are never shown (UNIT-32).
abstract interface class PlayerNames {
  /// The name of the player of [accountId]; null when it has none.
  Future<String?> nameOf(String accountId);
}

/// {@template battle_logs}
/// The players' battle logs (decisions 83, 143, 249): once a battle has
/// ended, a player who had a section in it reads its whole log, which the
/// host wrote with every event of every section. The bucket stays closed to
/// players; this is their only way in. The lines name the players, not
/// their accounts (UNIT-32).
/// {@endtemplate}
final class BattleLogs {
  /// {@macro battle_logs}
  const new({required this.wars, required this.files, required this.names});

  /// The wars and their battles.
  final Wars wars;

  /// The battle logs.
  final BattleLogFiles files;

  /// The players' names.
  final PlayerNames names;

  /// The whole log of the ended battle [battleId], each line naming its
  /// player, and [caller]'s own section, so that the player finds its lines.
  ///
  /// Throws a [Refused]: for a battle that does not exist, has not ended,
  /// or has no section of [caller]; for a log that is not written yet.
  Future<({String sectionId, List<LogLine> lines})> read({
    required String caller,
    required String battleId,
  }) async {
    final battle = await wars.battle(battleId);
    final own = sectionIdOf(battle.warId, caller);
    if (!battle.teams.values.any((sections) => sections.contains(own))) {
      throw const Refused('not_in_battle', status: 403);
    }
    // A battle the war closed after it ended keeps its log.
    if (battle.status != BattleStatus.ended &&
        battle.status != BattleStatus.closed) {
      throw const Refused('battle_not_ended');
    }
    final text =
        await files.read(battleLogFileId(battleId)) ??
        (throw Refused.unknown('battle_log'));
    final lines = decodeLogLines(text);
    final named = <String, String>{};
    for (final account in {for (final line in lines) ?line.player}) {
      named[account] = await names.nameOf(account) ?? '';
    }
    return (
      sectionId: own,
      lines: [for (final line in lines) line.withPlayer(named[line.player])],
    );
  }

  /// The names of the players of [accounts] who have a section in the battle
  /// [battleId], running or ended (decision 249: the live log names its
  /// players through here, the host holding no Users scope); an account
  /// with no section in it, or with no name, is left out. At most
  /// [maxNames] accounts are looked up.
  ///
  /// Throws a [Refused] for a battle that does not exist or has no section
  /// of [caller].
  Future<Map<String, String>> namesOf({
    required String caller,
    required String battleId,
    required Iterable<String> accounts,
  }) async {
    final battle = await wars.battle(battleId);
    bool inBattle(String account) => battle.teams.values.any(
      (sections) => sections.contains(sectionIdOf(battle.warId, account)),
    );
    if (!inBattle(caller)) throw const Refused('not_in_battle', status: 403);
    return {
      for (final account in accounts.toSet().take(maxNames))
        if (inBattle(account)) account: ?await names.nameOf(account),
    };
  }

  /// The most accounts [namesOf] looks up in one call.
  static const maxNames = 100;

  /// The answer to [execution]: the names of the players of the accounts its
  /// body lists (`names`) in the battle it names (`battle`) when it has
  /// `names`, else the whole log of that battle.
  Future<Json> respond(Execution execution) async {
    if (execution.body case {'names': final List<Object?> accounts}) {
      return {
        'names': await namesOf(
          caller: execution.caller,
          battleId: textOf(execution.body, 'battle'),
          accounts: accounts.whereType<String>(),
        ),
      };
    }
    final (:sectionId, :lines) = await read(
      caller: execution.caller,
      battleId: textOf(execution.body, 'battle'),
    );
    return {
      'section': sectionId,
      'lines': [for (final line in lines) line.toJson()],
    };
  }
}

/// {@template appwrite_battle_log_files}
/// The battle logs in the `bt_battle_logs` bucket (Adapter): gzip text.
/// {@endtemplate}
final class AppwriteBattleLogFiles implements BattleLogFiles {
  /// {@macro appwrite_battle_log_files}
  const new(this.storage, {this.bucketId = AppwriteIds.battleLogsBucketId});

  /// The Storage service of a server client.
  final Storage storage;

  /// The bucket.
  final String bucketId;

  @override
  Future<String?> read(String fileId) async {
    try {
      final data = await storage.getFileDownload(
        bucketId: bucketId,
        fileId: fileId,
      );
      return utf8.decode(gzip.decode(data));
    } on AppwriteException catch (error) {
      if (error.code == 404) return null;
      rethrow;
    }
  }
}

/// {@template appwrite_player_names}
/// The players' names of the project's accounts (Adapter).
/// {@endtemplate}
final class AppwritePlayerNames implements PlayerNames {
  /// {@macro appwrite_player_names}
  const new(this.users);

  /// The Users service of a server client.
  final Users users;

  @override
  Future<String?> nameOf(String accountId) async {
    try {
      final name = (await users.get(userId: accountId)).name;
      return name.isEmpty ? null : name;
    } on AppwriteException catch (error) {
      if (error.code == 404) return null;
      rethrow;
    }
  }
}
