import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

/// The layout of the memory between a host and a part. A program is refused
/// when it was built with another number.
const borderLayout = 1;

// The slots of a part's header, 64 bits each. The host writes the first
// seven before the part exists.
const hostIsolateSlot = 0;
const hostAnswerSlot = 1;
const nativeCallSlot = 2;
const nativeCurrentSlot = 3;

/// The time limit of the running call in milliseconds, 0 for none.
const limitSlot = 4;

/// Odd while a call runs. Each call adds two.
const turnSlot = 5;

/// The number of the running call.
const numberSlot = 6;

const partIsolateSlot = 7;
const partCallSlot = 8;

/// The address of the function that shuts the part's isolate down.
const partEndSlot = 9;

/// The state of the last call, one of the numbers below.
const stateSlot = 10;

/// The state of the last request, [doneState] or [threwState].
const requestStateSlot = 11;

/// 1 once the watcher ordered the part to stop.
const orderedSlot = 12;
const textLengthSlot = 13;

// The first of the three slots of each area, which are its address, its
// capacity and its used bytes.
const inputSlot = 16;
const outputSlot = 19;
const requestsSlot = 22;

const headerSlots = 32;

/// The bytes that an exception's text and stack take at most.
const textBytes = 16384;
const headerBytes = headerSlots * 8 + textBytes;

const doneState = 0;
const threwState = 1;

/// The state that the host sets before a call. A call that leaves it was cut
/// off.
const cutState = 2;

// The numbers of the calls and requests that the package makes itself.
const startNumber = -1;
const stopNumber = -2;
const growOutputNumber = -3;
const growRequestsNumber = -4;

// The slots of a program's block.
const programEndedSlot = 0;

/// The count of the parts that isolates have joined or are joining.
const programJoinedSlot = 9;

/// The first address of the functions that make a part, in the order of the
/// parts' names.
const programPartsSlot = 1;
const maxParts = 8;

/// The header of a part or the block of a program, with the text beside it.
final class PartHeader {
  PartHeader(this.address)
    : slots = Pointer<Int64>.fromAddress(address).asTypedList(headerSlots),
      _text = Pointer<Uint8>.fromAddress(address + headerSlots * 8)
          .asTypedList(textBytes);

  final int address;
  final Int64List slots;
  final Uint8List _text;

  // alloc-cold: the text of an exception
  /// Keeps the text of [error] with its [stack] for the other side.
  void writeError(Object error, StackTrace stack) {
    try {
      writeText('$error\n$stack');
    } catch (_) {
      writeText('An exception of type ${error.runtimeType}\n$stack');
    }
  }

  // alloc-cold: an exception or the end of a program
  /// Keeps [text], or as much of it as there is room for.
  void writeText(String text) {
    final all = utf8.encode(text);
    final length = all.length < textBytes ? all.length : textBytes;
    _text.setRange(0, length, all);
    slots[textLengthSlot] = length;
  }

  // alloc-cold: an exception or the end of a program
  /// The text that the other side kept.
  String readText() => utf8.decode(
    Uint8List.sublistView(_text, 0, slots[textLengthSlot]),
    allowMalformed: true,
  );
}

/// A piece of memory that the host and a part of a program both see. The
/// lists below show the same bytes. They change when the area grows. Keep
/// them no longer than one call.
final class ProgramArea {
  ProgramArea(this._header, this._slot, this._grow) {
    refresh();
  }

  final Int64List _header;
  final int _slot;
  final void Function(int bytes) _grow;
  int _address = 0;

  late Uint8List bytes;
  late Int32List words;
  late Int64List ints;
  late Float32List singles;
  late Float64List floats;

  /// The size in bytes.
  int get capacity => _header[_slot + 1];

  /// The bytes in use, a number that either side sets for the other.
  int get used => _header[_slot + 2];
  set used(int bytes) => _header[_slot + 2] = bytes;

  /// Makes room for [size] bytes and keeps the bytes that are there. Throws
  /// a [StateError] during a step, in which an area keeps its size.
  void reserve(int size) {
    if (size > capacity) _grow(size);
  }

  /// Takes the lists anew when the area has moved.
  void refresh() {
    if (_header[_slot] != _address) _move(_header[_slot]);
  }

  // alloc-cold: an area moves when it grows, between two steps
  void _move(int address) {
    _address = address;
    final size = capacity;
    final at = Pointer<Uint8>.fromAddress(address);
    bytes = at.asTypedList(size);
    words = at.cast<Int32>().asTypedList(size >> 2);
    ints = at.cast<Int64>().asTypedList(size >> 3);
    singles = at.cast<Float>().asTypedList(size >> 2);
    floats = at.cast<Double>().asTypedList(size >> 3);
  }
}
