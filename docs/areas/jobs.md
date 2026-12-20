# prismarine_jobs

The package runs work off the frame and sets the priority of threads on macOS, Windows and Linux.

## Job pool

`JobPool` runs jobs on worker isolates that live as long as the pool. `run` takes a function that the worker calls and
returns its result as a future. A job has a priority (`frame`, `preload` or `background`), a label for its stats and an
optional `JobToken` that cancels it while it waits. Queued jobs start by priority, then in order. At most
`backgroundWorkers` background jobs run at once, and `holdBackground` starts none for a while, such as for the first
frames of a new scene. `onStats` gets each finished job's wait in the queue and its run on the worker.

The pool works without the caller's event loop. A game's sim adds jobs in its step and finishes a step of 30 ms while
the workers run and start the next jobs. Only the results reach the caller on its event loop, as completed futures.

### The queue isolate

`run` sends the job to the pool's queue isolate with `SendPort.send`, which returns at once and needs no turn of the
caller's event loop. The queue isolate keeps the jobs by priority and order. It gives each worker one job to run and,
for a job that is not background, one more to wait in the worker's inbox. A worker that finishes a job starts the one
in its inbox at once and tells the queue isolate, which sends the next. A frame job goes to the worker with the fewest
jobs at once. A worker runs its inbox by priority and order. A job of a lower priority therefore delays a frame or
preload job by one job at most.

The queue isolate starts a worker when a job waits and fewer than `workers` run. It ends a worker that had no job for
`idleExit`, 30 s by default. The statics that jobs fill on a worker, such as a slice's file lists or open archives,
then go with it. `close` cancels the queued jobs and refuses later ones. Running jobs finish and deliver their
results. The queue isolate then ends its workers and itself. It also ends them when the caller's isolate ends.

### Results

A worker sends a job's result to the caller's port. The copy of the result is made on the worker's thread, and the
caller receives it without a copy. A result of typed data can be sent as `TransferableTypedData`, which is not copied
at all. An error that a port cannot send reaches the caller as a `RemoteError` with its text and stack.

### Job states and taking a job

Each job has a word in native memory with its state, queued, running or dropped, and a generation. A slot of a
finished job is used again with the next generation. A mutex of the OS guards the changes. A worker sets a job from
queued to running before it calls it and skips a job that is no longer queued. A token's `cancel`, `cancelAll` and
`close` set queued jobs to dropped and fail their futures at once.

A step that needs the result of a job that waits takes it with `JobPool.runHere`. The job is then dropped on the
workers, and its function runs in the step. Its future completes with the same result. A step never waits for a job
that runs. It does the work itself, as it would without a pool, or waits between steps on the job's future, as a
game's adds of a scene do.

A result that a worker finished during a step does not reach that step. An isolate gets port messages only between
the turns of its event loop, and a Dart object goes to another isolate only as a copy in a message or through
`Isolate.exit`, which ends the worker.

### Steps of the caller

The workers' garbage collects with the caller's heap, and a collection stops every isolate of the group, the caller's
step included. `beginStep` and `endStep` mark a step of the caller, such as a game's tick. While it runs, a worker
starts a job only while fewer than `stepWorkers` jobs run. It waits for that on a semaphore of the OS, which `endStep`
and the end of each job post. A pool without the marks, or with `stepWorkers` equal to `workers`, starts its jobs at
any time. The flag, the count of running jobs and the limit are words beside the mutex. The marks take two locks of
the mutex and allocate nothing.

### Time limits

No lock or wait of the pool blocks for longer than its limit. A wait that reaches its limit sends one line to
`onWarning`, which writes to stderr by default. The pool goes on.

| Wait | Limit | At the limit |
|---|---|---|
| A lock of the pool's mutex | `lockLimit`, 5 s without any thread taking it | The mutex is reset and taken |
| A worker's wait for a step's end | `stepLimit`, 3 s from `beginStep` | The step's mark is closed |
| One wait on the semaphore | 5 ms | The worker checks the step again |

Every isolate takes the mutex with tries, and a thread holds it for a few words only. A thread that stopped for a
collection holds it longer. A mutex that a dead isolate's thread holds is not taken again. The limit counts only
the time in which no other thread took the mutex. A worker's wait on the semaphore holds no mutex. A step whose caller
threw between the marks, such as a tick with an error, stays open until its limit. The queue isolate ends the running
job of a worker that died, which gives its place in a step back. The job's future fails with a `RemoteError`. A
queue isolate that ends on its own fails every job of the pool and refuses later ones.

### Threads and memory

A job of the `preload` or `background` priority runs in the background role of the thread roles below, the copy of its
result included. The worker gives its thread back the previous role after the copy and before a wait of an
asynchronous job, since the threads of the VM serve other isolates next. The queue isolate does no work of its own and keeps the thread role that the VM gives it.

The workers of a pool are isolates of the caller's isolate group. They share its heap, and their garbage collects with
it. A worker keeps the statics that jobs fill between its jobs, for at most `idleExit` after its last job and at most
as long as the pool. A game makes one pool per session, which bounds them to the session's data.

The state words take 4 KB for each 1,024 jobs in the queue at once, which the pool frees when it ends.

### Numbers

A game's scene switch of about 270 jobs of 0.4 to 2 ms, replayed headless in real time on 4 cores with 4 workers, gave
these figures against one-shot isolates for each job.

| Figure | One-shot isolates | Workers of the pool |
|---|---|---|
| Wait of a job in the queue, mean | 165 to 231 ms | 8 to 73 ms |
| Wait of a job in the queue, longest | 262 to 367 ms | 23 to 162 ms |
| Run of all jobs of the 10 s replay | 1,150 to 2,510 ms | 270 to 520 ms |
| Copy of the results of 346 jobs | none | 24 to 34 ms, at most 6.6 ms for one |

A job runs faster on a worker that kept the statics of its last jobs, such as an index of files. The ticks of the
switch took as long as before within the noise of the shared machine. Without step marks, four workers that ran
through a tick of 100 ms made its own parses about twice as slow. On a Windows laptop of 4 cores and 8 threads with 4
workers, the waits at the same switch were 254 to 337 ms with one-shot isolates, 71 to 78 ms with 1 job in a step and
22 to 25 ms with 2, with the switch's ticks as long on all three.

## Mutexes of the OS

`OsSync` locks and waits on mutexes and condition variables of the OS at addresses of native memory: `pthread` on macOS
and Linux, `SRWLOCK` and `CONDITION_VARIABLE` on Windows. Every isolate of the process uses one at the same address.
A lock and a wait leave the isolate in native code, where a collection does not wait for them. The job pool's job
states and the worker pools of `prismarine_ecs` use them. `OsWake` is a semaphore of the OS at an address: a POSIX
semaphore on Linux, a dispatch semaphore on macOS and a semaphore handle on Windows. Its wait holds no mutex.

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
system calls on any host. They check each time limit of the pool with a step that throws, a worker that ends during a
job, a lock that an ended isolate holds and a wait without a post.
