import 'program_forms.dart';

/// A constant buffer that a shader declares, with its uniform block name,
/// the id of its parameter, its `cb#` register and its size in 16-byte rows.
class ShaderBlock {
  ShaderBlock(this.name, this.parameter, this.slot, this.rows);
  final String name;

  /// The id of the parameter that the block holds. Null for a block of the
  /// renderer's own shaders, such as the stencil copy's.
  final int? parameter;
  final int slot, rows;
}

/// A texture object or texel buffer that a shader declares.
class TextureSlot {
  TextureSlot(this.name, this.type, this.parameter, this.slot);
  final String name, type;
  final int? parameter;
  final int slot;
}

/// A vertex input with its GLSL location, semantic name and index.
class Attribute {
  Attribute(
    this.location,
    this.semantic,
    this.index,
    this.type,
    this.register, {
    String? glslName,
  }) : name = glslName ?? 'vsi$register';
  final int location, index, register;
  final String semantic, type;

  /// The GLSL name, `vsi<register>` or the semantic in a native shader.
  final String name;
}

/// The interface of one shader and the place of its entry in a shader
/// library. It reads the JSON form of a shader's reflection and the JSON of
/// its build.
class ShaderRecord {
  ShaderRecord(this.json, this.build)
    : stage = json['stage'] as String,
      blocks = [
        for (final b in (json['blocks'] as List? ?? const []).cast<Map>())
          // A block compiled out has no binding to fill.
          if ((build?['bound'] as List?)?.contains(b['name']) ?? true)
            ShaderBlock(
              b['name'] as String,
              b['parameter'] as int?,
              b['slot'] as int,
              b['rows'] as int,
            ),
      ],
      textures = [
        for (final t in (json['textures'] as List? ?? const []).cast<Map>())
          TextureSlot(
            t['name'] as String,
            t['type'] as String,
            t['parameter'] as int?,
            t['slot'] as int,
          ),
      ],
      samplers = [
        for (final s in (json['samplers'] as List? ?? const []).cast<Map>())
          (s['slot'] as int, s['comparison'] as bool),
      ],
      attributes = [
        for (final a in (json['attributes'] as List? ?? const []).cast<Map>())
          Attribute(
            a['location'] as int,
            a['semantic'] as String,
            a['index'] as int,
            a['type'] as String,
            a['register'] as int,
            glslName: a['name'] as String?,
          ),
      ];
  final Map<String, Object?> json;
  final Map<String, Object?>? build;
  final String stage;
  final List<ShaderBlock> blocks;
  final List<TextureSlot> textures;

  /// The `s#` register and comparison flag of each sampler object.
  final List<(int, bool)> samplers;
  final List<Attribute> attributes;

  /// True for a vertex stage that clamps depth per vertex and leaves the
  /// clamp per pixel to a depth-clamp pixel shader, as the depth clamp of
  /// Direct3D does.
  bool get depthClamp => json['depthClamp'] == true;

  /// The specialization constants of the shader by constant id.
  late final List<ShaderConstant> constants = [
    for (final c in (json['constants'] as List? ?? const []).cast<Map>())
      ShaderConstant.fromJson(c),
  ];

  /// True when the cook made a form of the shader for each combination of
  /// its [constants] in place of the constants, each form with its own id
  /// (constantFormId).
  bool get constantsDefined => json['constantsDefined'] == true;

  /// The static features of this form of the program with their values.
  late final Map<String, int> statics = {
    for (final MapEntry(:key, :value)
        in ((json['statics'] as Map?) ?? const {}).entries)
      key as String: value as int,
  };

  /// The bits of the flag word by feature name.
  late final Map<String, int> flags = {
    for (final MapEntry(:key, :value)
        in ((json['flags'] as Map?) ?? const {}).entries)
      key as String: value as int,
  };

  /// The storage resources by name, each `buffer` or an image type such as
  /// `image2D`, `image2DArray`, `uimage3D` or `imageBuffer`.
  late final Map<String, String> storage = {
    for (final MapEntry(:key, :value)
        in ((json['storage'] as Map?) ?? const {}).entries)
      key as String: value as String,
  };

  /// The storage buffers it only reads (`readonly buffer`).
  late final Set<String> readonlyStorage = {
    for (final n in (json['readonly'] as List?) ?? const []) n as String,
  };

  /// The entry of the shader in its shader library, when it was built into
  /// one. [shard] is the library.
  String? get entry =>
      build?['state'] == 'bundled' ? build!['entry'] as String : null;
  String? get shard =>
      build?['state'] == 'bundled' ? build!['shard'] as String : null;
}
