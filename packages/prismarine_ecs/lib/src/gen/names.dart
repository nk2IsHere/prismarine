import '../schema.dart';

/// The names that a field cannot take. These are the members of a generated
/// table or ref and the reserved words and built-in identifiers of Dart.
final reservedNames = {
  ...'absent add archetypeInfo bindPools bindView changed changedAt changedIn '
          'changedRow chunkInfo closeRefs component frame has hashCode id '
          'idAt idBase index locations lost noSuchMethod poolChanged '
          'poolChangedRow rawF32 rawF64 rawI32 rawI64 rawU16 rawU32 rawU8 ref '
          'remove runtimeType scratchD scratchF scratchL scratchU single '
          'store toString touch track version versionAt versionBase view '
          'viewChunk'
      .split(' '),
  ...'abstract as assert async await base break case catch class const '
          'continue covariant default deferred do dynamic else enum export '
          'extends extension external factory false final finally for '
          'Function get hide if implements import in interface is late '
          'library mixin new null of on operator part required rethrow return '
          'sealed set show static super switch sync this throw true try type '
          'typedef var void when while with yield'
      .split(' '),
};

String tableName(String component) => '${component}Table';
String refName(String component) => '${component}Ref';

String upper(String s) => s[0].toUpperCase() + s.substring(1);
String lower(String s) => s[0].toLowerCase() + s.substring(1);

/// Returns the members that a generated table has for [f].
List<String> memberNames(FieldDef f) {
  final n = f.name, u = upper(n);
  if (f.pool) {
    return [
      n,
      'set$u',
      'write$u',
      'resize$u',
      '${n}Data',
      '${n}Length',
      '${n}Offset',
      '${n}Stride',
      '${n}At',
      'set${u}At',
      '${n}LengthAt',
      '${n}OffsetAt',
    ];
  }
  if (f.count > 1) {
    return [
      n,
      'set$u',
      'read$u',
      'write$u',
      '${n}Stride',
      '${n}At',
      'set${u}At',
      '${n}Base',
    ];
  }
  return [n, 'set$u', '${n}At', 'set${u}At', '${n}Base'];
}
