# prismarine_shaders

The package builds the shader bundles of a game ahead of time with impellerc, the shader compiler of the Flutter
engine. It needs the impellerc of the patched engine, which accepts large uniform blocks, storage resources and a
list of backends for each entry. You use it as a Dart library or through its command line.

## Program trees

A program tree has a folder for each effect under `programs/`, such as `programs/Mesh/` with `skinned.vert` and
`lit.frag`. Every file is one bundle entry with the id `<effect>/<file>` and its extension gives its stage. A
`bodies` folder holds the files that programs include and gives no entries. `buildShaderBundles` builds each effect
in shards of 25 entries by default and writes one gzip-compressed bundle for each backend, such as
`bundle/vulkan/Mesh.0.shaderbundle.gz`. The sources of a shard then move to `programs/Mesh/0/`, where they stay
editable next to their bundle. A shard that fails is built again entry by entry. `build.log` lists the entries
that failed.

`ShaderBundleSettings` maps each backend to its output folder. Its extra impellerc arguments, such as
`--metal-version=2.3`, go to every impellerc run. Its options, such as `metal_preserve_invariance`, go into every
entry. On macOS each Metal entry also carries a Metal library compiled from its source by the Metal compiler of Xcode. The engine then loads the
library and compiles no shader at run time. A uniform block that the compiler drops becomes a plain struct in the
source. The source then declares the same bindings as the compiled shader.

`keepShaderBundleBackends` copies a bundle with only some of its backends. `decodeShaderBundle` reads a bundle as
nested lists for checks.

## Program forms

A program declares its features in three tiers, and `programForms` gives its forms, the sources that are compiled.
A static feature has the line `// static GLOW`, or `// static PASS 0 1 2` with its values, which are 0 and 1 without
them. Each combination of the static values is a form with the line `#define GLOW <value>` after `#version`, for code
under `#if GLOW`. A specialized feature is a specialization constant, `layout(constant_id = 0) const float RANGE =
0.0;`, with the default 0 and `// values 0 1 2` after it for other values than 0 and 1. The driver takes its value when
a pipeline is made and leaves out the code of the other values. A flag is the line `// flag ALPHA_TEST`, a bit of a
flag word that a draw gives in a uniform block, defined as `ALPHA_TEST_BIT` in the order of the lines.

With `constantsAsDefines` a combination of the constants' values is a form too, with `const float RANGE = 1.0;` in
place of the declaration, for an engine without specialization constants. The id of a form is `programFormId` of
[prismarine_frame](frame.md), such as `post/grade.GLOW_1.RANGE_1.frag`, with every feature at 0 left out.
`writeProgramForms` copies a program tree with each program as its forms and returns the fields that each form adds
to its record: `statics`, `constants`, `constantsDefined` and `flags`.

## Shader interfaces

`programRecords` returns the interface of every program of a program tree by its id, read from its source with its
includes in place. `resolveConditions` first removes the lines that the `#if`, `#ifdef`, `#ifndef`, `#elif` and `#else`
blocks leave out, as impellerc's preprocessor does, and a record then lists only the declarations of the compiled
program. A condition is a C integer expression such as `#if PASS == 2 && !defined(WIDE)`, and a name without a
definition counts as 0. The macros are those of the source, those of the form, the `--define` arguments of the entry
and the macros that impellerc defines for every backend, such as `VULKAN`. A condition is evaluated for each backend
of the entry, with its own macros such as `IMPELLER_TARGET_METAL`, and one record holds for all of them. A block whose
`#if` gives different results on two backends stays out of the record. It can hold what is a program's own matter, such
as half precision types for the GPU of a Mac. The declaration of an input, an output or a resource in such a block
fails the cook with its file and line, as do an `#elif` with different results, a condition that is not valid, a macro
with parameters in a condition and the macro of an extension, such as `GL_EXT_samplerless_texture_functions`. The
[cook](cook.md) writes the records as `records.json` with the fields of the forms.

`shaderInterface` reads the interface of a GLSL source from its declarations, in the JSON form that `ShaderRecord` of
[prismarine_frame](frame.md) reads. A uniform block has the form `uniform Frame { … } cb0;` and its rows are its
std140 size. A texture has the form `uniform texture2D baseColor; // t0` with a separate `uniform sampler s0;`, or
`uniform samplerShadow s4;` for a comparison sampler, and the line `#define baseColor_S s0` pairs them. A vertex input
has the form `layout(location = 0) in vec3 vsi0_POSITION0;`, with its register, semantic and index in its name.
`std140Rows` gives the rows of a block's members.

## Entry cache

A build compiles each distinct entry text, with its includes in place, once, in runs of 25 texts for each impellerc, and puts each shard's bundle
together from its compiled entries. Entries of one text under different file names share the compile when their names
keep the same count of letters and digits, as `Mesh/0123456789abcdef.q0.s1.frag` and `Mesh/fedcba9876543210.q0.s2.frag`
do: impellerc names an entry's function after its file name and only that name differs in the compiled code. The
bundles are byte for byte those that impellerc writes for each shard, with the shaders in impellerc's order. A Metal
library compiles once for each Metal source.

With a cache folder, the compiled texts and Metal libraries stay for later builds. A text whose source, includes,
settings and tools have not changed is not compiled again, in another program tree too. A new impellerc, a new Xcode
or a change to the Dart sources that compile an entry and keep it compiles every text once. These sources are
`metal_compile.dart`, `shader_bundle_cache.dart`, `shader_bundle_split.dart` and `shader_entry_compile.dart`, hashed
with `dartSourceHash`. A compiled program, such as a release's tool, has no sources to hash; its own executable stands
for them (`programHash`). You choose the folder. A folder shared by several builds on one machine saves the
most time.

## Command line

`dart run prismarine_shaders bundle <root>` builds the tree in `<root>`. `--help` lists the options.

| Option | Effect |
|---|---|
| `--impellerc` | The impellerc to run. The default is `PRISMARINE_IMPELLERC`. |
| `--backend` | A backend and its output folder, such as `vulkan=vulkan`. The default is Metal and Vulkan. |
| `--impellerc-arg` | An extra argument for every impellerc run. |
| `--option` | An entry option and its value, such as `spirv_optimize=true`. |
| `--jobs` | The impellerc runs at a time. The default is 4. |
| `--shard` | The entries in a shard. The default is 25. |
| `--cache` | The folder of the entry cache. The default is no cache. |
| `--effects` | Builds only the shards of these effects again and keeps the other bundles. |

## Checks

Run `dart test` in `packages/prismarine_shaders`. The tests that run impellerc need `PRISMARINE_IMPELLERC`. The
test of the Metal compile runs on macOS only.

## Open items

- The records of the program trees of prismarine_pbr and of three trees of a game, 796 forms, are equal to
  impellerc's reflection of their Vulkan forms. Their Metal forms were not compared.
- A directive inside a `/* */` comment that spans lines is read as a directive. No program has one.
