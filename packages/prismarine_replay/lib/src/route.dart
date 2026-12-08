import 'dart:convert';
import 'dart:io';

import 'route_hash.dart';

/// The format of a route. The header line is a JSON object whose first key
/// is [marker] with [version] as its value.
final class RouteFormat {
  const RouteFormat(this.marker, {this.version = 1});
  final String marker;
  final int version;
}

/// A change that the host made to the simulation outside its input. A
/// route records it under the `host` key of the next frame line.
abstract interface class HostChange {
  /// The change as a JSON value.
  Object toJson();
}

/// Records a route, one line per frame after a header line. The recorder
/// keeps its lines in memory until [recordTo] gives it a file. From then on
/// it keeps none and the file holds the route.
class RouteRecorder {
  /// Starts a route with [header], the fields after the marker of [format].
  RouteRecorder(RouteFormat format, Map<String, Object?> header, {IOSink? sink})
    : _sink = sink {
    final line = jsonEncode(<String, Object?>{
      format.marker: format.version,
      ...header,
    });
    _keep(line);
    routeHash = routeLineHash(routeHashSeed, line);
    _sink?.writeln(line);
  }

  /// Goes on from [lines], the header and the first frames of a route. A run
  /// restored from a snapshot taken after them records on.
  RouteRecorder.resume(List<String> lines, {IOSink? sink}) : _sink = sink {
    var h = routeHashSeed;
    for (final l in lines) {
      _keep(l);
      h = routeLineHash(h, l);
      _sink?.writeln(l);
    }
    routeHash = h;
  }

  /// The lines that wait in memory for the next write to the file, about a
  /// second of frames or 64 KB at most.
  static const _flushLines = 120, _flushChars = 64 << 10;

  final IOSink? _sink;
  final _lines = <String>[];
  final _changes = <HostChange>[];
  RandomAccessFile? _file;
  String? _path;
  final _pending = StringBuffer();
  int _pendingLines = 0;
  int _count = 0;

  /// The hash after the last line.
  int routeHash = routeHashSeed;

  /// Called with each frame line as it is recorded.
  void Function(String line)? onLine;

  /// The frames recorded so far.
  int get frames => _count - 1;

  /// The file that holds the route, set by [recordTo].
  String? get path => _path;

  /// The lines held in memory. A recorder with a file holds only those that
  /// wait for the next write, at most about a second of frames.
  int get linesInMemory => _path == null ? _lines.length : _pendingLines;

  /// The lines so far, header first. A recorder with a file reads them from
  /// the file.
  List<String> get lines =>
      _path == null ? _lines : const LineSplitter().convert(toJsonLines());

  /// Queues [change] for the next frame line.
  void hostChange(HostChange change) => _changes.add(change);

  /// Records a frame of [dt] seconds with the game's [fields] after `dt` and
  /// the queued host changes after them. Returns the line.
  String addFrame(double dt, Map<String, Object?> fields) {
    final line = jsonEncode(<String, Object?>{
      'dt': dt,
      ...fields,
      if (_changes.isNotEmpty) 'host': [for (final c in _changes) c.toJson()],
    });
    _changes.clear();
    _keep(line);
    routeHash = routeLineHash(routeHash, line);
    _sink?.writeln(line);
    onLine?.call(line);
    return line;
  }

  void _keep(String line) {
    _count++;
    if (_path == null) {
      _lines.add(line);
      return;
    }
    if (_file == null) return;
    _pending
      ..write(line)
      ..writeCharCode(0x0a);
    if (++_pendingLines >= _flushLines || _pending.length >= _flushChars) {
      flush();
    }
  }

  /// Writes the route to a new file at [path]: the lines so far at once and
  /// each later line within about a second. The recorder keeps no line in
  /// memory from then on.
  void recordTo(String path) {
    final head = _count == 0 ? '' : toJsonLines();
    close();
    final file = File(path).openSync(mode: FileMode.write)
      ..writeStringSync(head);
    _lines.clear();
    _file = file;
    _path = path;
  }

  /// Writes the lines that wait in memory to the file.
  void flush() {
    final file = _file;
    if (file == null || _pendingLines == 0) return;
    file.writeStringSync(_pending.toString());
    _pending.clear();
    _pendingLines = 0;
  }

