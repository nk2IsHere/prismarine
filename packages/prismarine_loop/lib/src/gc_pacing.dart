import 'dart:ui' show DartPerformanceMode, PlatformDispatcher;

/// GC pacing. The Dart VM collects at its normal thresholds and not on the
/// idle notification of the engine. An engine with the call [collect] also
/// collects at the idle point of the frame ([idlePoint]). Collections do not
/// change what the game computes.
///
/// The engine skips its idle notification after a frame in latency mode. The
/// mode is latency from [endFrame] to [beginFrame] and balanced in the frame.
/// The VM does not count GPU memory that awaits finalization. The frames stay
/// balanced through the notification after [pressure] grows by [budget], until
/// it falls back by half or [reliefFrames] pass.
class GcPacing {
  GcPacing({
    required this.enabled,
    this.pressure,
    this.budget = 256 << 20,
    this.reliefFrames = 90,
    this.collect,
    this.busy,
    this.othersBusy,
    this.frameMicros = 16667,
    this.idleMinBytes = 16 << 20,
    this.idleMaxBytes = 64 << 20,
    this.onIdle,
    this.oldSpace,
    this.heap,
    this.compactGrowthBytes,
    this.onCompact,
    this.evacuate,
    this.roundBytes = 16 << 20,
    this.roundLivePercent = 95,
    this.roundEndBytes = 64 << 20,
    this.onRound,
  });

  final bool enabled;

  /// The GPU bytes that are live or await finalization (flutter_gpu
  /// GpuMemory, G8).
  final int Function()? pressure;
  final int budget;
  final int reliefFrames;

  /// Runs the collections of the VM at an idle point with the GC idle call
  /// of flutter_gpu. It takes the time left in microseconds and the least
  /// and the most new-space bytes. Returns the work that ran, 0 for none.
  /// Null on an engine without the call.
  final int Function(int budgetMicros, int minBytes, int maxBytes)? collect;

  /// Returns true while a picture is on its way, with its plan requested and
  /// not recorded. The idle point is then the end of the record and not the
  /// end of the frame.
  final bool Function()? busy;

  /// Returns true while another isolate of the group works on a frame, such
  /// as a game tick that runs while the UI records. A collection stops every
  /// isolate of the group, so the idle point then waits for [othersIdle].
  final bool Function()? othersBusy;

  /// The frame interval of the display.
  int frameMicros;
  final int idleMinBytes;
  final int idleMaxBytes;

  /// Receives the collection of an idle point with the work that ran, its
  /// time and the time it was given, in ms.
  final void Function(int ran, double ms, double budgetMs)? onIdle;

  /// Runs old-space work now through the old-space call of flutter_gpu,
  /// where the request 2 compacts. Null on an engine without the call.
  final int Function(int request)? oldSpace;

  /// Returns a figure of the heap in bytes through the heap call of
  /// flutter_gpu. 0 selects the old space used and 1 its capacity. Null on an
  /// engine without the call.
  final int Function(int which)? heap;

  /// The growth of the capacity of the old space past its size after the
  /// last compaction, 0 before the first, at which the hold of a scene
  /// switch compacts it. Null turns compaction off.
  final int? compactGrowthBytes;

  /// Receives each compaction with its time in ms and the capacity of the
  /// old space before and after it, in bytes.
  final void Function(double ms, int capacityBefore, int capacityAfter)?
  onCompact;

  /// Starts a round of incremental compaction through the evacuation call
  /// of flutter_gpu with the most bytes to move and the fullest page to take,
  /// in percent. Returns 1 when a round started. Null on an engine without
  /// the call, where the hold of a switch compacts instead.
  final int Function(int maxBytes, int maxLivePercent)? evacuate;

  /// The most bytes that one round moves. The pause of the idle point that
  /// finishes a round grows with them.
  final int roundBytes;

  /// The fullest old-space page that a round empties, in percent.
  final int roundLivePercent;

  /// The free room in the old space's pages, capacity less use, under which
  /// a series of rounds ends. A series also ends at a round that gives back
  /// less than a quarter of it.
  final int roundEndBytes;

