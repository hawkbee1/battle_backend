import 'package:battle_backend/battle_backend.dart';
import 'package:battle_rules/battle_rules.dart';
import 'package:hawkbee_schema/hawkbee_schema.dart';
import 'package:test/test.dart';

import '../helpers/backend.dart';

void main() {
  group(Names, () {
    late Backend b;
    late String mine;
    late String theirs;

    setUp(() async {
      b = Backend();
      await b.wars.create(caller: 'admin', warId: 'w-1');
      mine = (await b.wars.join(caller: 'p-1', warId: 'w-1')).id;
      theirs = (await b.wars.join(caller: 'p-2', warId: 'w-1')).id;
    });

    Future<SectionRow> rename(
      String name, {
      String caller = 'p-1',
      String? section,
      String? unitId,
    }) => b.names.rename(
      caller: caller,
      sectionId: section ?? mine,
      name: name,
      unitId: unitId,
    );

    Matcher refused(String code, int status) => throwsA(
      isA<Refused>()
          .having((r) => r.code, 'code', code)
          .having((r) => r.status, 'status', status),
    );

    group('rename', () {
      group('the row', () {
        test('a rename writes only the name columns, so a carry-over or a '
            'guild writing meanwhile keeps its own', () async {
          final writes = _Writes(b.rows);
          final names = Names(rows: writes);

          await names.rename(caller: 'p-1', sectionId: mine, name: 'Blue One');
          await names.rename(
            caller: 'p-1',
            sectionId: mine,
            name: 'Big Joe',
            unitId: 'unit-3',
          );

          expect(writes.updates, [
            {'name': 'Blue One'},
            {'unit_names': '{"unit-3":"Big Joe"}'},
          ]);
          expect(writes.puts, isZero);
        });
      });

      group('UNIT-46 a section name', () {
        test(
          'a new section has no name given: it shows its drawn one',
          () async {
            final section = await b.section(mine);

            expect(section.name, isNull);
            expect(section.name, isNull);
          },
        );

        test('its player renames it, trimmed', () async {
          final renamed = await rename('  Blue One ');

          expect(renamed.name, equals('Blue One'));
          expect((await b.section(mine)).name, equals('Blue One'));
        });

        test('an empty name gives back the drawn one', () async {
          await rename('Blue One');
          await rename(' ');

          expect((await b.section(mine)).name, isNull);
        });
      });

      group('UNIT-45 a unit name', () {
        test('a new section commander has no name given', () async {
          final section = await b.section(mine);

          expect(section.unitNames, isEmpty);
        });

        test('its player renames a unit, kept beside the others', () async {
          await rename('Big Joe', unitId: 'unit-3');
          await rename('Tiny', unitId: 'unit-4');

          expect(
            (await b.section(mine)).unitNames,
            equals({'unit-3': 'Big Joe', 'unit-4': 'Tiny'}),
          );
        });

        test('a unit renamed again keeps the last name', () async {
          await rename('Big Joe', unitId: 'unit-3');
          await rename('Joe', unitId: 'unit-3');

          expect((await b.section(mine)).unitNames['unit-3'], equals('Joe'));
        });

        test('an empty name gives back the drawn one', () async {
          await rename('Big Joe', unitId: 'unit-3');
          await rename('Tiny', unitId: 'unit-4');
          await rename('', unitId: 'unit-3');

          final section = await b.section(mine);
          expect(section.unitNames, equals({'unit-4': 'Tiny'}));
        });

        test('a unit name leaves the section name alone', () async {
          await rename('Blue One');
          await rename('Big Joe', unitId: 'unit-3');

          expect((await b.section(mine)).name, equals('Blue One'));
        });
      });

      group('Q-UNIT-34 refusals', () {
        test('another player section', () async {
          expect(
            () => rename('Mine now', section: theirs),
            refused('not_your_section', 403),
          );
          expect((await b.section(theirs)).name, isNull);
        });

        test('an unknown section', () {
          expect(
            () => rename('Lost', section: 'nope'),
            refused('unknown_section', 404),
          );
        });

        test('a name of 25 characters once trimmed', () {
          expect(() => rename(' ${'x' * 25} '), refused('bad_name', 400));
        });

        test('a control character', () {
          expect(
            () => rename('a\tb', unitId: 'unit-3'),
            refused('bad_name', 400),
          );
        });

        test('an empty or 65-character unit ID', () {
          expect(() => rename('Joe', unitId: ''), refused('bad_unit', 400));
          expect(
            () => rename('Joe', unitId: 'u' * (maxUnitIdLength + 1)),
            refused('bad_unit', 400),
          );
        });

        test('a section names $maxUnitNames units at most', () async {
          final full = await b.section(mine);
          await b.rows.update(AppwriteIds.sectionsTableId, mine, {
            ...full
                .copyWith(
                  unitNames: {
                    for (var i = 0; i < maxUnitNames; i++) 'unit-$i': 'N$i',
                  },
                )
                .toData(),
          });

          expect(
            () => rename('One more', unitId: 'unit-new'),
            refused('too_many_names', 400),
          );
          await rename('Renamed', unitId: 'unit-0');
          await rename('', unitId: 'unit-1');
          await rename('One more', unitId: 'unit-new');

          final section = await b.section(mine);
          expect(section.unitNames['unit-0'], equals('Renamed'));
          expect(section.unitNames['unit-new'], equals('One more'));
          expect(section.unitNames, hasLength(maxUnitNames));
        });

        test('takes a 64-character unit ID and a commander ID of 42', () async {
          final id = 'u' * maxUnitIdLength;
          await rename('Joe', unitId: id);

          final commander = '$mine-commander';
          await rename('Big Joe', unitId: commander);

          final section = await b.section(mine);
          expect(section.unitNames[id], equals('Joe'));
          expect(section.unitNames[commander], equals('Big Joe'));
        });
      });
    });
  });
}

/// Rows that count whole-row writes and keep the partial ones.
final class _Writes implements Rows {
  new(this.inner);

  final Rows inner;
  final updates = <RowData>[];
  int puts = 0;

  @override
  Future<RowData?> get(String table, String id) => inner.get(table, id);

  @override
  Future<void> put(String table, String id, RowData data) {
    puts++;
    return inner.put(table, id, data);
  }

  @override
  Future<void> update(String table, String id, RowData data) {
    updates.add(data);
    return inner.update(table, id, data);
  }

  @override
  Future<List<Row>> find(String table, Map<String, Object> equal) =>
      inner.find(table, equal);

  @override
  Future<void> delete(String table, String id) => inner.delete(table, id);
}
