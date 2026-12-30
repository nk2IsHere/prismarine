//! Calls a function of another Dart isolate on the thread of the caller.
//!
//! A thread runs one isolate at a time. The call leaves the isolate that the
//! thread runs, enters the other one, calls its function and goes back. The
//! two isolates may belong to different programs, each with a heap of its
//! own. The functions of the VM come from the table that
//! `NativeApi.initializeApiDLData` of `dart:ffi` points to.

use std::ffi::{c_char, c_int, c_void, CStr};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::OnceLock;

/// An isolate of the VM, a `Dart_Isolate`.
type Isolate = *mut c_void;

/// One entry of the VM's table. An entry without a name ends the table.
#[repr(C)]
pub struct ApiEntry {
    name: *const c_char,
    function: *const c_void,
}

/// The `DartApi` struct of the VM's `dart_api_dl_impl.h`.
#[repr(C)]
pub struct Api {
    major: c_int,
    minor: c_int,
    functions: *const ApiEntry,
}

/// The function that a call runs in the other isolate.
pub type Function = extern "C" fn(i64) -> i64;

struct Vm {
    current: extern "C" fn() -> Isolate,
    leave: extern "C" fn(),
    enter: extern "C" fn(Isolate),
}

static VM: OnceLock<Vm> = OnceLock::new();

/// The major version of the table whose layout and functions this file uses.
const API_MAJOR: c_int = 2;

/// Reads the functions of the VM. Returns 1, or 0 when the VM has another
/// version of the table or lacks a function.
///
/// # Safety
///
/// `api` is `NativeApi.initializeApiDLData` of the running VM.
#[no_mangle]
pub unsafe extern "C" fn prismarine_programs_init(api: *const Api) -> i32 {
    if VM.get().is_some() {
        return 1;
    }
    // SAFETY: the caller passes the table of the VM, which is constant.
    let api = unsafe { &*api };
    if api.major != API_MAJOR {
        return 0;
    }
    let find = |wanted: &CStr| {
        let mut at = api.functions;
        loop {
            // SAFETY: the table ends with an entry without a name, where
            // the loop stops.
            let entry = unsafe { &*at };
            if entry.name.is_null() {
                return None;
            }
            // SAFETY: a name of the table is a constant C string.
            if unsafe { CStr::from_ptr(entry.name) } == wanted {
                return Some(entry.function);
            }
            // SAFETY: an entry with a name is followed by another entry.
            at = unsafe { at.add(1) };
        }
    };
    let (Some(current), Some(leave), Some(enter)) = (
        find(c"Dart_CurrentIsolate"),
        find(c"Dart_ExitIsolate"),
        find(c"Dart_EnterIsolate"),
    ) else {
        return 0;
    };
    // SAFETY: `dart_api_dl.h` of version 2 declares the three functions with
    // these signatures.
    let vm = unsafe {
        Vm {
            current: std::mem::transmute::<*const c_void, extern "C" fn() -> Isolate>(current),
            leave: std::mem::transmute::<*const c_void, extern "C" fn()>(leave),
            enter: std::mem::transmute::<*const c_void, extern "C" fn(Isolate)>(enter),
        }
    };
    let _ = VM.set(vm);
    1
}

/// The isolate that the calling thread runs. Null before
/// [`prismarine_programs_init`].
#[no_mangle]
pub extern "C" fn prismarine_programs_current() -> Isolate {
    VM.get().map_or(std::ptr::null_mut(), |vm| (vm.current)())
}

/// Calls `function` with `argument` in `isolate` and returns its result. The
/// calling thread runs its own isolate again afterwards.
///
/// # Safety
///
/// [`prismarine_programs_init`] returned 1. The calling thread runs an isolate
/// and calls from Dart through a call that is not a leaf. `isolate` is alive
/// and no thread runs it. It has no event loop or is suspended on this
/// thread. `function` is a `NativeCallable.isolateLocal` of it.
#[no_mangle]
pub unsafe extern "C" fn prismarine_programs_call(
    isolate: Isolate,
    function: Function,
    argument: i64,
) -> i64 {
    let Some(vm) = VM.get() else {
        std::process::abort();
    };
    let caller = (vm.current)();
    (vm.leave)();
    (vm.enter)(isolate);
    let result = function(argument);
    (vm.leave)();
    (vm.enter)(caller);
    result
}