  /// Receives each finished round with the bytes it moved, the capacity it
  /// gave back and the time of the idle point that finished it, in ms.
  final void Function(int moved, int freed, double ms)? onRound;

  /// The number of rounds finished, as the engine counts them, when the
  /// running round started. Null while no round runs.
  int? _roundFrom;

  /// The number of rounds started.
  int rounds = 0;

  final _clock = Stopwatch()..start();
  int _frameStartUs = 0;

  /// The number of compactions run.
  int compactions = 0;

  /// The capacity of the old space after the last compaction.
  int _compacted = 0;

  /// The time on [_clock] of the last mark started ahead of a switch by
  /// [premark]. Null when none started since the last compaction.
  int? _premarkUs;

  /// The number of marks started ahead of a switch.
  int premarks = 0;

  /// The age in seconds of the early mark that the last compaction of
  /// [switchHold] found. Null when the hold made its own mark.
  double? lastPremarkAge;

  /// Call it when a scene is added or about to open. The mark of the old space
  /// starts now on the helper threads of the VM if the hold of its switch will
  /// compact. A finished mark waits up to 30 s for the hold (dart/0003). The
  /// stop-the-world pause of the hold is then the slide alone. Starts at most
  /// one mark every 10 s.
  void premark() {
    final oldSpace = this.oldSpace, heap = this.heap;
    final growth = compactGrowthBytes;
    if (oldSpace == null || heap == null || growth == null) return;
    if (evacuate != null) return;
    final capacity = heap(1);
    if (capacity < 0 || capacity - _compacted < growth) return;
    final now = _clock.elapsedMicroseconds;
    if (_premarkUs case final at? when now - at < 10000000) return;
    _premarkUs = now;
    if (oldSpace(1) & 1 != 0) premarks++;
  }

  /// Call it in the hold of a scene switch, while the first picture of the
  /// new scene is not painted yet and the screen holds the last one. The old
  /// space of the VM gives pages back only when it is compacted. Once its
  /// capacity grew [compactGrowthBytes] past the size after the last
  /// compaction, it is compacted here with every isolate of the group
  /// stopped. The used size of the old space does not measure free memory,
  /// since it counts every allocation since the last mark, dead or not.
  /// Collections move objects and do not change the state of the game.
  void switchHold() {
    final oldSpace = this.oldSpace, heap = this.heap;
    final growth = compactGrowthBytes;
    if (oldSpace == null || heap == null || growth == null) return;
    if (evacuate != null) return;
    final capacity = heap(1);
    if (capacity < 0 || capacity - _compacted < growth) return;
    final t0 = _clock.elapsedMicroseconds;
    if (oldSpace(2) & 2 == 0) return;
    // A mark older than 30 s was finalized as a sweep in the meantime.
    final at = _premarkUs;
    lastPremarkAge = at != null && t0 - at < 30000000 ? (t0 - at) / 1e6 : null;
    _premarkUs = null;
    compactions++;
    _compacted = heap(1);
    onCompact?.call(
      (_clock.elapsedMicroseconds - t0) / 1000,
      capacity,
      _compacted,
    );
  }

  /// The number of idle points that collected.
  int idleCollections = 0;

  /// The number of idle points that waited for [othersIdle].
  int idleWaits = 0;

  /// The start of the frame whose idle point waits for [othersIdle], or
  /// null when none waits.
  int? _waitingFrom;

  /// Call it when the other isolates finished their work on a frame. The
  /// idle point that waited for them runs now if its frame is still the
  /// current one, with the time left until the next frame is due.
  void othersIdle() {
    final from = _waitingFrom;
    if (from == null) return;
    _waitingFrom = null;
    if (from == _frameStartUs) _idle();
  }

