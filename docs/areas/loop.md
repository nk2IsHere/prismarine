# prismarine_loop

The package holds parts of a real-time frame loop on Flutter: frame pacing, GC pacing, a frame limiter for Metal, a
memory census, a JSON-lines writer and the focus, cursor and mouse-look state of a desktop window. It is a Flutter
package.

## Frame pacing

`FramePace` steps the game on every n-th display frame, with n from 1 to 4. A display without variable refresh shows
each picture for whole frames. A scene that the machine cannot draw at the full rate then plays evenly at a half, a
third or a quarter of it. Call `begin` at the start of each tick with the time in microseconds. It returns the step in
microseconds, or -1 for a tick that steps nothing. Call `end` after the step with the times of its stages and whether
the step owes a picture. A held frame, a frame of a hidden scene under a pause menu and a frame of a window off screen
owe none. Such steps and steps after a gap of 100 ms or more measure nothing.

Once a second the pace judges the rate in use. A second decides nothing unless its counted steps cover half of its
display frames, which a quarter rate of a 60 Hz display does with 15 steps. Each late step of a smooth camera move shows
as a jolt. The pace goes down a rate when more than one step in 30 came late or fewer than nine in ten got a picture, in
the second and in the last four seconds of the rate together, and at once after a second with more than one late step in
eight or fewer than three pictures in four. A single such second in which three in four steps fit the rate is the end of
a load, as after a scene opens. It changes nothing, and a second one in a row takes the rate down. A game's camera pan
at 4K on an RTX 4060 Ti at 120 Hz with one step in ten late shook from start to end. Late steps and missing pictures
count only as far as they exceed those of the next slower rate by one step in 60 or one picture in 20. That share comes
from the slower rate's last four seconds within the last minute, with at least three of them and the worst one left out.
A slower rate that comes late as often steps no more evenly. In the same 4K scene on that RTX one step in 13 came late
at a quarter rate against one in 110 at a third, at both rates more often after longer GPU frames. The slowest rate has
no slower one, and only a second with more than one late step in eight or fewer than three pictures in four keeps it
from a try.

After two seconds that held, the pace tries the fastest rate that the stages fit, however many rates lie between. They
fit a rate when 19 in 20 steps of every stage, the GPU too, took at most 0.85 of its interval, and the simulation, build
and record together at most 1.6 intervals. Without that headroom it tries the next faster rate after eight seconds at
the earliest. Stage times measured at a slower rate can read longer than the same work at the faster one. Below the
slowest rate a second with more than one late step in 30 or fewer than nine pictures in ten does not count toward a try.
A try goes back at a bad second among its first three. A try that goes back within 10 s doubles the wait before the next
try of that rate, up to 32 seconds, and a try of another rate keeps its own wait. The wait starts over once the rate
held for 10 s, or once the stages are much lighter than before the last failed try, as after a heavy shot. In a scene
that cannot hold the faster rate, a try costs about one second of late steps every 33 seconds.

The `fixed` argument keeps one divisor, and setting `fixed` in play changes it from the next step, as a player's frame
rate limit does. Setting it to null gives the pick back to the pace, with a fresh second and the shortest wait before a
try.

The pace counts in the interval of the engine's frames. `VsyncInterval` measures it from the time stamps of the frames
in windows of 120 gaps, on the grid of the shortest gap that at least four gaps match and on which three in four gaps of
the window lie. A window without such a grid keeps the interval measured before. `intervalSeconds` returns the
display's refresh interval unless the measured one is longer by more than a quarter. An engine without a vsync of its
own, such as the Linux embedder of an engine without patch 0041, gives 60 frames a second on a 120 Hz monitor. A
headless compositor reports no refresh rate. A frame that starts off the grid after a long frame, on macOS and on
Windows, gives one short gap, such as 3.75 or 6.25 ms among gaps of 8.33 ms. Taken as the interval, it made the steps
uneven for the four seconds of the next window and changed the divisor, which on the way back to the display's interval
fell to 1. `setInterval` sets a new interval and scales the divisor to keep the rate of the steps.

## GC pacing

`GcPacing` keeps the idle notification of the engine away from the Dart VM between frames. Call `beginFrame` when a
frame starts and `endFrame` when its Dart work is done. The Dart performance mode is balanced inside the frame and
latency between frames. GPU memory that waits for finalization brings the idle notification back once it grows by
`budget`. With the patched engine, `idlePoint` runs young collections at the idle point of the frame, `premark` starts
a mark of the old space ahead of a scene switch and `switchHold` compacts the old space while the screen holds the last
picture of a switch. You pass each engine call as a function. A null function leaves the call out on a stock engine.
With the evacuation call of the engine (`evacuate`), the old space is compacted in rounds at the idle points instead:
once its capacity grew by `compactGrowthBytes`, each round moves up to `roundBytes` out of the pages at most
`roundLivePercent` full. Rounds follow one another while each gives back at least a quarter of `roundEndBytes` and the
pages hold at least `roundEndBytes` free, the capacity less the use. `premark` and `switchHold` then do nothing and
`onRound` receives each finished round.

