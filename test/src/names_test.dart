import 'package:battle_backend/battle_backend.dart';
import 'package:hawkbee_schema/hawkbee_schema.dart';
import 'package:test/test.dart';

import '../helpers/backend.dart';

void main() {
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

  group('UNIT-46 a section name', () {
    test('a new section shows its drawn name', () async {
      final section = await b.section(mine);

      expect(section.name, isNull);
      expect(section.shownName, equals(drawnSectionName(mine)));
    });

    test('its player renames it, trimmed', () async {
      final renamed = await rename('  Blue One ');

      expect(renamed.name, equals('Blue One'));
      expect((await b.section(mine)).shownName, equals('Blue One'));
    });

    test('an empty name gives back the drawn one', () async {
      await rename('Blue One');
      await rename(' ');

      expect((await b.section(mine)).name, isNull);
    });
  });

  group('UNIT-45 a unit name', () {
    test('a new section commander shows his drawn name', () async {
      final section = await b.section(mine);
      final commander = section.kept.units.single.id;

      expect(section.unitName(commander), equals(drawnUnitName(commander)));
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

      expect((await b.section(mine)).unitName('unit-3'), equals('Joe'));
    });

    test('an empty name gives back the drawn one', () async {
      await rename('Big Joe', unitId: 'unit-3');
      await rename('Tiny', unitId: 'unit-4');
      await rename('', unitId: 'unit-3');

      final section = await b.section(mine);
      expect(section.unitNames, equals({'unit-4': 'Tiny'}));
      expect(section.unitName('unit-3'), equals(drawnUnitName('unit-3')));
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
      expect(() => rename('a\tb', unitId: 'unit-3'), refused('bad_name', 400));
    });

    test('an empty or 65-character unit ID', () {
      expect(() => rename('Joe', unitId: ''), refused('bad_unit', 400));
      expect(
        () => rename('Joe', unitId: 'u' * (maxUnitIdLength + 1)),
        refused('bad_unit', 400),
      );
    });

    test('takes a 64-character unit ID and a commander ID of 42', () async {
      final id = 'u' * maxUnitIdLength;
      await rename('Joe', unitId: id);

      final commander = '$mine-commander';
      await rename('Big Joe', unitId: commander);

      final section = await b.section(mine);
      expect(section.unitName(id), equals('Joe'));
      expect(section.unitName(commander), equals('Big Joe'));
    });
  });
}
