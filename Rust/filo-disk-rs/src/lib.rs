//! C-ABI FFI surface for `filo-disk-rs`, statically linked into `FiloCore`.

mod category;
mod darwin_bulk;
mod scanner;

use crate::darwin_bulk::cstr_to_path;
use crate::scanner::{
    compute_folder_size_parallel, scan_disk_parallel, FolderSizeOutput, LiveProgressData,
};
use std::ffi::{c_char, c_void, CStr};
use std::sync::atomic::{AtomicBool, Ordering};

/// Opaque cooperative cancellation token owned by Swift and polled by Rust worker threads.
pub struct FiloCancelToken {
    cancelled: AtomicBool,
}

#[no_mangle]
pub extern "C" fn filo_cancel_token_new() -> *mut FiloCancelToken {
    Box::into_raw(Box::new(FiloCancelToken {
        cancelled: AtomicBool::new(false),
    }))
}

#[no_mangle]
pub unsafe extern "C" fn filo_cancel_token_cancel(token: *const FiloCancelToken) {
    if !token.is_null() {
        (*token).cancelled.store(true, Ordering::Release);
    }
}

#[no_mangle]
pub unsafe extern "C" fn filo_cancel_token_free(token: *mut FiloCancelToken) {
    if !token.is_null() {
        drop(Box::from_raw(token));
    }
}

#[repr(C)]
#[derive(Copy, Clone, Debug, Default)]
pub struct FiloFolderSizeResult {
    pub size_bytes: i64,
    pub allocated_bytes: i64,
    pub logical_bytes: i64,
    pub file_count: i64,
    pub folder_count: i64,
    pub is_partial: u8,
    pub was_cancelled: u8,
}

impl From<FolderSizeOutput> for FiloFolderSizeResult {
    fn from(o: FolderSizeOutput) -> Self {
        Self {
            size_bytes: o.size_bytes,
            allocated_bytes: o.allocated_bytes,
            logical_bytes: o.logical_bytes,
            file_count: o.file_count,
            folder_count: o.folder_count,
            is_partial: 0,
            was_cancelled: u8::from(o.was_cancelled),
        }
    }
}

pub type FiloFolderSizeProgressCallback =
    Option<extern "C" fn(snapshot: *const FiloFolderSizeResult, context: *mut c_void)>;

/// Safety wrapper allowing an opaque caller context pointer to cross threads into the locked progress callback.
#[derive(Copy, Clone)]
struct SendPtr(*mut c_void);
unsafe impl Send for SendPtr {}
unsafe impl Sync for SendPtr {}

#[no_mangle]
pub unsafe extern "C" fn filo_compute_folder_size(
    root_path: *const c_char,
    max_threads: u32,
    progress_interval_ms: u32,
    cancel_token: *const FiloCancelToken,
    progress_cb: FiloFolderSizeProgressCallback,
    context: *mut c_void,
) -> FiloFolderSizeResult {
    let Some(path) = cstr_to_path(root_path) else {
        return FiloFolderSizeResult::default();
    };
    let dummy_cancel = AtomicBool::new(false);
    let cancel_ref = if cancel_token.is_null() {
        &dummy_cancel
    } else {
        &(*cancel_token).cancelled
    };

    let ctx_ptr = SendPtr(context);
    let result = if let Some(cb) = progress_cb {
        compute_folder_size_parallel(
            &path,
            max_threads as usize,
            progress_interval_ms as u64,
            cancel_ref,
            Some(move |partial: FolderSizeOutput| {
                let mut c_snap = FiloFolderSizeResult::from(partial);
                c_snap.is_partial = 1;
                let ptr = ctx_ptr;
                cb(&c_snap as *const FiloFolderSizeResult, ptr.0);
            }),
        )
    } else {
        compute_folder_size_parallel::<fn(FolderSizeOutput)>(
            &path,
            max_threads as usize,
            0,
            cancel_ref,
            None,
        )
    };

    FiloFolderSizeResult::from(result)
}

#[repr(C)]
pub struct FiloPreviewChild {
    pub name: *const c_char,
    pub path: *const c_char,
    pub size_bytes: i64,
    pub file_count: i64,
    pub folder_count: i64,
    pub is_directory: u8,
    pub is_package: u8,
    pub category_id: u8,
}

#[repr(C)]
pub struct FiloScanProgress {
    pub scanned_bytes: i64,
    pub file_count: i64,
    pub folder_count: i64,
    pub current_path: *const c_char,
    pub elapsed_seconds: f64,
    pub top_children: *const FiloPreviewChild,
    pub top_children_count: usize,
}

pub type FiloScanProgressCallback =
    Option<extern "C" fn(progress: *const FiloScanProgress, context: *mut c_void)>;

#[repr(C)]
pub struct FiloBinaryBuffer {
    pub ptr: *mut u8,
    pub len: usize,
    pub cap: usize,
}

#[no_mangle]
pub unsafe extern "C" fn filo_binary_buffer_free(buf: FiloBinaryBuffer) {
    if !buf.ptr.is_null() && buf.cap > 0 {
        drop(Vec::from_raw_parts(buf.ptr, buf.len, buf.cap));
    }
}

