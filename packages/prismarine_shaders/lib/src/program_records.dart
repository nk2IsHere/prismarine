import 'dart:io';

import 'shader_interface.dart';

/// Returns the interface of every program of the program tree in
/// [programs], by entry id such as `Pbr/lit.frag`, in the JSON form of
/// [shaderInterface] with the fields of [forms] for its id added. A program
/// is read with its includes in place and the lines that its `#ifdef`,
/// `#ifndef` and `#if` blocks leave out removed. An `#if` resolves a name
/// defined as a number, such as `#if GLOW` or `#if !GLOW`, and keeps both
/// sides of any other condition. The files of a `bodies` folder are includes
/// and have no record.
Map<String, Object?> programRecords(
  String programs, {
  Map<String, Map<String, Object?>> forms = const {},
}) {
  final source = Directory(programs);
  final records = <String, Object?>{};
  final files = source.listSync(recursive: true).whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    final id = f.path.substring(source.path.length + 1).replaceAll(r'\', '/');
    if (id.split('/').contains('bodies')) continue;
    final stage = switch (id.split('.').last) {
      'vert' => 'vertex',
      'comp' => 'compute',
      _ => 'pixel',
    };
    records[id] = {
      ...shaderInterface(_expand(f, source), stage),
      ...?forms[id],
    };
  }
  return records;
}

String _expand(File f, Directory root) {
  final defined = <String, String>{};
  // Per open block, whether its lines are kept and whether a branch of it
  // was taken.
  final active = <bool>[];
  final taken = <bool>[];
  bool? test(String condition) {
    final m = RegExp(r'^(!?)\s*(\w+)$').firstMatch(condition.trim());
    if (m == null) return null;
    final v = defined[m[2]];
    if (v == null) return m[1]!.isNotEmpty;
    final n = num.tryParse(v);
    if (n == null) return null;
    return (n != 0) != m[1]!.isNotEmpty;
  }

  final out = StringBuffer();
  for (final line in _included(f, root).split('\n')) {
    final t = line.trim();
    final outer = active.every((a) => a);
    if (t.startsWith('#ifdef ') || t.startsWith('#ifndef ')) {
      final name = t.split(RegExp(r'\s+'))[1];
      final on = defined.containsKey(name) == t.startsWith('#ifdef ');
      active.add(on);
      taken.add(on);
    } else if (t.startsWith('#if ')) {
      final on = test(t.substring(4)) ?? true;
      active.add(on);
      taken.add(on);
    } else if (t.startsWith('#elif ')) {
      final on = !taken.last && (test(t.substring(6)) ?? true);
      active.last = on;
      taken.last = taken.last || on;
    } else if (t.startsWith('#else')) {
      active.last = !taken.last;
      taken.last = true;
    } else if (t.startsWith('#endif')) {
      active.removeLast();
      taken.removeLast();
    } else if (outer) {
      if (t.startsWith('#define ')) {
        final parts = t.split(RegExp(r'\s+'));
        defined[parts[1]] = parts.length > 2 ? parts[2] : '';
      }
      out.writeln(line);
    }
  }
  return out.toString();
}

String _included(File f, Directory root) =>
    f.readAsStringSync().replaceAllMapped(
      RegExp(r'#include "([^"]+)"'),
      (m) => _included(File('${root.path}/${m[1]}'), root),
    );