/// Adds `by` to the number at `slot` in one step for all threads. Returns the
/// new number.
///
/// # Safety
///
/// `slot` is an aligned number that lives as long as the process, which other
/// threads change only through this function.
#[no_mangle]
pub unsafe extern "C" fn prismarine_programs_add(slot: *mut i64, by: i64) -> i64 {
    // SAFETY: the caller passes such a slot.
    let number = unsafe { AtomicI64::from_ptr(slot) };
    number.fetch_add(by, Ordering::SeqCst) + by
}

/// Reports a part whose isolate in the app is gone while the part is alive.
/// It is the finalizer of the app's part. The Dart VM runs it when it shuts
/// the isolate down and then waits without end for the part.
///
/// # Safety
///
/// `name` is a C string.
#[no_mangle]
pub unsafe extern "C" fn prismarine_programs_abandoned(name: *const c_char) {
    // SAFETY: the caller passes a C string.
    let name = unsafe { CStr::from_ptr(name) }.to_string_lossy();
    eprintln!(
        "prismarine_programs: the app gave up the part {name} without leaving \
         it. A shutdown of the Dart VM waits for it without end."
    );
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    static STEPS: Mutex<Vec<(&str, usize)>> = Mutex::new(Vec::new());
    static NOW: Mutex<usize> = Mutex::new(7);

    extern "C" fn current() -> Isolate {
        *NOW.lock().unwrap() as Isolate
    }
    extern "C" fn leave() {
        let left = std::mem::take(&mut *NOW.lock().unwrap());
        STEPS.lock().unwrap().push(("leave", left));
    }
    extern "C" fn enter(isolate: Isolate) {
        *NOW.lock().unwrap() = isolate as usize;
        STEPS.lock().unwrap().push(("enter", isolate as usize));
    }
    extern "C" fn double(value: i64) -> i64 {
        let now = *NOW.lock().unwrap();
        STEPS.lock().unwrap().push(("call", now));
        value * 2
    }

    fn api(major: c_int, functions: &[ApiEntry]) -> Api {
        Api {
            major,
            minor: 6,
            functions: functions.as_ptr(),
        }
    }

    #[test]
    fn adds_for_all_threads() {
        let mut number = 0i64;
        let slot = &raw mut number as usize;
        std::thread::scope(|scope| {
            for _ in 0..4 {
                scope.spawn(move || {
                    for _ in 0..1000 {
                        // SAFETY: the number outlives the scope.
                        unsafe { prismarine_programs_add(slot as *mut i64, 1) };
                    }
                });
            }
        });
        // SAFETY: as above.
        let sum = unsafe { prismarine_programs_add(slot as *mut i64, -4000) };
        assert_eq!(sum, 0);
    }

    #[test]
    fn reads_the_table_and_goes_back_to_the_caller() {
        let entry = |name: Option<&'static CStr>, function| ApiEntry {
            name: name.map_or(std::ptr::null(), CStr::as_ptr),
            function,
        };
        let null = std::ptr::null();
        let current_entry = || entry(Some(c"Dart_CurrentIsolate"), current as *const c_void);
        let short = [current_entry(), entry(None, null)];
        let all = [
            entry(Some(c"Dart_Other"), null),
            current_entry(),
            entry(Some(c"Dart_ExitIsolate"), leave as *const c_void),
            entry(Some(c"Dart_EnterIsolate"), enter as *const c_void),
            entry(None, null),
        ];
        // SAFETY: the tables have the layout and the end of the VM's.
        unsafe {
            assert_eq!(prismarine_programs_init(&api(3, &all)), 0);
            assert_eq!(prismarine_programs_init(&api(2, &short)), 0);
            assert!(prismarine_programs_current().is_null());
            assert_eq!(prismarine_programs_init(&api(2, &all)), 1);
        }
        // SAFETY: the functions above stand in for the VM's.
        let result = unsafe { prismarine_programs_call(9 as Isolate, double, 21) };
        assert_eq!(result, 42);
        assert_eq!(
            *STEPS.lock().unwrap(),
            [
                ("leave", 7),
                ("enter", 9),
                ("call", 9),
                ("leave", 9),
                ("enter", 7)
            ]
        );
        assert_eq!(prismarine_programs_current() as usize, 7);
    }
}
