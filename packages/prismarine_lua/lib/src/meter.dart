// Limits for chunks that the host does not trust, such as the scripts of a
// mod. A metered chunk's code is rewritten when it loads. Each entry of a
// function and each backward jump then charges one step to the meter. Other
// chunks run the code that they had.

import 'dart:typed_data';

import 'opcodes.dart';
import 'proto.dart';
import 'state.dart';

/// The steps that the chunks of one [name] may take until the host calls
/// [refill], such as once a tick. A step is an entry of a function or a turn
/// of a loop. Steps and not time make a replay stop at the same place.
class LuaMeter {
  LuaMeter(this.name, this.limit) : left = limit;

  final String name;

  /// The steps after each [refill].
  int limit;
  int left;

  /// True once the steps ran out or the host called [stop]. Each function
  /// of the metered chunks then raises an error as it starts.
  bool get stopped => reason != null;

  /// The text of that error after the position, null until the meter stops.
  String? get reason => _reason;
  String? _reason;

  /// Allows [limit] steps again unless the meter is [stopped].
  void refill() {
    if (!stopped) left = limit;
  }

  // alloc-cold: a metered chunk's end.
  /// Ends the chunks of this meter for good, for [reason] unless they have
  /// ended before.
  void stop([String? reason]) {
    _reason ??= reason ?? "'$name' is stopped";
    left = 0;
  }
}

/// The meters of a VM by name and its limit for the length of a string.
class LuaMeters {
  final _byName = <String, LuaMeter>{};

  /// The steps of a meter that is made without a limit of its own, such as
  /// one that a snapshot names.
  int defaultLimit = 1000000;

  /// The longest string that `..`, `string.rep`, `string.gsub` and
  /// `table.concat` make in this VM.
  int maxString = 1 << 62;

  bool get isEmpty => _byName.isEmpty;
  Iterable<LuaMeter> get all => _byName.values;

  // alloc-cold: when a chunk loads.
  /// Returns the meter [name], made with [limit] steps when it is new.
  LuaMeter operator [](String name) =>
      _byName[name] ??= LuaMeter(name, defaultLimit);
}

/// The meter of the Lua function that called the running native, found past
/// the natives between them, or null.
LuaMeter? callerMeter(LuaThread L) {
  if (L.vm.meters.isEmpty) return null;
  for (var i = L.ciIndex; i > 0; i--) {
    final c = L.cis[i].cl;
    if (c != null) return c.p.meter;
  }
  return null;
}

/// True when the running native has a Lua function among its callers on this
/// thread.
bool hasLuaCaller(LuaThread L) {
  for (var i = L.ciIndex; i > 0; i--) {
    if (L.cis[i].cl != null) return true;
  }
  return false;
}

// alloc-cold: a metered chunk's end.
/// Raises the error of [m] out of steps and stops it.
Never outOfSteps(LuaThread L, LuaMeter m) {
  m.stop("'${m.name}' ran more than ${m.limit} steps at once and is stopped");
  L.runError(m.reason!);
}

/// Raises an error when a string of [length] is over the limit of the VM.
void checkStringSize(LuaThread L, int length) {
  if (length > L.vm.meters.maxString) {
    L.runError('resulting string too large');
  }
}

/// The instruction that charges a step. It is a jump to the next instruction
/// by its fields, which is how the debug library and a dump read it.
final int _charge = createABx(opCharge, 0, maxArgSBx);

// alloc-cold: once per loaded chunk.
/// Returns [p] and its nested prototypes with their steps charged to
/// [meter]. The first instruction of a function charges its entry. A
/// backward jump goes to a pad behind the code, which charges the turn and
/// jumps on to the target. An inserted instruction has the line of the
/// instruction that leads to it.
LuaProto meteredProto(LuaProto p, LuaMeter meter) {
  final from = p.code, n = from.length;
  final backward = <int>[
    for (var pc = 0; pc < n; pc++)
      if (_jumps(from[pc]) && argSBx(from[pc]) < 0) pc,
  ];
  final code = Uint32List(1 + n + 2 * backward.length);
  code[0] = _charge;
  code.setRange(1, n + 1, from);
  final lines = p.lineInfo.length == n ? Int32List(code.length) : p.lineInfo;
  if (lines.length == code.length) {
    if (n > 0) lines[0] = p.lineInfo[0];
    lines.setRange(1, n + 1, p.lineInfo);
  }
  var pad = n + 1;
  for (final at in backward) {
    final pc = at + 1, i = code[pc];
    final target = pc + 1 + argSBx(i);
    code[pc] = _withSBx(i, pad - (pc + 1));
    code[pad] = _charge;
    code[pad + 1] = createABx(Op.JMP, 0, target - (pad + 2) + maxArgSBx);
    if (lines.length == code.length) {
      lines[pad] = lines[pad + 1] = p.lineInfo[at];
    }
    pad += 2;
  }
  return LuaProto(
    lineDefined: p.lineDefined,
    lastLineDefined: p.lastLineDefined,
    numParams: p.numParams,
    isVararg: p.isVararg,
    varargFlags: p.varargFlags,
    maxStackSize: p.maxStackSize,
    code: code,
    constants: p.constants,
    protos: [for (final q in p.protos) meteredProto(q, meter)],
    upvalues: p.upvalues,
    source: p.source,
    lineInfo: lines,
    locVars: [
      for (final v in p.locVars) LocVar(v.name, v.startPc + 1, v.endPc + 1),
    ],
  )..meter = meter;
}

bool _jumps(int i) => switch (opOf(i)) {
  Op.JMP || Op.FORLOOP || Op.TFORLOOP => true,
  _ => false,
};

int _withSBx(int i, int sbx) => (i & 0x3FFF) | ((sbx + maxArgSBx) << 14);