#[no_mangle]
pub unsafe extern "C" fn filo_scan_disk(
    root_path: *const c_char,
    root_display_name: *const c_char,
    max_largest_files: u32,
    max_direct_files_per_folder: u32,
    progress_interval_ms: u32,
    cancel_token: *const FiloCancelToken,
    progress_cb: FiloScanProgressCallback,
    context: *mut c_void,
) -> FiloBinaryBuffer {
    let Some(path) = cstr_to_path(root_path) else {
        return FiloBinaryBuffer {
            ptr: std::ptr::null_mut(),
            len: 0,
            cap: 0,
        };
    };

    let display_name = if root_display_name.is_null() {
        ""
    } else {
        CStr::from_ptr(root_display_name).to_str().unwrap_or("")
    };

    let dummy_cancel = AtomicBool::new(false);
    let cancel_ref = if cancel_token.is_null() {
        &dummy_cancel
    } else {
        &(*cancel_token).cancelled
    };

    let ctx_ptr = SendPtr(context);
    let bytes = if let Some(cb) = progress_cb {
        scan_disk_parallel(
            &path,
            display_name,
            max_largest_files as usize,
            max_direct_files_per_folder as usize,
            progress_interval_ms as u64,
            cancel_ref,
            Some(move |data: &LiveProgressData| {
                let c_children: Vec<FiloPreviewChild> = data
                    .top_children
                    .iter()
                    .map(|c| FiloPreviewChild {
                        name: c.name.as_ptr(),
                        path: c.path.as_ptr(),
                        size_bytes: c.size_bytes,
                        file_count: c.file_count,
                        folder_count: c.folder_count,
                        is_directory: u8::from(c.is_directory),
                        is_package: u8::from(c.is_package),
                        category_id: c.category as u8,
                    })
                    .collect();
                let c_prog = FiloScanProgress {
                    scanned_bytes: data.scanned_bytes,
                    file_count: data.file_count,
                    folder_count: data.folder_count,
                    current_path: data.current_path.as_ptr(),
                    elapsed_seconds: data.elapsed_seconds,
                    top_children: if c_children.is_empty() {
                        std::ptr::null()
                    } else {
                        c_children.as_ptr()
                    },
                    top_children_count: c_children.len(),
                };
                let ptr = ctx_ptr;
                cb(&c_prog as *const FiloScanProgress, ptr.0);
            }),
        )
    } else {
        scan_disk_parallel::<fn(&LiveProgressData)>(
            &path,
            display_name,
            max_largest_files as usize,
            max_direct_files_per_folder as usize,
            0,
            cancel_ref,
            None,
        )
    };

    let mut boxed = bytes;
    let ptr = boxed.as_mut_ptr();
    let len = boxed.len();
    let cap = boxed.capacity();
    std::mem::forget(boxed);
    FiloBinaryBuffer { ptr, len, cap }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::os::unix::fs as unix_fs;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn make_temp_dir(label: &str) -> std::path::PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("filo-disk-rs-{label}-{nanos}"));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn parallel_folder_size_handles_hardlinks_and_symlink_loops() {
        let root = make_temp_dir("size");
        let media = root.join("Media");
        let docs = root.join("Docs");
        fs::create_dir_all(&media).unwrap();
        fs::create_dir_all(&docs).unwrap();

        let video = media.join("movie.mp4");
        fs::write(&video, vec![0xAAu8; 6000]).unwrap();
        fs::hard_link(&video, media.join("movie-hardlink.mp4")).unwrap();
        fs::write(docs.join("readme.md"), vec![0xBBu8; 1500]).unwrap();
        unix_fs::symlink(&root, docs.join("loop")).unwrap();

        let cancel = AtomicBool::new(false);
        let res = compute_folder_size_parallel::<fn(FolderSizeOutput)>(&root, 4, 0, &cancel, None);
        assert!(!res.was_cancelled);
        assert_eq!(res.size_bytes, 7500);
        assert_eq!(res.folder_count, 2);

        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn parallel_disk_scan_encodes_valid_binary_payload() {
        let root = make_temp_dir("scan");
        let caches = root.join("Caches");
        fs::create_dir_all(&caches).unwrap();
        fs::write(caches.join("blob.bin"), vec![1u8; 4096]).unwrap();
        fs::write(root.join("video.mkv"), vec![2u8; 9000]).unwrap();

        let cancel = AtomicBool::new(false);
        let buf = scan_disk_parallel::<fn(&LiveProgressData)>(
            &root,
            "ScanRoot",
            100,
            50,
            0,
            &cancel,
            None,
        );
        assert!(buf.len() > 32);
        let magic = u32::from_le_bytes(buf[0..4].try_into().unwrap());
        assert_eq!(magic, scanner::BINARY_MAGIC);
        let ver = u32::from_le_bytes(buf[4..8].try_into().unwrap());
        assert_eq!(ver, scanner::BINARY_VERSION);

        let _ = fs::remove_dir_all(&root);
    }
}