  /// Writes the waiting lines and closes the file. The route stays readable
  /// through [lines] and [toJsonLines]. Later frames add to [frames] and
  /// [routeHash] but are not kept.
  void close() {
    flush();
    _file?.closeSync();
    _file = null;
  }

  /// Returns the route so far as JSON lines.
  String toJsonLines() {
    final p = _path;
    if (p == null) return '${_lines.join('\n')}\n';
    flush();
    return File(p).readAsStringSync();
  }
}

/// Reads a route and plays its frames in order. The header holds `seed`
/// and, optionally, `t0` and `frame0`.
class RouteReader {
  /// Reads [raw], a header line and frame lines. Throws a [FormatException]
  /// when the first line has no marker of [format].
  RouteReader(List<String> raw, {required RouteFormat format, this.path})
    : _hashes = _hashesOf(raw),
      _frames = [for (final l in raw.skip(1)) _decode(l)],
      header = raw.isEmpty ? const {} : _decode(raw.first) {
    if (raw.isEmpty || header[format.marker] == null) {
      throw FormatException('not a route: no ${format.marker} header line');
    }
    seed = (header['seed']! as num).toInt();
  }

  static Map<String, Object?> _decode(String line) =>
      jsonDecode(line) as Map<String, Object?>;

  static List<int> _hashesOf(List<String> raw) {
    final hashes = <int>[];
    var hash = routeHashSeed;
    for (final l in raw) {
      hashes.add(hash = routeLineHash(hash, l));
    }
    return hashes;
  }

  /// Splits [text] into its lines without the blank ones.
  static List<String> splitLines(String text) => const LineSplitter()
      .convert(text)
      .where((l) => l.trim().isNotEmpty)
      .toList();

  /// The file that the route was read from, if any.
  final String? path;

  /// The header line's fields.
  final Map<String, Object?> header;

  /// The seed of the run.
  late final int seed;

  /// The simulated time at the first frame.
  late final double t0 = (header['t0'] as num? ?? 0).toDouble();

  /// The frame count at the first frame.
  late final int frame0 = (header['frame0'] as num? ?? 0).toInt();

  /// The hash after the header and each frame from frame [_base] on.
  final List<int> _hashes;

  /// The frames from frame [_base] on.
  final List<Map<String, Object?>> _frames;
  int _next = 0;
  int _base = 0;

  /// The frames that [forgetPlayed] drops at once.
  static const _forgetStep = 4096;

  /// Adds a frame line at the end, for a route read while it is recorded.
  void addLine(String line) {
    _hashes.add(routeLineHash(_hashes.last, line));
    _frames.add(_decode(line));
  }

  /// Drops the frames played before the last [keep], in steps of a few
  /// thousand. A route read while it is recorded then holds about as many
  /// frames as it has not played yet. [frameAt], [hashAt] and [skipTo] no
  /// longer reach the dropped frames.
  void forgetPlayed({int keep = 1}) {
    final drop = _next - keep - _base;
    if (drop < _forgetStep) return;
    _frames.removeRange(0, drop);
    _hashes.removeRange(0, drop);
    _base += drop;
  }

  /// Returns the route hash after the header and the first [frames] frames.
  int hashAt(int frames) => _hashes[frames - _base];

  /// The frames in the route.
  int get length => _base + _frames.length;

  /// The frames left to play.
  int get remaining => length - _next;

  /// The frames played so far.
  int get played => _next;

  /// Returns frame [i], from 0.
  Map<String, Object?> frameAt(int i) => _frames[i - _base];

  /// Returns the next frame and moves past it, or null at the end.
  Map<String, Object?>? next() =>
      _next < length ? _frames[_next++ - _base] : null;

  /// Moves to the point after [frames] frames, for a sim restored from a
  /// snapshot taken there.
  void skipTo(int frames) {
    if (frames < _base || frames > length) {
      throw RangeError.range(frames, _base, length, 'frames');
    }
    _next = frames;
  }

  /// Returns the header and the first [frames] frame lines as written in
  /// [path].
  List<String> prefixLines(int frames) {
    final p = path;
    if (p == null) throw StateError('a route read from no file');
    return splitLines(File(p).readAsStringSync()).take(frames + 1).toList();
  }
}
