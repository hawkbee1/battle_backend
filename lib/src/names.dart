import 'package:battle_backend/src/refused.dart';
import 'package:battle_backend/src/rows.dart';
import 'package:battle_rules/battle_rules.dart';
import 'package:hawkbee_schema/hawkbee_schema.dart';

/// {@template names}
/// The names a player gives his section and its units (decisions 260,
/// 261; UNIT-45, UNIT-46), at any time, in the section's row. The host
/// never sees them: a unit bought in a running battle is named by its ID
/// alone, so the ID is not checked against the section's units; a name
/// is read only for the section's own units, so a name given to another
/// ID is never shown.
/// {@endtemplate}
final class Names {
  /// {@macro names}
  const new({required this.rows});

  /// The tables.
  final Rows rows;

  /// The player [caller] names his section [sectionId], or its unit
  /// [unitId] when given, [name]; an empty [name] gives back the drawn
  /// one (Q-UNIT-34). Gives the section after it.
  Future<SectionRow> rename({
    required String caller,
    required String sectionId,
    required String name,
    String? unitId,
  }) async {
    final section = SectionRow.fromData(
      sectionId,
      await rows.get(AppwriteIds.sectionsTableId, sectionId) ??
          (throw Refused.unknown('section')),
    );
    if (section.accountId != caller) {
      throw const Refused('not_your_section', status: 403);
    }
    final String? given;
    try {
      given = checkedName(name);
    } on FormatException {
      throw const Refused('bad_name', status: 400);
    }
    final SectionRow renamed;
    if (unitId == null) {
      renamed = section.copyWith(name: () => given);
    } else {
      if (unitId.isEmpty || unitId.length > maxUnitIdLength) {
        throw const Refused('bad_unit', status: 400);
      }
      if (given != null &&
          !section.unitNames.containsKey(unitId) &&
          section.unitNames.length >= maxUnitNames) {
        throw const Refused('too_many_names', status: 400);
      }
      renamed = section.copyWith(
        unitNames: {
          for (final MapEntry(:key, :value) in section.unitNames.entries)
            if (key != unitId) key: value,
          unitId: ?given,
        },
      );
    }
    // Only the name columns: a carry-over or a guild may write the rest of
    // the row meanwhile (Wars.end, Guilds).
    final data = renamed.toData();
    await rows.update(AppwriteIds.sectionsTableId, sectionId, {
      if (unitId == null)
        'name': data['name']
      else
        'unit_names': data['unit_names'],
    });
    return renamed;
  }
}