## Frame limiter on macOS

Impeller writes the vertices and uniforms of each composite into a ring of four arenas and reuses an arena four frames
later without a wait for the GPU. On macOS nothing bounds the frames in flight. A composite can then read the arena of
a later one. `MetalFrameLimiter.create` returns a limiter on macOS and null elsewhere. Call `beginFrame` at the start of
every frame. It commits an empty command buffer on the Metal queue of the engine and waits until the one from two
frames before has completed, for at most 250 ms.

## Memory census and JSON lines

`MemLog` gives each isolate a census line every `PRISMARINE_MEM_LOG` seconds. Its `due` getter is true when a line is
due. `process` gives the resident set of the process followed by the text of the `figures` function that you pass.
`line` adds the name of the isolate and the wall clock in milliseconds.

`JsonLineWriter` writes one JSON object per line into kept bytes and to a file with synchronous writes. A line makes no
string, map or sink buffer. With a `buffer` of 0 each line is written at its end, for a record that must survive a
crash.

## Focus, cursor and mouse look

`WindowFocus` combines the app lifecycle with the key-window state that the runner reports. `OsCursorHider` asks the
runner to hide the OS cursor while the pointer is over the game area and sends only changes, which keeps the hide and
unhide calls of the runner paired. `MouseLook` holds the pointer still while the game hides its cursor and re-centres it
every frame. It turns the summed mouse movement into the cursor of the game in whole device pixels and keeps the
remainder. `holdsPointer` decides when to hold. `MacMouseLookHost.find` connects to the mouse-look class of the macOS
runner. `WaylandMouseLookHost` holds the pointer on a Wayland display, where no client may move the pointer.
`package:prismarine_loop/objc.dart` gives the calls into the Objective-C runtime, CoreFoundation and IOSurface.

The runner of your app provides the native side. The channel and class are yours to choose. Your app creates the
channels and passes the class to `MacMouseLookHost.find`. View coordinates are Flutter logical points with the origin at
the top left of the view.

| Part | Runner side | Dart side |
|---|---|---|
| Key window | A method channel that invokes `key` with a bool each time the window becomes or stops being the key window and answers `isKey` with a bool. An unattended run reports nothing. | `WindowFocus.keyWindow` |
| Cursor hiding | A method `setHidden` with a bool that hides or shows the OS cursor with `NSCursor` and keeps the hide and unhide calls paired. The cursor shows while the app is inactive. | `OsCursorHider`, with a function that invokes the method |
| Mouse look | An Objective-C class with the class methods `totalX` and `totalY`, the summed `deltaX` and `deltaY` of mouse-move and drag events in points with y down. `holdAtX:y:` warps the pointer to a view point, dissociates it from the mouse and returns true, or returns false without the key window of the active app. `letGoAtX:y:` warps the pointer to a view point and associates it again. The runner lets go itself when its window resigns key or the app resigns active. | `MacMouseLookHost` |
| Mouse look on Wayland | A method channel call that answers the addresses of the `wl_display` and of the toplevel's `wl_surface`, such as from `gdk_wayland_display_get_wl_display` and `gdk_wayland_window_get_wl_surface` of GDK 3. | `WaylandMouseLookHost.target` |

`WaylandMouseLookHost` locks the pointer on the surface with the protocol `zwp_pointer_constraints_v1` and sums the
motion of `zwp_relative_pointer_v1` in surface points, which are Flutter's logical points. It binds a seat, the two
protocols and a pointer of its own through libwayland-client with `dart:ffi` and builds the two protocols' interface
tables in native memory. Its objects are on an event queue of their own. The toolkit's thread reads the display's
socket and each read of the sums dispatches that queue on the calling thread, so every call must come from
the isolate that gave the target. The lock is active while the pointer is over the surface and its window has focus. It
has the persistent lifetime and locks again when the pointer comes back. The pointer stays where it was during the hold
and shows there again after it. The surface must stay alive while held, which holds for a toplevel that is not hidden.

On Windows the engine reports focus with view focus events. Windows has no mouse-look host and the game's warps move
the pointer there.

| Variable | Effect |
|---|---|
| `PRISMARINE_MEM_LOG` | Seconds between two census lines of an isolate. Unset writes no census. |
| `PRISMARINE_GPU_FRAME_GATE` | `off` turns the frame limiter on macOS off. The limiter is on by default. |

Each variable also reads its `MCSM_` form, such as `MCSM_MEM_LOG`, when the `PRISMARINE_` form is not set.

## Checks

Run `flutter test` in `packages/prismarine_loop`. The tests cover frame pacing, GC pacing with fake engine calls, the
line writer, the mouse-look cursor with a fake host, the Wayland host with a fake wire, the protocol tables, cursor
hiding and window focus. `wayland_lock_wire_test.dart` binds, locks a bare surface and unlocks it against the
compositor of `WAYLAND_DISPLAY`, such as a headless mutter, and is skipped without one. The frame limiter and the macOS
host need a running app on macOS.
