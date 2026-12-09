import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:battle_backend/battle_backend.dart';
import 'package:battle_stats/battle_stats.dart';
import 'package:dart_appwrite/dart_appwrite.dart';
import 'package:dart_appwrite/models.dart' as models;
import 'package:hawkbee_schema/hawkbee_schema.dart';
import 'package:mocktail/mocktail.dart';
import 'package:test/test.dart';

import '../helpers/backend.dart';

class _MockStorage extends Mock implements Storage;

class _MockUsers extends Mock implements Users;

class _MockUser extends Mock implements models.User;

final class _Files implements BattleLogFiles {
  final files = <String, String>{};

  @override
  Future<String?> read(String fileId) async => files[fileId];
}

final class _Names implements PlayerNames {
  @override
  Future<String?> nameOf(String accountId) async => switch (accountId) {
    'a-red' => 'Camille',
    _ => null,
  };
}

final String _red = sectionIdOf('w-1', 'a-red');
final String _blue = sectionIdOf('w-1', 'a-blue');

void main() {
  test('a battle log file ID is the same each time, and fits a file ID', () {
    expect(battleLogFileId('b-1'), battleLogFileId('b-1'));
    expect(battleLogFileId('b-1'), isNot(battleLogFileId('b-2')));
    expect(battleLogFileId('b-1'), hasLength(36));
  });

  group('decision 249 BattleLogs', () {
    late Backend backend;
    late _Files files;
    late BattleLogs logs;

    Future<void> battle({BattleStatus status = BattleStatus.ended}) =>
        backend.rows.put(
          AppwriteIds.battlesTableId,
          'b-1',
          BattleRow(
            id: 'b-1',
            warId: 'w-1',
            mapId: 'valley',
            seed: 1,
            status: status,
            teams: {
              'red': [_red],
              'blue': [_blue],
            },
          ).toData(),
        );

    setUp(() async {
      backend = Backend();
      files = _Files()
        ..files[battleLogFileId('b-1')] = encodeLogLines([
          LogLine(
            at: const Duration(seconds: 3),
            sectionId: _red,
            player: 'a-red',
            unitId: 'sol-r',
            action: const LogAction('move', target: '1, 2'),
          ),
          LogLine(
            at: const Duration(seconds: 9),
            sectionId: _blue,
            player: 'a-blue',
            unitId: 'sol-b',
          ),
          const LogLine(at: Duration(seconds: 10)),
        ]);
      logs = BattleLogs(wars: backend.wars, files: files, names: _Names());
      await battle();
    });

    test('a player reads the whole log, the other team included', () async {
      for (final (caller, own) in [('a-red', _red), ('a-blue', _blue)]) {
        final (:sectionId, :lines) = await logs.read(
          caller: caller,
          battleId: 'b-1',
        );

        expect(sectionId, own);
        expect(lines.map((line) => line.unitId), ['sol-r', 'sol-b', null]);
      }
    });

    test('a player outside the battle is refused its log', () async {
      expect(
        () => logs.read(caller: 'a-green', battleId: 'b-1'),
        refusedWith('not_in_battle'),
      );
    });

    test('UNIT-32 the log names players, not accounts', () async {
      final (:sectionId, :lines) = await logs.read(
        caller: 'a-red',
        battleId: 'b-1',
      );
      final json = jsonEncode([for (final line in lines) line.toJson()]);

      expect(lines.map((line) => line.player), ['Camille', '', null]);
      expect(json, isNot(contains('a-red')));
      expect(json, isNot(contains('a-blue')));
    });

    test('refuses a battle that has not ended, does not exist, or has no '
        'log yet', () async {
      expect(
        () => logs.read(caller: 'a-red', battleId: 'b-9'),
        refusedWith('unknown_battle'),
      );
      files.files.clear();
      expect(
        () => logs.read(caller: 'a-red', battleId: 'b-1'),
        refusedWith('unknown_battle_log'),
      );
      await battle(status: BattleStatus.running);
      expect(
        () => logs.read(caller: 'a-red', battleId: 'b-1'),
        refusedWith('battle_not_ended'),
      );
    });

    test(
      'decision 249 a battle the war closed keeps its whole log readable',
      () async {
        await battle(status: BattleStatus.closed);

        final read = await logs.read(caller: 'a-red', battleId: 'b-1');

        expect(read.lines, isNotEmpty);
      },
    );

    test('decision 249 names the players of a battle, running or ended, to '
        'a player of it', () async {
      await battle(status: BattleStatus.running);

      expect(
        await logs.namesOf(
          caller: 'a-blue',
          battleId: 'b-1',
          accounts: ['a-red', 'a-blue', 'a-green', 'a-red'],
        ),
        {'a-red': 'Camille'},
      );
      expect(
        () => logs.namesOf(
          caller: 'a-green',
          battleId: 'b-1',
          accounts: ['a-red'],
        ),
        refusedWith('not_in_battle'),
      );
      expect(
        (await logs.respond(
          Execution(
            caller: 'a-red',
            body: const {
              'battle': 'b-1',
              'names': ['a-red', 3, 'a-blue'],
            },
            client: Client(),
          ),
        ))['names'],
        {'a-red': 'Camille'},
      );
    });

    test('answers an execution with the own section and the lines', () async {
      final client = Client();
      final answer = await logs.respond(
        Execution(
          caller: 'a-red',
          body: const {'battle': 'b-1'},
          client: client,
        ),
      );

      expect(answer['section'], _red);
      expect(answer['lines'], hasLength(3));
      expect(
        () => logs.respond(
          Execution(caller: 'a-red', body: const {}, client: client),
        ),
        refusedWith('no_battle'),
      );
    });
  });

  group(AppwriteBattleLogFiles, () {
    late _MockStorage storage;
    late AppwriteBattleLogFiles files;

    setUp(() {
      storage = _MockStorage();
      files = AppwriteBattleLogFiles(storage);
    });

    test('reads a file as gzip text, or null when there is none', () async {
      when(
        () => storage.getFileDownload(bucketId: 'bt_battle_logs', fileId: 'f'),
      ).thenAnswer(
        (_) async => Uint8List.fromList(gzip.encode(utf8.encode('text'))),
      );
      when(
        () => storage.getFileDownload(bucketId: 'bt_battle_logs', fileId: 'x'),
      ).thenThrow(AppwriteException('not found', 404));
      when(
        () => storage.getFileDownload(bucketId: 'bt_battle_logs', fileId: 'y'),
      ).thenThrow(AppwriteException('down', 503));

      expect(await files.read('f'), 'text');
      expect(await files.read('x'), isNull);
      expect(() => files.read('y'), throwsA(isA<AppwriteException>()));
    });
  });

  group(AppwritePlayerNames, () {
    test("gives a player's name, or null when it has none", () async {
      final users = _MockUsers();
      final named = _MockUser();
      final unnamed = _MockUser();
      when(() => named.name).thenReturn('Camille');
      when(() => unnamed.name).thenReturn('');
      when(() => users.get(userId: 'a')).thenAnswer((_) async => named);
      when(() => users.get(userId: 'b')).thenAnswer((_) async => unnamed);
      when(() => users.get(userId: 'c'))
          .thenThrow(AppwriteException('not found', 404));
      when(() => users.get(userId: 'd'))
          .thenThrow(AppwriteException('down', 503));
      final names = AppwritePlayerNames(users);

      expect(await names.nameOf('a'), 'Camille');
      expect(await names.nameOf('b'), isNull);
      expect(await names.nameOf('c'), isNull);
      expect(() => names.nameOf('d'), throwsA(isA<AppwriteException>()));
    });
  });
}
