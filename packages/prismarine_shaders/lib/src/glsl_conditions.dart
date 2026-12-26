/// Returns [source] without the lines that its `#if`, `#ifdef`, `#ifndef`,
/// `#elif` and `#else` blocks leave out, as impellerc's preprocessor leaves
/// them out with the macros in [defines] and those that [source] defines.
///
/// A condition is a C integer expression with `defined`, unary and binary
/// operators, `?:` and parentheses. A name without a definition counts as 0.
/// The macros that impellerc defines for every backend, `IMPELLER_DEVICE`,
/// `VULKAN`, `GL_core_profile` and `__VERSION__`, are defined. A condition
/// is evaluated once for each of the impellerc [backends], such as
/// `metal_desktop` with `IMPELLER_TARGET_METAL` defined. A block whose `#if`
/// differs between them is left out whole. It can hold what is a program's own
/// matter, such as the types of its local values, and no declaration of an
/// input, an output or a resource, which one record describes for all backends.
/// Throws a [FormatException] that starts with [where] for such a declaration,
/// for a condition that is not valid, for an `#elif` that differs between
/// backends, for unbalanced blocks and for a condition that reads the macro
/// of an extension, such as `GL_EXT_samplerless_texture_functions`.
String resolveConditions(
  String source, {
  Map<String, String> defines = const {},
  Iterable<String> backends = const ['metal_desktop', 'vulkan'],
  String where = 'source',
}) {
  final targets = [
    for (final b in backends)
      _backendMacros[b] ??
          (throw ArgumentError.value(b, 'backends', 'is not a backend')),
  ];
  if (targets.isEmpty) targets.add(const {});
  final version = RegExp(r'^\s*#\s*version\s+(\d+)', multiLine: true);
  // A null value marks a macro with parameters.
  final macros = <String, String?>{
    'IMPELLER_DEVICE': '',
    'VULKAN': '100',
    'GL_core_profile': '1',
    '__VERSION__': ?version.firstMatch(source)?[1],
    ...defines,
  };
  // Null for a condition that differs between the backends.
  int? valueOf(String text, String at) {
    final value = _evaluate(text, macros, targets.first, at);
    for (final target in targets.skip(1)) {
      if (_evaluate(text, macros, target, at) != value) return null;
    }
    return value;
  }

  int evaluate(String text, String at) =>
      valueOf(text, at) ??
      (throw FormatException(
        '$at: "$text" differs between the backends ${backends.join(', ')}. '
        'One record holds for all of them.',
      ));

  final stack = <_Block>[];
  final out = StringBuffer();
  final lines = source.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final first = i;
    var logical = lines[i];
    while (logical.endsWith(r'\') && i + 1 < lines.length) {
      logical = '${logical.substring(0, logical.length - 1)} ${lines[++i]}';
    }
    final active = stack.isEmpty || stack.last.on;
    final d = _directive.firstMatch(logical);
    if (d == null) {
      if (active) {
        _writeLines(out, lines, first, i);
      } else if (_declaration.hasMatch(logical) &&
          stack.any((b) => b.differs)) {
        throw FormatException(
          '$where:${first + 1}: "${logical.trim()}" is in a block that differs '
          'between the backends ${backends.join(', ')}. One record holds for '
          'all of them.',
        );
      }
      continue;
    }
    final at = '$where:${first + 1}';
    final rest = d[2]!.replaceAll(_comment, ' ').trim();
    // Opens a block whose condition [text] counts as [want] when it is not 0.
    void open(String text, {bool want = true}) {
      final value = active ? valueOf(text, at) : 0;
      stack.add(
        _Block(active, active && value != null && (value != 0) == want)
          ..differs = value == null,
      );
    }

    switch (d[1]) {
      case 'if':
        open(rest);
      case 'ifdef' || 'ifndef':
        open('defined ${active ? _name(rest, at) : ''}', want: d[1] == 'ifdef');
      case 'elif':
        final b = _open(stack, 'elif', at);
        b.on = !b.taken && b.outer && !b.differs && evaluate(rest, at) != 0;
        b.taken = b.taken || b.on;
      case 'else':
        final b = _open(stack, 'else', at)..sawElse = true;
        b.on = b.outer && !b.taken && !b.differs;
        b.taken = true;
      case 'endif':
        _open(stack, 'endif', at, afterElse: true);
        stack.removeLast();
      default:
        if (!active) continue;
        if (d[1] == 'define') {
          final m = RegExp(r'^(\w+)(\()?\s*(.*)$').firstMatch(rest);
          if (m == null) throw FormatException('$at: #define has no name');
          macros[m[1]!] = m[2] != null ? null : m[3]!.trim();
        } else if (d[1] == 'undef') {
          macros.remove(_name(rest, at));
        }
        _writeLines(out, lines, first, i);
    }
  }
  if (stack.isNotEmpty) {
    throw FormatException('$where: an #if block has no #endif');
  }
  return out.toString();
}

