import 'dart:convert';
import 'dart:io';

import 'package:battle_backend/src/function_kit.dart';
import 'package:battle_backend/src/refused.dart';
import 'package:battle_backend/src/wars.dart';
import 'package:battle_stats/battle_stats.dart';
import 'package:crypto/crypto.dart';
import 'package:dart_appwrite/dart_appwrite.dart';
import 'package:hawkbee_schema/hawkbee_schema.dart';

/// The ID of the file of [sectionId]'s log of the battle [battleId] in
/// `bt_battle_logs`: the same each time, and short enough for a file ID.
String sectionLogFileId(String battleId, String sectionId) =>
    'l${sha256.convert(utf8.encode(jsonEncode([battleId, sectionId])))}'
        .substring(0, 36);

/// The section logs of the battles, by file ID (a port, stack decision 8).
abstract interface class SectionLogFiles {
  /// The text of the file [fileId]; null when there is none.
  Future<String?> read(String fileId);
}

/// The players' names (a port): their accounts are never shown (UNIT-32).
abstract interface class PlayerNames {
  /// The name of the player of [accountId]; null when it has none.
  Future<String?> nameOf(String accountId);
}

/// {@template battle_logs}
/// The players' battle logs (decisions 83, 143, M7.18): after a battle, a
/// player reads the log of its own section of it, which the host wrote cut
/// to what the section learned (decisions 234, 237). The bucket stays
/// closed to players; this is their only way in. The lines name the
/// players, not their accounts (UNIT-32).
/// {@endtemplate}
final class BattleLogs {
  /// {@macro battle_logs}
  const new({required this.wars, required this.files, required this.names});

  /// The wars and their battles.
  final Wars wars;

  /// The section logs.
  final SectionLogFiles files;

  /// The players' names.
  final PlayerNames names;

  /// The log of [caller]'s section of the ended battle [battleId], each
  /// line naming its player. When [sectionId] is given, it must be the
  /// caller's.
  ///
  /// Throws a [Refused]: for a battle that does not exist, has not ended,
  /// or has no section of [caller]; for another section; for a log that is
  /// not written yet.
  Future<({String sectionId, List<LogLine> lines})> read({
    required String caller,
    required String battleId,
    String? sectionId,
  }) async {
    final battle = await wars.battle(battleId);
    final own = sectionIdOf(battle.warId, caller);
    if (sectionId != null && sectionId != own) {
      throw const Refused('not_your_section', status: 403);
    }
    if (!battle.teams.values.any((sections) => sections.contains(own))) {
      throw const Refused('not_in_battle', status: 403);
    }
    if (battle.status != BattleStatus.ended) {
      throw const Refused('battle_not_ended');
    }
    final text =
        await files.read(sectionLogFileId(battleId, own)) ??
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

  /// The answer to [execution]: the log of the caller's section of the
  /// battle its body names (`battle`, and optionally `section`).
  Future<Json> respond(Execution execution) async {
    final (:sectionId, :lines) = await read(
      caller: execution.caller,
      battleId: textOf(execution.body, 'battle'),
      sectionId: switch (execution.body) {
        {'section': final String section} => section,
        _ => null,
      },
    );
    return {
      'section': sectionId,
      'lines': [for (final line in lines) line.toJson()],
    };
  }
}

/// {@template appwrite_section_log_files}
/// The section logs in the `bt_battle_logs` bucket (Adapter): gzip text.
/// {@endtemplate}
final class AppwriteSectionLogFiles implements SectionLogFiles {
  /// {@macro appwrite_section_log_files}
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
