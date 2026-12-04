// The specialization constants of a draw (DrawPlan.constants). The
// pipeline takes them, or the stage is the form that the cook made for them
// when it compiled the constants as defines.
part of 'frame_runner.dart';

extension RunnerConstants on FrameRunner {
  /// Returns the shader of stage [id] for the constants of [d], the form
  /// that a cook with constants as defines made for them, else [id].
  String _formOf(String id, DrawPlan d) => _formIn(assets, id, d);

  /// Returns [_formOf] of stage [id] among the shaders of [store].
  String _formIn(RenderAssets store, String id, DrawPlan d) {
    final r = store.shaderRecord(id);
    if (r == null || !r.constantsDefined) return id;
    return constantFormId(id, r.constants, d.constants);
  }

  /// Returns the constants of the pipeline of [d]. They are its constants,
  /// or none with the defaults of the shaders, when a stage declares
  /// constants, else null. An engine without specialization constants then
  /// fails the pipeline with the fix.
  Float32List? _pipelineConstants(DrawPlan d) =>
      _constantsIn(assets, d.vertex, d.pixel, d);

  /// Returns [_pipelineConstants] of [d] drawn with the stages [vertex] and
  /// [pixel] of [store], such as the pulled forms of its stages.
  Float32List? _constantsIn(
    RenderAssets store,
    String vertex,
    String? pixel,
    DrawPlan d,
  ) {
    bool specialized(String? id) {
      final r = id == null ? null : store.shaderRecord(id);
      return r != null && r.constants.isNotEmpty && !r.constantsDefined;
    }

    if (!specialized(vertex) && !specialized(pixel)) return null;
    if (!gpu.prismarineConstantsSupported) {
      throw StateError(
        'the shaders of ${d.label} take specialization constants, which this '
        'engine lacks. Cook them with constants: defines.',
      );
    }
    return d.constants ?? _noConstants;
  }
}

final _noConstants = Float32List(0);
