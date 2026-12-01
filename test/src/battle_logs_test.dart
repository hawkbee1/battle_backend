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

final class _Files implements SectionLogFiles {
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
  test('a section log file ID is the same each time, and fits a file ID', () {
    expect(sectionLogFileId('b-1', _red), sectionLogFileId('b-1', _red));
    expect(
      sectionLogFileId('b-1', _red),
      isNot(sectionLogFileId('b-1', _blue)),
    );
    expect(sectionLogFileId('b-1', _red), hasLength(36));
  });

  group('M7.18 BattleLogs', () {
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
        ..files[sectionLogFileId('b-1', _red)] = encodeLogLines([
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
        ])
        ..files[sectionLogFileId('b-1', _blue)] = encodeLogLines([
          const LogLine(at: Duration(seconds: 1), unitId: 'secret'),
        ]);
      logs = BattleLogs(wars: backend.wars, files: files, names: _Names());
      await battle();
    });

    test("a player reads its section's log", () async {
      final (:sectionId, :lines) = await logs.read(
        caller: 'a-red',
        battleId: 'b-1',
      );

      expect(sectionId, _red);
      expect(lines.map((line) => line.unitId), ['sol-r', 'sol-b', null]);
      expect(
        (await logs.read(
          caller: 'a-red',
          battleId: 'b-1',
          sectionId: _red,
        )).lines,
        hasLength(3),
      );
    });

    test("a player is refused another section's log", () async {
      expect(
        () => logs.read(caller: 'a-red', battleId: 'b-1', sectionId: _blue),
        refusedWith('not_your_section'),
      );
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

    test('answers an execution with the section and its lines', () async {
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
          Execution(
            caller: 'a-red',
            body: {'battle': 'b-1', 'section': _blue},
            client: client,
          ),
        ),
        refusedWith('not_your_section'),
      );
      expect(
        () => logs.respond(
          Execution(caller: 'a-red', body: const {}, client: client),
        ),
        refusedWith('no_battle'),
      );
    });
  });

  group(AppwriteSectionLogFiles, () {
    late _MockStorage storage;
    late AppwriteSectionLogFiles files;

    setUp(() {
      storage = _MockStorage();
      files = AppwriteSectionLogFiles(storage);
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
