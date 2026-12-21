import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:prismarine_lua/prismarine_lua.dart';
import 'package:prismarine_lua_native/prismarine_lua_native.dart';
import 'package:test/test.dart';

import 'support/float_config.dart';

const _compiler = NativeLuaCompiler(mode: LuaNumberMode.float32);

(LuaVm, MemoryLuaHost) _vm() {
  final host = MemoryLuaHost();
  return (
    LuaVm(config: const FloatConfig(), host: host, compiler: _compiler),
    host,
  );
}

Uint8List _text(String s) => Uint8List.fromList(latin1.encode(s));

/// The message of the error that [body] raises in a chunk with [limit]
/// steps.
String _error(String body, {int limit = 10000}) {
  final (vm, _) = _vm();
  vm.meters.defaultLimit = limit;
  final m = vm.meters['mod'];
  try {
    vm.call(vm.load(_text(body), '@mod/a.lua', meter: m), const []);
  } on LuaError catch (e) {
    return e.message;
  }
  return 'none, ${limit - m.left} steps';
}

void main() {
  final programs = File('../prismarine_lua/test/corpus/programs.txt')
      .readAsLinesSync()
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty && !l.startsWith('#'));
  for (final n in programs) {
    // It loads the binary chunks that it dumps.
    if (n == 'str_dump') continue;
    test('metered $n prints what it prints without a meter', () {
      final source = File(
        '../prismarine_lua/test/corpus/$n.lua',
      ).readAsBytesSync();
      String run({required bool metered}) {
        final (vm, host) = _vm();
        vm.meters.defaultLimit = 1 << 40;
        try {
          vm.call(
            vm.load(source, '@$n.lua', meter: metered ? vm.meters['m'] : null),
            const [],
          );
        } on LuaError catch (e) {
          host.out.write('error: ${e.message}\n${e.traceback}\n');
        }
        return host.out.toString();
      }

      expect(run(metered: true), run(metered: false));
    });
  }

  group('a chunk without an end stops', () {
    const out =
        "mod/a.lua:1: 'mod' ran more than 10000 steps at once and is "
        'stopped';
    for (final (name, body) in [
      ('while', 'while true do end'),
      ('repeat', 'repeat until false'),
      ('repeat on a variable', 'local a repeat until a'),
      ('repeat on a comparison', 'local a = 1 repeat until a == 2'),
      ('goto', '::a:: goto a'),
      ('for', 'for i = 1, math.huge do end'),
      ('for in', 'for k in function() return 1 end do end'),
      ('tail call', 'local function f() return f() end f()'),
      (
        'recursion',
        'local function f(n) if n > 0 then f(n - 1) f(n - 1) end end f(99)',
      ),
      ('caught errors', 'while true do pcall(function() error("x") end) end'),
      (
        'caught stops',
        'while true do pcall(function() while true do end end) end',
      ),
      ('loaded text', 'load("while true do end")()'),
      (
        'a comparator',
        'while true do table.sort({3, 2, 1}, function(a, b) '
            'return a < b end) end',
      ),
      (
        'a coroutine',
        'local c = coroutine.wrap(function() while true do '
            'end end) c()',
      ),
      (
        'a pattern',
        'local p = string.rep(".-", 30) .. "b" '
            'string.find(string.rep("a", 200), p)',
      ),
      (
        'a metamethod',
        'local t = setmetatable({}, {__index = function(t, k) '
            'while true do end end}) return t.x',
      ),
    ]) {
      test(name, () {
        final e = _error(body);
        expect(e, contains("'mod' ran more than 10000 steps"));
        if (name == 'while') expect(e, out);
      });
    }
  });

  test('a load through a coroutine or as binary text is refused', () {
    expect(
      _error('local f, e = coroutine.wrap(load)("return 1") error(e, 0)'),
      'load needs a Lua function as its caller',
    );
    expect(
      _error(
        'local f, e = load(string.dump(function() end)) '
        'error(e, 0)',
      ),
      'a metered chunk must be text',
    );
  });

  test('a stopped chunk stays stopped and others run', () {
    final (vm, _) = _vm();
    vm.meters.defaultLimit = 100;
    vm.call(
      vm.load(
        _text(
          'function spin() while true do end end function ok() return 1 end',
        ),
        '@mod/a.lua',
        meter: vm.meters['mod'],
      ),
      const [],
    );
    vm.call(
      vm.load(
        _text('function other() return 2 end'),
        '@b',
        meter: vm.meters['b'],
      ),
      const [],
    );
    String call(String f) {
      try {
        return '${vm.call(vm.globals.get(f), const [])}';
      } on LuaError catch (e) {
        return e.message;
      }
    }

    expect(call('ok'), '[1.0]');
    expect(call('spin'), contains('ran more than 100 steps'));
    for (final m in vm.meters.all) {
      m.refill();
    }
    expect(vm.meters['mod'].stopped, isTrue);
    expect(call('ok'), contains('ran more than 100 steps'));
    expect(call('other'), '[2.0]');
  });

  test('refill gives the steps back', () {
    final (vm, _) = _vm();
    vm.meters.defaultLimit = 100;
    final m = vm.meters['mod'];
    final f = vm.load(_text('for i = 1, 60 do end'), '@mod/a.lua', meter: m);
    for (var i = 0; i < 5; i++) {
      vm.call(f, const []);
      m.refill();
    }
    vm.call(f, const []);
    expect(() => vm.call(f, const []), throwsA(isA<LuaError>()));
  });

  test('strings have a limit', () {
    final (vm, _) = _vm();
    vm.meters.maxString = 1 << 20;
    for (final body in [
      'local s = "ab" while true do s = s .. s end',
      'return string.rep("ab", 1000000)',
      'local s = string.rep("a", 1000000) return s .. s .. s',
      'return (string.gsub(string.rep("a", 1000), ".", string.rep("b", 5000)))',
      'local t = {} for i = 1, 100 do t[i] = string.rep("a", 100000) end '
          'return table.concat(t)',
    ]) {
      expect(
        () => vm.call(
          vm.load(_text(body), '@m', meter: vm.meters['m']),
          const [],
        ),
        throwsA(
          isA<LuaError>().having(
            (e) => e.message,
            'message',
            contains('resulting string too large'),
          ),
        ),
        reason: body,
      );
    }
  });

  test('a chunk without a meter keeps its code', () {
    final (vm, _) = _vm();
    final source = _text('for i = 1, 3 do print(i) end');
    final plain = vm.load(source, '@a').p;
    expect(vm.meters['mod'].stopped, isFalse);
    expect(vm.load(source, '@a').p.code, plain.code);
    expect(plain.code.any((i) => i & 0x3F == opCharge), isFalse);
  });
}