  /// Call it at the idle point of the frame, when its picture has just been
  /// recorded or the frame ended with no picture on its way. The UI isolate
  /// then has time until the next frame is due. While another isolate works
  /// on a frame ([othersBusy]) the idle point waits for [othersIdle], since a
  /// collection would stop that work. A young collection runs when new space
  /// holds [idleMinBytes] and the VM expects it to fit that time, or when new
  /// space holds [idleMaxBytes] at any time. New space then does not fill
  /// inside a frame, where a collection stops every isolate wherever it is. A
  /// finished old-space mark is finalized here too.
  void idlePoint() {
    if (!enabled || collect == null) return;
    if (othersBusy?.call() ?? false) {
      if (_waitingFrom != _frameStartUs) idleWaits++;
      _waitingFrom = _frameStartUs;
      return;
    }
    _idle();
  }

  void _idle() {
    final collect = this.collect!;
    final now = _clock.elapsedMicroseconds;
    final left = _frameStartUs + frameMicros - now;
    final budget = left > 0 ? left : 0;
    final ran = collect(budget, idleMinBytes, idleMaxBytes);
    final ms = (_clock.elapsedMicroseconds - now) / 1000;
    _rounds(ms);
    if (ran == 0) return;
    idleCollections++;
    onIdle?.call(ran, ms, budget / 1000);
  }

  /// Runs the old space's compaction in rounds on an engine with the
  /// evacuation call. A round starts at an idle point once the capacity of
  /// the old space grew [compactGrowthBytes] past its size after the last
  /// rounds. Rounds follow one another while each gives back at least a
  /// quarter of [roundEndBytes] and the pages still hold [roundEndBytes]
  /// free. [ms] is the time of the idle point.
  void _rounds(double ms) {
    final evacuate = this.evacuate, heap = this.heap;
    final growth = compactGrowthBytes;
    if (evacuate == null || heap == null || growth == null) return;
    if (_roundFrom case final from?) {
      if (heap(5) <= from) return;
      _roundFrom = null;
      final freed = heap(7);
      // alloc: a finished round's report, a few a minute.
      onRound?.call(heap(6), freed, ms);
      // Each round is a whole mark and a finalize that stops every isolate.
      // While the game promotes short-lived objects, every round gives a
      // little capacity back.
      final capacity = heap(1);
      if (freed < roundEndBytes ~/ 4 || capacity - heap(0) < roundEndBytes) {
        _compacted = capacity;
        return;
      }
    } else if (heap(1) - _compacted < growth) {
      return;
    }
    final finished = heap(5);
    if (evacuate(roundBytes, roundLivePercent) == 1) {
      _roundFrom = finished;
      rounds++;
    }
  }

  bool _latency = false;
  int? _floor;
  int _relief = 0;

  /// True when the frames now let the idle policy run.
  bool get relieving => _relief > 0;

  /// The number of reliefs that ran.
  int reliefs = 0;

  /// Starts a frame in balanced mode. The threshold check of the VM runs now.
  void beginFrame() {
    _frameStartUs = _clock.elapsedMicroseconds;
    if (!enabled || !_latency) return;
    _latency = false;
    PlatformDispatcher.instance.requestDartPerformanceMode(
      DartPerformanceMode.balanced,
    );
  }

  /// Ends the Dart work of the frame. The mode is latency until the next
  /// [beginFrame], which keeps the idle notification of the engine after
  /// this frame from the VM.
  void endFrame() {
    if (enabled && !(busy?.call() ?? false)) idlePoint();
    if (!enabled || _latency) return;
    if (pressure case final p?) {
      final now = p();
      final floor = _floor ??= now;
      if (_relief > 0) {
        if (now <= floor + budget ~/ 2 || --_relief == 0) {
          _relief = 0;
          _floor = now;
        } else {
          return; // balanced, with the idle notification for the VM
        }
      } else if (now > floor + budget) {
        _relief = reliefFrames;
        reliefs++;
        return;
      } else if (now < floor) {
        _floor = now;
      }
    }
    _latency = true;
    PlatformDispatcher.instance.requestDartPerformanceMode(
      DartPerformanceMode.latency,
    );
  }

  /// Returns to the policy of the VM.
  void stop() => beginFrame();
}
