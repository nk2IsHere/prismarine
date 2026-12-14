part of 'frame_runner.dart';

/// The state that a runner keeps with a draw, its setup once recorded and
/// the targets that it reads.
final class _DrawCache {
  _DrawCache(this.runner);
  final FrameRunner runner;
  _DrawSetup? setup;

  /// The targets that it samples, by name (runner_stores.dart).
  List<String>? reads;

  /// The state and geometry of the draw as the engine binds them
  /// (runner_record.dart).
  _DrawFixed? fixed;

  /// True when a run loaded its shaders and textures (FrameRunner._newLoads).
  bool loaded = false;

  /// The setup and fixed state of the draw as the first draw of a pulled
  /// bucket (runner_pulled.dart).
  _DrawSetup? pulled;
  _DrawFixed? pulledFixed;

  /// The pulled set of the last run that loaded the pulled programs of the
  /// draw (runner_pulled.dart _pulledToLoad).
  Pulled? pulledLoaded;

  /// The draw in pulled form (runner_pulled.dart _pulledOf).
  _PulledDraw? pulledForm;

  /// The inputs of its pulled stages as the first draw of a bucket
  /// (runner_pulled_binds.dart).
  _PulledInputs? pulledVertex, pulledPixel;

  /// The records of the draw in its passes and of the bucket that the draw
  /// is the first of (runner_kept_draws.dart), made at its second run.
  List<_KeptEntry?>? kept;
  int keptCount = 0;
  _KeptEntry? bucketKept;

  /// The run that drew the draw first while the runner kept draws.
  int keptFirst = -1;
}

/// The shaders, pipeline and vertex sources of a recorded draw. Once its
/// pipeline is made they depend on its shaders and geometry alone.
typedef _DrawSetup = ({
  gpu.Shader vs,
  gpu.Shader? fs,
  gpu.RenderPipeline pipeline,
  RenderMesh? mesh,
  List<gpu.DeviceBuffer> slots,
  Uint8List? inlineVertices,
  _InlinePack? inlinePack,
});