/// The macros that impellerc defines for each backend.
const _backendMacros = {
  'metal_desktop': {'IMPELLER_TARGET_METAL', 'IMPELLER_TARGET_METAL_DESKTOP'},
  'metal_ios': {'IMPELLER_TARGET_METAL', 'IMPELLER_TARGET_METAL_IOS'},
  'vulkan': {'IMPELLER_TARGET_VULKAN'},
  'opengl_es': {'IMPELLER_TARGET_OPENGLES'},
  'opengl_desktop': {'IMPELLER_TARGET_OPENGL'},
};

final _directive = RegExp(r'^\s*#\s*(\w+)\b(.*)$');
final _comment = RegExp(r'/\*.*?\*/|//.*$');
final _token = RegExp(
  r'\s*(?:(0[xX][0-9a-fA-F]+|\d+)[uUlL]*|([A-Za-z_]\w*)'
  r'|(&&|\|\||==|!=|<=|>=|<<|>>|[-+*/%<>!~&|^()?:]))',
);

/// A line that declares an input, an output or a resource of a program.
final _declaration = RegExp(
  r'^\s*(layout\b|uniform\b|buffer\b|shared\b|flat\b|smooth\b|centroid\b'
  r'|noperspective\b|(in|out)\s+\w+\s+\w+\s*(\[|;))',
);

/// One open `#if` block. [outer] is true when the lines around the block are
/// kept, [on] when the lines of its current branch are kept, [taken] when
/// one of its branches was kept and [differs] when its condition is not the same
/// for all backends.
class _Block {
  _Block(this.outer, this.on) : taken = on;
  final bool outer;
  bool on;
  bool taken;
  bool sawElse = false;
  bool differs = false;
}

void _writeLines(StringBuffer out, List<String> lines, int from, int to) {
  for (var k = from; k <= to; k++) {
    out.writeln(lines[k]);
  }
}

_Block _open(
  List<_Block> stack,
  String directive,
  String at, {
  bool afterElse = false,
}) {
  if (stack.isEmpty) {
    throw FormatException('$at: #$directive without an #if');
  }
  if (!afterElse && stack.last.sawElse) {
    throw FormatException('$at: #$directive after #else');
  }
  return stack.last;
}

String _name(String rest, String at) {
  final m = RegExp(r'^\w+$').firstMatch(rest);
  if (m == null) throw FormatException('$at: "$rest" is not a macro name');
  return m[0]!;
}

bool _isDefined(
  String name,
  Map<String, String?> macros,
  Set<String> target,
  String at,
) {
  if (macros.containsKey(name) || target.contains(name)) return true;
  if (name.startsWith('GL_') && name != 'GL_ES' && name != 'GL_SPIRV') {
    throw FormatException(
      '$at: the record does not know whether the extension macro $name is '
      'defined. Test a macro of the program instead.',
    );
  }
  return false;
}

