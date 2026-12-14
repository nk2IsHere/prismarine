// Finds the objects that a later heap snapshot holds and an earlier one of
// the same run does not. --help prints the usage.
import 'dart:io';
import 'dart:typed_data';

import 'package:prismarine_profiler/heap_dominators.dart';
import 'package:vm_service/vm_service.dart';

const _usage = r'''
Finds the young objects of a heap snapshot: the reached objects of <b> whose
identity hash is not in <a>, an earlier snapshot of the same run. These are
the objects made between the two snapshots that are still alive, the
objects that young collections copy and promote. The tool sums their sizes
by class and by holder. The holder of a young object is the nearest object
that dominates it and is not young. It is shown with the classes and fields
on its path from the root.

  dart run tools/profiler/bin/heap_young.dart <a.dartheap> <b.dartheap>
      [--depth=<n>] [--top=<n>]

--depth is the number of steps of the holder's path that are shown, 8 by
default. --top is the number of rows in each list, 40 by default.
''';

String? _opt(List<String> args, String name) {
  for (final a in args) {
    if (a.startsWith('--$name=')) return a.substring(name.length + 3);
  }
  return null;
}

HeapSnapshotGraph _read(String file, {required bool data}) =>
    HeapSnapshotGraph.fromChunks(
      [ByteData.sublistView(File(file).readAsBytesSync())],
      calculateReferrers: false,
      decodeObjectData: data,
      decodeIdentityHashCodes: true,
    );

void main(List<String> args) {
  final files = [
    for (final a in args)
      if (!a.startsWith('--')) a,
  ];
  if (args.contains('--help') || files.length != 2) {
    stdout.write(_usage);
    exit(files.length != 2 && !args.contains('--help') ? 64 : 0);
  }
  final depth = int.tryParse(_opt(args, 'depth') ?? '') ?? 8;
  final top = int.tryParse(_opt(args, 'top') ?? '') ?? 40;
  final sw = Stopwatch()..start();
  final Uint32List earlier;
  {
    final a = _read(files[0], data: false);
    earlier = Uint32List(a.objects.length);
    for (var i = 0; i < a.objects.length; i++) {
      earlier[i] = a.objects[i].identityHashCode;
    }
    earlier.sort();
  }
  stderr.writeln(
    '${files[0]}: ${earlier.length} hashes in '
    '${sw.elapsed.inSeconds} s',
  );
  bool known(int h) {
    var lo = 0, hi = earlier.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (earlier[mid] < h) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo < earlier.length && earlier[lo] == h;
  }

  final g = _read(files[1], data: true);
  final d = HeapDominators(g);
  final objs = g.objects;
  final cls = g.classes;
  stderr.writeln(
    '${files[1]}: ${objs.length} objects, dominated in '
    '${sw.elapsed.inSeconds} s',
  );
  final young = Uint8List(objs.length);
  var youngBytes = 0, youngCount = 0;
  final byClass = <String, int>{};
  for (final v in d.order) {
    final h = objs[v].identityHashCode;
    if (h == 0 || known(h)) continue;
    young[v] = 1;
    youngBytes += d.shallow[v];
    youngCount++;
    final k = cls[objs[v].classId].name;
    byClass[k] = (byClass[k] ?? 0) + d.shallow[v];
  }
  String step(int parent, int child) {
    final f = d.fieldName(parent, child);
    final c = cls[objs[child].classId].name;
    return f == null || f.isEmpty ? c : '.$f $c';
  }

  String pathOf(int h) {
    final parts = <String>[];
    var v = h;
    while (v > 1 && parts.length < depth) {
      final p = d.idom[v];
      parts.add(step(p, v));
      v = p;
    }
    if (v > 1) parts.add('…');
    return parts.reversed.join(' / ');
  }

  final byHolder = <int, int>{};
  final holderCount = <int, int>{};
  for (final v in d.order) {
    if (young[v] == 0) continue;
    var h = d.idom[v];
    while (h > 1 && young[h] == 1) {
      h = d.idom[h];
    }
    byHolder[h] = (byHolder[h] ?? 0) + d.shallow[v];
    holderCount[h] = (holderCount[h] ?? 0) + 1;
  }
  final byPath = <String, int>{};
  final pathCount = <String, int>{};
  byHolder.forEach((h, bytes) {
    final k = pathOf(h);
    byPath[k] = (byPath[k] ?? 0) + bytes;
    pathCount[k] = (pathCount[k] ?? 0) + holderCount[h]!;
  });
  String mb(int b) => (b / 1e6).toStringAsFixed(2).padLeft(8);
  stdout.writeln(
    'young: ${mb(youngBytes)} MB in $youngCount objects of '
    '${d.order.length} reached',
  );
  stdout.writeln('\nby class:');
  for (final e
      in (byClass.entries.toList()..sort((x, y) => y.value - x.value)).take(
        top,
      )) {
    stdout.writeln('${mb(e.value)}  ${e.key}');
  }
  stdout.writeln('\nby holder:');
  for (final e
      in (byPath.entries.toList()..sort((x, y) => y.value - x.value)).take(
        top,
      )) {
    stdout.writeln(
      '${mb(e.value)} ${'${pathCount[e.key]}'.padLeft(8)}  '
      '${e.key}',
    );
  }
}
