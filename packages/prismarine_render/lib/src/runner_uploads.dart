// The device buffers of bytes that the GPU reads and the CPU writes once, such
// as the pools of the cooked scenes and inline blocks kept across frames.
part of 'frame_runner.dart';

/// Bytes from this length on go into device-private buffers where the engine
/// writes into them. Smaller bytes go into host-visible buffers.
const _privateFrom = 64 * 1024;

/// True when the engine writes into device-private buffers (flutter_gpu G20).
/// It is read after the first use of the context.
final bool _uploads = gpu.prismarineUploadsSupported;

int _up4(int n) => (n + 3) & ~3;

// alloc-cold: the first use of a bytes object as a buffer.
/// Returns a device buffer of [size] bytes, [bytes] by default, that holds
/// [bytes] at its start. Bytes of [_privateFrom] or more go into
/// device-private memory where the engine writes into it, and the buffer is
/// then rounded up to a multiple of 4 bytes. A discrete GPU reads such a
/// buffer from its own memory, while a host-visible buffer past the small
/// window of host-visible device memory is read across the bus in each frame.
gpu.DeviceBuffer _staticBuffer(Uint8List bytes, {int? size}) {
  final ctx = gpu.gpuContext;
  final n = bytes.length;
  if (!_uploads || n < _privateFrom) {
    if (size == null) {
      return ctx.createDeviceBufferWithCopy(ByteData.sublistView(bytes));
    }
    return ctx.createDeviceBuffer(gpu.StorageMode.hostVisible, size)
      ..overwrite(ByteData.sublistView(bytes))
      ..flush(lengthInBytes: n);
  }
  final b = ctx.createDeviceBuffer(
    gpu.StorageMode.devicePrivate,
    _up4(size ?? n),
  );
  _writeFrom(b, bytes, 0);
  return b;
}

// alloc-cold: a grown block or a new buffer.
/// Writes the bytes of [bytes] from [from] on into [b] at the same offset.
/// The bytes of [b] before [from] are those of [bytes]. A device-private
/// buffer takes the write from [from] rounded down to a multiple of 4, with
/// zeros after the end of [bytes] up to the next multiple of 4.
void _writeFrom(gpu.DeviceBuffer b, Uint8List bytes, int from) {
  if (b.storageMode == gpu.StorageMode.hostVisible) {
    b
      ..overwrite(
        ByteData.sublistView(bytes, from),
        destinationOffsetInBytes: from,
      )
      ..flush(offsetInBytes: from, lengthInBytes: bytes.length - from);
    return;
  }
  final at = from & ~3;
  var src = ByteData.sublistView(bytes, at);
  final length = src.lengthInBytes;
  if (length & 3 != 0) {
    src = ByteData.sublistView(
      Uint8List(_up4(length))..setRange(0, length, bytes, at),
    );
  }
  if (!b.overwrite(src, destinationOffsetInBytes: at)) {
    throw StateError(
      'The upload of ${src.lengthInBytes} bytes at $at into a device-private '
      'buffer of ${b.sizeInBytes} bytes failed.',
    );
  }
}
