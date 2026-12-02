//! The threads of the process that run the reads a caller does not wait for.

use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex, OnceLock};

type Job = Box<dyn FnOnce() + Send>;

static JOBS: OnceLock<Sender<Job>> = OnceLock::new();

/// Half the processors of the machine, at least two. The isolates that wait
/// for the reads keep the other half.
fn threads() -> usize {
    std::thread::available_parallelism().map_or(2, |n| (n.get() / 2).max(2))
}

fn work(jobs: Arc<Mutex<Receiver<Job>>>) {
    loop {
        let job = match jobs.lock() {
            Ok(r) => r.recv(),
            Err(e) => e.into_inner().recv(),
        };
        match job {
            Ok(job) => job(),
            Err(_) => return,
        }
    }
}

/// Runs `job` on a thread of the pool, which starts with the first job.
pub fn spawn(job: impl FnOnce() + Send + 'static) -> Result<(), String> {
    let tx = JOBS.get_or_init(|| {
        let (tx, rx) = channel::<Job>();
        let rx = Arc::new(Mutex::new(rx));
        for k in 0..threads() {
            let rx = rx.clone();
            let _ = std::thread::Builder::new()
                .name(format!("prismarine_archive read {k}"))
                .spawn(move || work(rx));
        }
        tx
    });
    tx.send(Box::new(job))
        .map_err(|_| "the read threads have ended".to_string())
}
