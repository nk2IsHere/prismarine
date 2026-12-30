/// The functions of the programs library, the Rust `cdylib` in native/ that
/// the build hook of the package builds.
@DefaultAsset('package:prismarine_programs/src/native.dart')
library;

import 'dart:ffi';

import 'run_program.dart' show NativeCall;

@Native<Int32 Function(Pointer<Void>)>(symbol: 'prismarine_programs_init')
external int programsInit(Pointer<Void> api);

@Native<IntPtr Function()>(symbol: 'prismarine_programs_current')
external int programsCurrent();

@Native<NativeCall>(symbol: 'prismarine_programs_call')
external int programsCall(
  int isolate,
  int function,
  int argument,
  Pointer<Int64> broken,
);

@Native<NativeCall>(symbol: 'prismarine_programs_ask')
external int programsAsk(
  int isolate,
  int function,
  int argument,
  Pointer<Int64> broken,
);

@Native<Int64 Function(Pointer<Int64>, Int64)>(
  symbol: 'prismarine_programs_add',
  isLeaf: true,
)
external int programsAdd(Pointer<Int64> slot, int by);

@Native<Void Function(Pointer<Void>)>(symbol: 'prismarine_programs_abandoned')
external void programsAbandoned(Pointer<Void> name);

/// The address of [programsAsk], which a program calls the host with.
int get programsAskAddress =>
    Native.addressOf<NativeFunction<NativeCall>>(programsAsk).address;

/// The address of [programsCurrent].
int get programsCurrentAddress =>
    Native.addressOf<NativeFunction<IntPtr Function()>>(programsCurrent)
        .address;