/// Evaluates the condition [text] with [macros] and the macros of the
/// backend in [target] by precedence climbing.
int _evaluate(
  String text,
  Map<String, String?> macros,
  Set<String> target,
  String at,
) {
  final tokens = _expand(_tokens(text, at), macros, target, at, const {});
  var p = 0;
  Never fail(String what) => throw FormatException('$at: $what in "$text"');
  String? peek() => p < tokens.length ? tokens[p] : null;
  String next() => p < tokens.length ? tokens[p++] : fail('a missing value');

  late int Function() expression;
  int unary() {
    final t = next();
    switch (t) {
      case '!':
        return unary() == 0 ? 1 : 0;
      case '~':
        return ~unary();
      case '-':
        return -unary();
      case '+':
        return unary();
      case '(':
        final v = expression();
        if (next() != ')') fail('a missing ")"');
        return v;
    }
    final hex = t.startsWith(RegExp('0[xX]'));
    final radix = hex ? 16 : (t.startsWith('0') && t.length > 1 ? 8 : 10);
    return int.tryParse(hex ? t.substring(2) : t, radix: radix) ??
        fail('the token "$t"');
  }

  int binary(int min) {
    var left = unary();
    while (true) {
      final op = peek();
      final level = _levels[op];
      if (level == null || level < min) return left;
      p++;
      final right = binary(level + 1);
      if ((op == '/' || op == '%') && right == 0) fail('a division by 0');
      left = switch (op) {
        '||' => left != 0 || right != 0 ? 1 : 0,
        '&&' => left != 0 && right != 0 ? 1 : 0,
        '|' => left | right,
        '^' => left ^ right,
        '&' => left & right,
        '==' => left == right ? 1 : 0,
        '!=' => left != right ? 1 : 0,
        '<' => left < right ? 1 : 0,
        '>' => left > right ? 1 : 0,
        '<=' => left <= right ? 1 : 0,
        '>=' => left >= right ? 1 : 0,
        '<<' => left << right,
        '>>' => left >> right,
        '+' => left + right,
        '-' => left - right,
        '*' => left * right,
        '/' => left ~/ right,
        _ => left.remainder(right),
      };
    }
  }

  expression = () {
    final condition = binary(1);
    if (peek() != '?') return condition;
    p++;
    final a = expression();
    if (next() != ':') fail('a missing ":"');
    final b = expression();
    return condition != 0 ? a : b;
  };
  final value = expression();
  if (p != tokens.length) fail('the token "${tokens[p]}"');
  return value;
}

const _levels = {
  '||': 1,
  '&&': 2,
  '|': 3,
  '^': 4,
  '&': 5,
  '==': 6,
  '!=': 6,
  '<': 7,
  '>': 7,
  '<=': 7,
  '>=': 7,
  '<<': 8,
  '>>': 8,
  '+': 9,
  '-': 9,
  '*': 10,
  '/': 10,
  '%': 10,
};

List<String> _tokens(String text, String at) {
  final tokens = <String>[];
  var p = 0;
  while (p < text.length) {
    final m = _token.matchAsPrefix(text, p);
    if (m == null || m.end == p) {
      if (text.substring(p).trim().isEmpty) break;
      throw FormatException('$at: "${text.substring(p)}" is not a condition');
    }
    final t = m[1] ?? m[2] ?? m[3];
    if (t != null) tokens.add(t);
    p = m.end;
  }
  return tokens;
}

/// Returns [tokens] with `defined` resolved and each macro replaced by its
/// value. A macro in [expanding] is not expanded again and counts as 0 like
/// any other name left over.
List<String> _expand(
  List<String> tokens,
  Map<String, String?> macros,
  Set<String> target,
  String at,
  Set<String> expanding,
) {
  final out = <String>[];
  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    if (t == 'defined') {
      final paren = i + 1 < tokens.length && tokens[i + 1] == '(';
      final k = paren ? i + 2 : i + 1;
      if (k >= tokens.length ||
          (paren && tokens.elementAtOrNull(k + 1) != ')')) {
        throw FormatException('$at: defined without a macro name');
      }
      out.add(_isDefined(tokens[k], macros, target, at) ? '1' : '0');
      i = paren ? k + 1 : k;
    } else if (!RegExp(r'^[A-Za-z_]').hasMatch(t)) {
      out.add(t);
    } else if (_isDefined(t, macros, target, at) && !expanding.contains(t)) {
      final value = macros.containsKey(t) ? macros[t] : '';
      if (value == null) {
        throw FormatException(
          '$at: the macro $t with parameters in a condition',
        );
      }
      out.addAll(
        _expand(_tokens(value, at), macros, target, at, {...expanding, t}),
      );
    } else {
      out.add('0');
    }
  }
  return out;
}
