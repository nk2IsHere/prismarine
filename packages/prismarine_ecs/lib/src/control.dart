part of 'store.dart';

/// The most systems of one stage.
const maxStageSystems = 64;

/// The bytes of the error text of one worker.
const _errorBytes = 1024;

/// The words of the job of a stage in the control memory of a pool. The
/// writer writes them before it wakes the workers.
abstract final class _Job {
  static const slot = 0;
  static const frame = 1;

  /// 1 when the workers write the slot, 0 over a reader.
  static const writable = 2;
  static const prevFrame = 3;
  static const highWater = 4;
  static const live = 5;
  static const archetypes = 6;
  static const structure = 7;
  static const systems = 8;

  /// 1 once the pool closes.
  static const closing = 9;

  /// The workers that have not finished the stage.
  static const pending = 10;

  /// 1 while the writer waits on the condition variable of the end of a
  /// stage.
  static const writerWaits = 11;

  /// The index of each system of the stage in the systems of the pool and
  /// the frame of its last run.
  static const indices = 16;
  static const sinces = indices + maxStageSystems;

  /// The mask of the components that the stage writes.
  static const writes = sinces + maxStageSystems;
}

/// The words of a worker's block.
abstract final class _Block {
  /// The count of the jobs given to the worker. The writer raises it under
  /// the worker's mutex.
  static const epoch = 0;
  static const state = 1;

  /// The worker's part of the chunk list, from row [fromRow] of chunk [from]
  /// to row [toRow] of chunk [to].
  static const from = 2;
  static const fromRow = 3;
  static const to = 4;
  static const toRow = 5;

  /// The rows of the stage before the worker's part and after its end.
  static const base = 6;
  static const end = 7;

  /// 1 when the job failed, then the bytes of its error text.
  static const failed = 8;
  static const errorLength = 9;

  /// The pages that the worker stamped.
  static const stamps = 10;

  /// The system that failed, its index in the stage.
  static const failedSystem = 11;

  /// The count of each of the worker's logs.
  static const logs = 16;
}

/// The states of a worker.
abstract final class _State {
  static const running = 0;

  /// The worker waits on its condition variable.
  static const waiting = 1;

  /// The worker waits in its event loop for a port message.
  static const idle = 2;

  /// The writer sent the idle worker a port message.
  static const woken = 3;
  static const exited = 4;
}

/// The places of the regions of the control memory of a pool, in bytes from
/// its start. Every region starts at a multiple of 128 bytes.
final class _ControlLayout {
  factory _ControlLayout(int workers, Layout l, int logs) {
    var at = 0;
    int take(int bytes) {
      final start = at;
      at = (at + bytes + 127) & ~127;
      return start;
    }

    final job = take(4 * (_Job.writes + l.slots.maskWords));
    final done = take(2 * syncBytes + syncScratchBytes);
    final blockBytes = (4 * (_Block.logs + logs) + 127) & ~127;
    final blocks = take(blockBytes * workers);
    const syncStride = 2 * syncBytes + syncScratchBytes;
    final syncs = take(syncStride * workers);
    final chunkList = take(4 * l.chunks);
    final stageChunks = take(4 * l.chunks);
    final logAreas = take(4 * l.capacity * logs);
    final pages = l.size >> chunkShift;
    final stamps = take(4 * pages * workers);
    final errors = take(_errorBytes * workers);
    return _ControlLayout._(
      job,
      done,
      blocks,
      blockBytes,
      syncs,
      syncStride,
      chunkList,
      stageChunks,
      logAreas,
      stamps,
      pages,
      errors,
      at,
    );
  }

  _ControlLayout._(
    this.job,
    this.done,
    this.blocks,
    this.blockBytes,
    this.syncs,
    this.syncStride,
    this.chunkList,
    this.stageChunks,
    this.logAreas,
    this.stamps,
    this.pages,
    this.errors,
    this.size,
  );

  final int job;

  /// The mutex, the condition variable and the scratch of the end of a stage.
  final int done;

  /// The workers' blocks, [blockBytes] each.
  final int blocks;
  final int blockBytes;

  /// Each worker's mutex, condition variable and scratch, [syncStride] each.
  final int syncs;
  final int syncStride;
  final int chunkList;
  final int stageChunks;

  /// The area of each log, one word per entity.
  final int logAreas;

  /// The page stamps of each worker, [pages] words each.
  final int stamps;
  final int pages;
  final int errors;
  final int size;

  /// Returns the word of the block of worker [w] in the control memory.
  int block(int w) => (blocks + w * blockBytes) >> 2;

  int mutex(int w) => syncs + w * syncStride;
  int cond(int w) => mutex(w) + syncBytes;
  int scratch(int w) => mutex(w) + 2 * syncBytes;
}

/// The start of a worker isolate. It holds numbers, lists of numbers, the
/// schema, the setup function, the context and ports.
final class _WorkerStart {
  const _WorkerStart(
    this.index,
    this.control,
    this.workers,
    this.schema,
    this.capacity,
    this.pools,
    this.chunks,
    this.archetypes,
    this.room,
    this.addresses,
    this.checked,
    this.logs,
    this.systems,
    this.spin,
    this.park,
    this.setup,
    this.context,
    this.onThread,
    this.reply,
  );

  final int index;
  final int control;
  final int workers;
  final Schema schema;
  final int capacity;
  final List<int> pools;
  final int chunks;
  final int archetypes;
  final Room? room;
  final List<int> addresses;
  final bool checked;

  /// The components that have a log of their own on the workers.
  final List<int> logs;

  /// The number of systems that the setup returns on the writer.
  final int systems;
  final int spin;
  final int park;
  final PoolSetup setup;
  final Object? context;
  final void Function()? onThread;
  final SendPort reply;
}
