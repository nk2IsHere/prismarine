# prismarine_jobs

The package runs work off the frame and sets the priority of threads on macOS, Windows and Linux.

## Job pool

`JobPool` is a bounded pool of one-shot worker isolates. Each job runs in its own `Isolate.run`. Its result returns
through `Isolate.exit` without a copy. Queued jobs start by priority, then in order. A job takes a cancellation token,
and the pool keeps counts of started, finished and failed jobs.

## Thread roles

A thread has one of two roles. The frame role is for the work that a frame waits for, such as the simulation tick or
the build of a frame plan. The background role is for loads and other work that a frame does not wait for.

| OS | Frame role | Background role |
|---|---|---|
| macOS | User-interactive QoS | Utility QoS |
| Windows | Above normal priority, out of EcoQoS | Below normal priority, in EcoQoS |
| Linux | A 1 ms EEVDF slice (kernel 6.12 on), the highest best-effort I/O level and a nice 5 above the process where `RLIMIT_NICE` allows it | A nice 10 below the process and the lowest best-effort I/O level, or `SCHED_BATCH` for a thread that could not raise its nice again |

None of these needs privileges. A process that runs at a raised nice keeps its threads as they are. Before kernel 6.12
the role tries the slice once per isolate and then uses the nice and I/O calls.

## Memory room

`MemoryRoom` answers whether the machine has memory to spare for reads far ahead of their use. A read made minutes
early holds its parsed data that long. A machine short of memory pays for it in paging. The answer comes from the
memory readings of the OS at most once a second: the memory pressure level and swap growth on macOS, available memory
and the cgroup limit on Linux and the commit limit on Windows. A budget for the process applies as well.

`readMemory` gives those readings to any caller. Beside `pressure` (macOS's warning or critical level, Windows's
low-memory notification or a memory load of 90 %) they carry `critical`, the level at which the OS starts ending
processes: macOS's critical level or Windows's low-memory notification. Linux has no such level; its available memory
stands for it. A caller whose work is worth some paging, such as a menu's live backdrop, gives way only at `critical`.

`processFootprint` returns the memory that the process holds and is the figure that the budget compares. It is the
physical footprint on macOS, which Activity Monitor shows. On Linux it is the resident anonymous memory plus the
swapped memory of `/proc/self/status`, without the pages of mapped files. On Windows it is the private bytes. It
allocates nothing after its first call, which makes it cheap enough for a per-frame profiler.

`returnFreeMemory` gives the pages of the C heap that no allocation uses back to the OS: `malloc_trim` of glibc on
Linux, `malloc_zone_pressure_relief` on macOS and `_heapmin` of the UCRT on Windows. glibc keeps the pages that the
arenas of threads freed. A process whose threads allocated and freed some GB keeps that resident memory until the
call. A game calls it between two sessions. It takes 30 to 45 ms for a heap of 2 GB on Linux and is not meant for a
frame.

| Variable | Effect |
|---|---|
| `PRISMARINE_AHEAD_BUDGET_MB` | The footprint of the process past which nothing is read far ahead. The default is 40 % of the memory of the machine. |
| `PRISMARINE_AHEAD_FREE_MB` | The available memory that reads far ahead need. The default is 2048. |
| `PRISMARINE_AHEAD` | `deep` or `short` fixes the answer for A/B runs. |

Each variable also reads its `MCSM_` form, such as `MCSM_AHEAD_FREE_MB`, when the `PRISMARINE_` form is not set.

## Open files

`raiseOpenFiles` raises the soft limit of open files of the process to its hard limit, at most 65,536, and returns
the limit then. A tool whose isolates each open the same archives needs it: Linux starts a process at 1,024 files and
macOS a program that the Finder starts at 256. Windows has no such limit for a process's handles, and the call returns
null there.

## Checks

Run `dart test` in `packages/prismarine_jobs`. The tests check the logic of the thread roles for each OS with fake
system calls on any host.
