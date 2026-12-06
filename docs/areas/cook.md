# prismarine_cook

`prismarine_cook` prepares what an app needs before it is built. It reads the `prismarine.yaml` of the app, finds the
patched engine of its release, compiles its shaders and runs its asset steps when their inputs changed. Its `cookHook`
compiles the shaders in the build hook of the app. [prismarine_cli](cli.md) runs the same code before a build. The
keys of `prismarine.yaml` are on [the build page](../building.md#your-own-app).

## Stamps

Each output has a stamp with the SHA-256 of its inputs. An output is cooked again when its stamp is missing or holds
another key. A failed cook leaves no stamp.

| Output | Stamp | Key |
|---|---|---|
| A program tree | `<out>/cook.json` | the code of the cook, the settings of the entry, the bytes of impellerc, the path, size and time of the Metal compiler and the path and bytes of every file of the tree |
| A manifest | `<out>.cook.json` | the same with the manifest and the folders of its files in place of the tree |
| An asset step | `cook-<id>.json` in its output folder | the command and the path and bytes of every file of its inputs |

The code of the cook is `shaderCookCode`, the hash of the Dart sources of `prismarine_cook`, `prismarine_shaders` and
the program forms of `prismarine_frame`, by their package path and text. A new version of prismarine that changes any
of them cooks every program tree once, with the compiled entries from the cache where their compile did not change.
The `prismarine` command and the build hook each hash the sources that they run. A command from a checkout of
prismarine whose cook sources differ from those that the app resolves cooks the tree again. The next build hook then
cooks it again too.

A program tree cooks with `buildShaderBundles` of [prismarine_shaders](shaders.md) into `<out>/bundle/<backend>` and
`programRecords` writes `<out>/records.json`. Each program is compiled as its forms (`writeProgramForms`), with its
specialization constants as defines when the entry's `constants` is `defines`. Compiled entries come from the cache in `~/.prismarine/cache/shaders`, which every
checkout on the computer shares. A manifest cooks with one run of impellerc. A stamp is written only when its text
changes, and its time is set to the year 2000. The hook lists the stamp as a dependency, so a stamp with the time of
the build would run the hook again on the next build.

An asset step with `exists` does not run when its output folder has no stamp but holds every listed file. It writes
the stamp then. A scene that was prepared before the step had a stamp is not downloaded again.

An asset step with `current` has no stamp. Its current command runs first, and the step runs only when that command
exits with another code than 0, or with `--force`. This suits a step whose inputs are too large to hash on every run
and whose own tool tracks what is stale, such as a game's assets made from an install. A step that runs for hours is
safe to stop: it runs again from the start, and its command skips what it finished.

`resolveProgram` turns the program of an asset step's command into the path that the platform starts. A program with
a folder in it is joined to the folder of the app. On Windows its `/` become `\` and `.exe` is added to a name without
an extension when that file exists, since `cmd` does not start `build/tool/bin/tool` as it is. A program without a
folder, such as `dart`, is left to `PATH`.

An asset step's commands run with the engine of the app's release: `PRISMARINE_IMPELLERC` and `PRISMARINE_ENGINE_DIR`,
as `prismarine env` prints them, so a step can compile shaders or cook with the engine's tools. `prismarine cook`
fetches the engine before the asset steps, as `prismarine run` does, so a fresh computer runs them in either order.

## The build hook

Flutter runs the hook of an app before it bundles the assets, in `flutter build`, `flutter run` and `flutter test`. The
hook lists `prismarine.yaml`, impellerc, every source file and folder and each stamp as dependencies. A changed source,
a new engine or a deleted output runs it again.

Flutter passes a hook a filtered environment without `PRISMARINE_ENGINE_DIR`. The hook takes impellerc from
`.dart_tool/prismarine/engine.json` of the app, where the prismarine command records the engine in use. Without that
file it takes the fetched engine of the release in `~/.prismarine/engine`.

## The engine locator

The release of an app is the `engine` of its `prismarine.yaml`. It must equal the `RELEASE` file in
`third_party/flutter_engine` of the prismarine commit whose `flutter_gpu` the package config of the app resolves, also
in a git dependency: the vendored `flutter_gpu` works only on its own engine. The build hook and the command stop with
the fix when the two differ. Before the packages of an app are resolved, `prismarine env` and `prismarine engine`
take the release of its `prismarine.yaml` as it stands, and the next build checks it. Naming a new release rewrites
the `engine` of every app in the checkout. The
engine folder is
`PRISMARINE_ENGINE_DIR` or `~/.prismarine/engine`. The locator takes the fetched engine `<dir>/<target>` when its
`prismarine-engine.txt` gives the release. Else it takes a tree built from the patches in `<dir>/flutter` whose engine
library holds the export `InternalFlutterGpu_PrismarineFeatures`. The locator searches the bytes of the library for
the export, which works on every OS.

## Platforms

The package is pure Dart and runs on macOS, Linux and Windows.

## Checks

Run `dart test` in `packages/prismarine_cook`. The tests cover the project file, the stamps with the code of the cook
and the bytes of impellerc, the asset steps, the order of the engine locator, the search of the export and the choice
of impellerc of the hook.

## Open items

- The key of a program tree leaves out its hidden files, its `build` folders and a file outside the tree that a program
  includes with `..` in its path, while the cook reads them. The trees of prismarine_pbr and of a game have none.
- The cook after a change of its code was checked by runs of `cookShaders` from Dart sources and by a kernel that runs
  with a package config, as a build hook runs. No `flutter build` of an app has run it.
