// The messages between a job pool's isolate, its queue isolate and its
// workers. Each is a list whose first element gives its kind.

/// A job: the kind, then the fields at the indices below.
const mJob = 0;

/// Starts no background job for the microseconds that follow.
const mHold = 1;

/// Drops every job in the queue.
const mClear = 2;

/// Ends the workers after their jobs and then the queue isolate.
const mClose = 3;

/// The fields of a job message.
const jSlot = 1, jGen = 2, jAddress = 3, jPriority = 4, jSeq = 5, jFn = 6;

/// A worker's port: its index and its send port.
const qReady = 10;

/// A worker finished or skipped a job: its index, the job's slot and
/// generation.
const qDone = 11;

/// A job's outcome: its slot, its generation, the result or the error, the
/// stack trace of an error or null, its start and its run in microseconds.
const oDone = 20;

/// A job whose worker ended before it finished: its slot and generation.
const oLost = 21;

/// The queue isolate's port.
const oQueue = 22;

/// The queue isolate and every worker ended.
const oExited = 23;

/// A wait of a worker or of the queue isolate that ran past its limit: the
/// line that says so.
const oWarn = 24;

/// The key of the job of [slot] and generation [gen].
int jobKey(int slot, int gen) => slot << 30 | gen;

/// Orders jobs by priority and then by their sequence number.
int compareJobs(List<Object?> a, List<Object?> b) {
  final p = (a[jPriority] as int).compareTo(b[jPriority] as int);
  return p != 0 ? p : (a[jSeq] as int).compareTo(b[jSeq] as int);
}
