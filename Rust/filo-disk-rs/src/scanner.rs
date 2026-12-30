//! Multi-threaded parallel folder size & hierarchical disk analyzer powered by macOS `getattrlistbulk`.

use crate::category::{
    classify, is_app_bundle_name, is_cache_folder_name, is_package_directory_name, CategoryId,
    CATEGORY_COUNT,
};
use crate::darwin_bulk::{
    compute_file_sizes, join_path_bytes, read_directory_bulk, root_dir_info, VDIR, VLNK, VREG,
};
use std::collections::HashSet;
use std::ffi::CString;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::sync::{Condvar, Mutex};
use std::time::Instant;

const BULK_BUF_SIZE: usize = 128 * 1024;
const HARDLINK_SHARDS: usize = 16;

/// Virtual / firmlink mounts skipped when scanning `/` so APFS Data volume and mounted disks aren't double-counted.
#[inline]
fn is_root_volume_skip_path(path: &Path) -> bool {
    matches!(
        path.as_os_str().as_bytes(),
        b"/System/Volumes"
            | b"/Volumes"
            | b"/dev"
            | b"/.vol"
            | b"/.Spotlight-V100"
            | b"/private/var/vm"
    )
}

/// Striped hard-link deduplication set (`16` shards) — only touched when `link_count > 1`.
struct HardLinkTracker {
    shards: [Mutex<HashSet<(i32, u64)>>; HARDLINK_SHARDS],
}

impl HardLinkTracker {
    fn new() -> Self {
        Self {
            shards: std::array::from_fn(|_| Mutex::new(HashSet::new())),
        }
    }

    /// Returns `true` if this `(dev, file_id)` was seen for the first time, `false` if duplicate.
    #[inline]
    fn insert_if_new(&self, dev: i32, file_id: u64) -> bool {
        let bucket = ((file_id ^ (dev as u64).wrapping_mul(0x9E37_79B9)) as usize)
            & (HARDLINK_SHARDS - 1);
        let mut guard = self.shards[bucket].lock().unwrap();
        guard.insert((dev, file_id))
    }
}

/// Generic multi-producer LIFO work queue with completion detection for parallel directory traversal.
struct WorkQueue<T> {
    state: Mutex<QueueState<T>>,
    cv: Condvar,
}

struct QueueState<T> {
    stack: Vec<T>,
    in_flight: usize,
    done: bool,
}

impl<T> WorkQueue<T> {
    fn new(initial: T) -> Self {
        let mut stack = Vec::with_capacity(256);
        stack.push(initial);
        Self {
            state: Mutex::new(QueueState {
                stack,
                in_flight: 0,
                done: false,
            }),
            cv: Condvar::new(),
        }
    }

    fn pop(&self, cancel: &AtomicBool) -> Option<T> {
        let mut st = self.state.lock().unwrap();
        loop {
            if cancel.load(Ordering::Relaxed) {
                st.done = true;
                self.cv.notify_all();
                return None;
            }
            if let Some(item) = st.stack.pop() {
                st.in_flight += 1;
                return Some(item);
            }
            if st.in_flight == 0 || st.done {
                st.done = true;
                self.cv.notify_all();
                return None;
            }
            st = self.cv.wait(st).unwrap();
        }
    }

    fn finish_and_push(&self, new_items: &mut Vec<T>, cancel: &AtomicBool) {
        let mut st = self.state.lock().unwrap();
        st.in_flight -= 1;
        if cancel.load(Ordering::Relaxed) {
            new_items.clear();
            st.stack.clear();
            st.done = true;
            self.cv.notify_all();
            return;
        }
        let pushed = new_items.len();
        if pushed > 0 {
            st.stack.append(new_items);
            if pushed == 1 {
                self.cv.notify_one();
            } else {
                self.cv.notify_all();
            }
        } else if st.stack.is_empty() && st.in_flight == 0 {
            st.done = true;
            self.cv.notify_all();
        }
    }
}

// MARK: - Fast Multi-Threaded Folder Size Calculation

#[derive(Copy, Clone, Debug, Default)]
pub struct FolderSizeOutput {
    pub size_bytes: i64,
    pub allocated_bytes: i64,
    pub logical_bytes: i64,
    pub file_count: i64,
    pub folder_count: i64,
    pub was_cancelled: bool,
}

pub fn compute_folder_size_parallel<F>(
    root_path: &Path,
    max_threads: usize,
    progress_interval_ms: u64,
    cancel: &AtomicBool,
    on_progress: Option<F>,
) -> FolderSizeOutput
where
    F: Fn(FolderSizeOutput) + Sync,
{
    let Some((root_dev, _)) = root_dir_info(root_path) else {
        return FolderSizeOutput::default();
    };
    let scanning_root_vol = root_path.as_os_str().as_bytes() == b"/";
    let hw_threads = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(4);
    let workers = if max_threads == 0 {
        hw_threads.clamp(1, 8)
    } else {
        max_threads.min(hw_threads).clamp(1, 16)
    };

    let queue = WorkQueue::new(root_path.to_path_buf());
    let hard_links = HardLinkTracker::new();

    let total_size = AtomicI64::new(0);
    let total_alloc = AtomicI64::new(0);
    let total_logical = AtomicI64::new(0);
    let total_files = AtomicI64::new(0);
    let total_folders = AtomicI64::new(0);
    let start = Instant::now();
    let last_report_ms = AtomicU64::new(0);
    let progress_lock = Mutex::new(());

    std::thread::scope(|scope| {
        for _ in 0..workers {
            scope.spawn(|| {
                let mut buf = vec![0u8; BULK_BUF_SIZE];
                let mut child_dirs: Vec<PathBuf> = Vec::with_capacity(32);

                while let Some(dir_path) = queue.pop(cancel) {
                    let mut dir_size: i64 = 0;
                    let mut dir_alloc: i64 = 0;
                    let mut dir_logical: i64 = 0;
                    let mut dir_files: i64 = 0;
                    let mut dir_folders: i64 = 0;
                    child_dirs.clear();

                    let _ = read_directory_bulk(
                        &dir_path,
                        &mut buf,
                        &|| cancel.load(Ordering::Relaxed),
                        |entry| {
                            if entry.dev != 0 && entry.dev != root_dev {
                                return;
                            }
                            match entry.obj_type {
                                VDIR => {
                                    let child_path = join_path_bytes(&dir_path, entry.name);
                                    if scanning_root_vol && is_root_volume_skip_path(&child_path) {
                                        return;
                                    }
                                    dir_folders += 1;
                                    child_dirs.push(child_path);
                                }
                                VREG => {
                                    if entry.link_count > 1
                                        && !hard_links.insert_if_new(entry.dev, entry.file_id)
                                    {
                                        return;
                                    }
                                    let (eff, alloc, logical) = compute_file_sizes(
                                        entry.flags,
                                        entry.alloc_size,
                                        entry.data_length,
                                    );
                                    dir_size += eff;
                                    dir_alloc += alloc;
                                    dir_logical += logical;
                                    dir_files += 1;
                                }
                                VLNK => {
                                    dir_files += 1;
                                }
                                _ => {}
                            }
                        },
                    );

                    if dir_size != 0 {
                        total_size.fetch_add(dir_size, Ordering::Relaxed);
                    }
                    if dir_alloc != 0 {
                        total_alloc.fetch_add(dir_alloc, Ordering::Relaxed);
                    }
                    if dir_logical != 0 {
                        total_logical.fetch_add(dir_logical, Ordering::Relaxed);
                    }
                    if dir_files != 0 {
                        total_files.fetch_add(dir_files, Ordering::Relaxed);
                    }
                    if dir_folders != 0 {
                        total_folders.fetch_add(dir_folders, Ordering::Relaxed);
                    }

                    queue.finish_and_push(&mut child_dirs, cancel);

                    if progress_interval_ms > 0 {
                        if let Some(ref cb) = on_progress {
                            let elapsed_ms = start.elapsed().as_millis() as u64;
                            let prev = last_report_ms.load(Ordering::Relaxed);
                            if elapsed_ms.saturating_sub(prev) >= progress_interval_ms
                                && last_report_ms
                                    .compare_exchange(
                                        prev,
                                        elapsed_ms,
                                        Ordering::AcqRel,
                                        Ordering::Relaxed,
                                    )
                                    .is_ok()
                            {
                                if let Ok(_g) = progress_lock.try_lock() {
                                    if !cancel.load(Ordering::Relaxed) {
                                        cb(FolderSizeOutput {
                                            size_bytes: total_size.load(Ordering::Relaxed),
                                            allocated_bytes: total_alloc.load(Ordering::Relaxed),
                                            logical_bytes: total_logical.load(Ordering::Relaxed),
                                            file_count: total_files.load(Ordering::Relaxed),
                                            folder_count: total_folders.load(Ordering::Relaxed),
                                            was_cancelled: false,
                                        });
                                    }
                                }
                            }
                        }
                    }
                }
            });
        }
    });

    FolderSizeOutput {
        size_bytes: total_size.load(Ordering::Relaxed),
        allocated_bytes: total_alloc.load(Ordering::Relaxed),
        logical_bytes: total_logical.load(Ordering::Relaxed),
        file_count: total_files.load(Ordering::Relaxed),
        folder_count: total_folders.load(Ordering::Relaxed),
        was_cancelled: cancel.load(Ordering::Relaxed),
    }
}

// MARK: - Full Multi-Threaded Hierarchical Disk Space Analyzer

struct DirWorkItem {
    dir_idx: usize,
    path: PathBuf,
    top_branch_idx: i32, // -1 for root itself; 0..N for direct children of root (live preview!)
    depth: u16,
    inside_cache: bool,
    inside_app: bool,
}

struct DirectFileRecord {
    name: Vec<u8>,
    size_bytes: i64,
    allocated_bytes: i64,
    logical_bytes: i64,
    mtime_sec: i64,
    category: CategoryId,
}

struct DirRecord {
    parent_idx: i32,
    depth: u16,
    name: Vec<u8>,
    is_package: bool,
    inside_cache: bool,
    mtime_sec: i64,
    size_bytes: i64,
    allocated_bytes: i64,
    logical_bytes: i64,
    file_count: u64,
    folder_count: u64,
    direct_files: Vec<DirectFileRecord>,
    folded_size: i64,
    folded_alloc: i64,
    folded_logical: i64,
    folded_count: u64,
    child_dirs: Vec<usize>,
    dominant_category: CategoryId,
}

pub struct LargestFileRecord {
    pub path: Vec<u8>,
    pub size_bytes: i64,
    pub allocated_bytes: i64,
    pub logical_bytes: i64,
    pub mtime_sec: i64,
    pub category: CategoryId,
}

pub struct LivePreviewBranch {
    pub name: CString,
    pub path: CString,
    pub size_bytes: i64,
    pub file_count: i64,
    pub folder_count: i64,
    pub is_directory: bool,
    pub is_package: bool,
    pub category: CategoryId,
}

pub struct LiveProgressData {
    pub scanned_bytes: i64,
    pub file_count: i64,
    pub folder_count: i64,
    pub current_path: CString,
    pub elapsed_seconds: f64,
    pub top_children: Vec<LivePreviewBranch>,
}

struct TopBranchTracker {
    name: CString,
    path: CString,
    is_directory: bool,
    is_package: bool,
    category: CategoryId,
    size_bytes: AtomicI64,
    file_count: AtomicI64,
    folder_count: AtomicI64,
}

pub const BINARY_MAGIC: u32 = 0x4144_4C46; // 'FLDA' little-endian
pub const BINARY_VERSION: u32 = 1;

pub const NODE_FLAG_IS_DIR: u8 = 1 << 0;
pub const NODE_FLAG_IS_PACKAGE: u8 = 1 << 1;
pub const NODE_FLAG_IS_SYNTHETIC: u8 = 1 << 2;
pub const NODE_FLAG_HAS_MTIME: u8 = 1 << 3;

/// Runs a multi-threaded hierarchical disk scan using `getattrlistbulk(2)` and serializes the compact
/// result tree + Top-N largest files + category breakdown into a little-endian binary buffer.
pub fn scan_disk_parallel<F>(
    root_path: &Path,
    root_display_name: &str,
    max_largest_files: usize,
    max_direct_files_per_folder: usize,
    progress_interval_ms: u64,
    cancel: &AtomicBool,
    on_progress: Option<F>,
) -> Vec<u8>
where
    F: Fn(&LiveProgressData) + Sync,
{
    let start = Instant::now();
    let root_bytes = root_path.as_os_str().as_bytes().to_vec();
    let display_name_bytes = if !root_display_name.is_empty() {
        root_display_name.as_bytes().to_vec()
    } else if root_bytes == b"/" {
        b"/".to_vec()
    } else {
        root_path
            .file_name()
            .map(|n| n.as_bytes().to_vec())
            .unwrap_or_else(|| root_bytes.clone())
    };

    let Some((root_dev, root_mtime)) = root_dir_info(root_path) else {
        return encode_empty_result(
            &root_bytes,
            &display_name_bytes,
            1,
            false,
            start.elapsed().as_secs_f64(),
        );
    };

    let scanning_root_vol = root_bytes.as_slice() == b"/";
    let hw_threads = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(8);
    let workers = hw_threads.clamp(2, 16);

    let root_is_pkg = is_package_directory_name(&display_name_bytes);
    let root_is_cache = is_cache_folder_name(&display_name_bytes);
    let root_is_app = is_app_bundle_name(&display_name_bytes);

    let hard_links = HardLinkTracker::new();
    let max_direct_base = max_direct_files_per_folder.max(16);
    let max_large = max_largest_files.max(10);

    // Pre-scan the root directory once before spawning workers so `top_branches` is 100% immutable
    // and lock-free (`&[TopBranchTracker]`) during the entire parallel traversal!
    let mut root_buf = vec![0u8; BULK_BUF_SIZE];
    let mut root_direct_files: Vec<DirectFileRecord> = Vec::new();
    let mut root_subdirs: Vec<(Vec<u8>, PathBuf, bool, bool, bool, i64)> = Vec::new();
    let mut root_cats = [(0i64, 0i64); CATEGORY_COUNT];
    let mut root_largest: Vec<LargestFileRecord> = Vec::new();
    let mut root_size: i64 = 0;
    let mut root_alloc: i64 = 0;
    let mut root_logical: i64 = 0;
    let mut root_files: u64 = 0;
    let mut root_folded_size: i64 = 0;
    let mut root_folded_alloc: i64 = 0;
    let mut root_folded_logical: i64 = 0;
    let mut root_folded_count: u64 = 0;
    let mut initial_skipped: u64 = 0;

    if read_directory_bulk(
        root_path,
        &mut root_buf,
        &|| cancel.load(Ordering::Relaxed),
        |entry| {
            if entry.dev != 0 && entry.dev != root_dev {
                return;
            }
            match entry.obj_type {
                VDIR => {
                    let child_path = join_path_bytes(root_path, entry.name);
                    if scanning_root_vol && is_root_volume_skip_path(&child_path) {
                        return;
                    }
                    let is_pkg = is_package_directory_name(entry.name);
                    let child_cache = root_is_cache || is_cache_folder_name(entry.name);
                    let child_app = root_is_app || is_app_bundle_name(entry.name);
                    root_subdirs.push((
                        entry.name.to_vec(),
                        child_path,
                        is_pkg,
                        child_cache,
                        child_app,
                        entry.mtime_sec,
                    ));
                }
                VREG => {
                    if entry.link_count > 1 && !hard_links.insert_if_new(entry.dev, entry.file_id) {
                        return;
                    }
                    let (eff, alloc, logical) =
                        compute_file_sizes(entry.flags, entry.alloc_size, entry.data_length);
                    let cat = classify(entry.name, root_is_cache, root_is_app);
                    root_size += eff;
                    root_alloc += alloc;
                    root_logical += logical;
                    root_files += 1;
                    let ci = cat as usize;
                    root_cats[ci].0 += eff;
                    root_cats[ci].1 += 1;
                    root_direct_files.push(DirectFileRecord {
                        name: entry.name.to_vec(),
                        size_bytes: eff,
                        allocated_bytes: alloc,
                        logical_bytes: logical,
                        mtime_sec: entry.mtime_sec,
                        category: cat,
                    });
                    if eff > 0 {
                        let full_path = join_path_bytes(root_path, entry.name);
                        root_largest.push(LargestFileRecord {
                            path: full_path.into_os_string().into_encoded_bytes(),
                            size_bytes: eff,
                            allocated_bytes: alloc,
                            logical_bytes: logical,
                            mtime_sec: entry.mtime_sec,
                            category: cat,
                        });
                    }
                }
                _ => {}
            }
        },
    )
    .is_err()
    {
        initial_skipped += 1;
    }

    if root_direct_files.len() > max_direct_base {
        root_direct_files.sort_unstable_by(|a, b| b.size_bytes.cmp(&a.size_bytes));
        for dropped in root_direct_files.drain(max_direct_base..) {
            root_folded_size += dropped.size_bytes;
            root_folded_alloc += dropped.allocated_bytes;
            root_folded_logical += dropped.logical_bytes;
            root_folded_count += 1;
        }
    }

    let mut initial_dirs = Vec::with_capacity(root_subdirs.len() + 1);
    let mut initial_child_indices = Vec::with_capacity(root_subdirs.len());
    let mut top_branches_vec: Vec<TopBranchTracker> = Vec::with_capacity(root_subdirs.len() + 12);
    let mut initial_work: Vec<DirWorkItem> = Vec::with_capacity(root_subdirs.len());

    initial_dirs.push(DirRecord {
        parent_idx: -1,
        depth: 0,
        name: display_name_bytes.clone(),
        is_package: root_is_pkg,
        inside_cache: root_is_cache,
        mtime_sec: root_mtime,
        size_bytes: root_size,
        allocated_bytes: root_alloc,
        logical_bytes: root_logical,
        file_count: root_files,
        folder_count: 0,
        direct_files: root_direct_files,
        folded_size: root_folded_size,
        folded_alloc: root_folded_alloc,
        folded_logical: root_folded_logical,
        folded_count: root_folded_count,
        child_dirs: Vec::new(),
        dominant_category: CategoryId::Other,
    });

    for (name, child_path, is_pkg, child_cache, child_app, mtime_sec) in root_subdirs {
        let branch_idx = top_branches_vec.len() as i32;
        let name_c = CString::new(name.clone()).unwrap_or_else(|_| CString::new("?").unwrap());
        let path_c = CString::new(child_path.as_os_str().as_bytes())
            .unwrap_or_else(|_| CString::new("/").unwrap());
        top_branches_vec.push(TopBranchTracker {
            name: name_c,
            path: path_c,
            is_directory: true,
            is_package: is_pkg,
            category: if child_cache {
                CategoryId::CacheAndBuild
            } else if is_pkg {
                CategoryId::Application
            } else {
                CategoryId::Other
            },
            size_bytes: AtomicI64::new(0),
            file_count: AtomicI64::new(0),
            folder_count: AtomicI64::new(0),
        });

        let child_idx = initial_dirs.len();
        initial_dirs.push(DirRecord {
            parent_idx: 0,
            depth: 1,
            name,
            is_package: is_pkg,
            inside_cache: child_cache,
            mtime_sec,
            size_bytes: 0,
            allocated_bytes: 0,
            logical_bytes: 0,
            file_count: 0,
            folder_count: 0,
            direct_files: Vec::new(),
            folded_size: 0,
            folded_alloc: 0,
            folded_logical: 0,
            folded_count: 0,
            child_dirs: Vec::new(),
            dominant_category: CategoryId::Other,
        });
        initial_child_indices.push(child_idx);
        initial_work.push(DirWorkItem {
            dir_idx: child_idx,
            path: child_path,
            top_branch_idx: branch_idx,
            depth: 1,
            inside_cache: child_cache,
            inside_app: child_app,
        });
    }
    initial_dirs[0].child_dirs = initial_child_indices;

    // Seed largest direct root files into immutable live preview slice
    for f in initial_dirs[0].direct_files.iter().take(12) {
        let name_c = CString::new(f.name.clone()).unwrap_or_else(|_| CString::new("?").unwrap());
        let p = join_path_bytes(root_path, &f.name);
        let path_c =
            CString::new(p.as_os_str().as_bytes()).unwrap_or_else(|_| CString::new("/").unwrap());
        top_branches_vec.push(TopBranchTracker {
            name: name_c,
            path: path_c,
            is_directory: false,
            is_package: false,
            category: f.category,
            size_bytes: AtomicI64::new(f.size_bytes),
            file_count: AtomicI64::new(1),
            folder_count: AtomicI64::new(0),
        });
    }

    let initial_folders = initial_work.len() as i64;
    let arena: Mutex<Vec<DirRecord>> = Mutex::new(initial_dirs);
    let top_branches: &[TopBranchTracker] = &top_branches_vec;

    let queue = WorkQueue {
        state: Mutex::new(QueueState {
            stack: initial_work,
            in_flight: 0,
            done: false,
        }),
        cv: Condvar::new(),
    };

    let running_bytes = AtomicI64::new(root_size);
    let running_files = AtomicI64::new(root_files as i64);
    let running_folders = AtomicI64::new(initial_folders);
    let skipped_count = AtomicU64::new(initial_skipped);
    let last_report_ms = AtomicU64::new(0);
    let progress_lock = Mutex::new(());

    let merged_categories: Mutex<[(i64, i64); CATEGORY_COUNT]> = Mutex::new(root_cats);
    let merged_largest: Mutex<Vec<LargestFileRecord>> = Mutex::new(root_largest);

    if !queue.state.lock().unwrap().stack.is_empty() {
        std::thread::scope(|scope| {
        for _ in 0..workers {
            scope.spawn(|| {
                let mut buf = vec![0u8; BULK_BUF_SIZE];
                let mut local_cats = [(0i64, 0i64); CATEGORY_COUNT];
                let mut local_largest: Vec<LargestFileRecord> = Vec::with_capacity(max_large + 32);
                let mut local_min_large: i64 = 0;

                // Scratch buffers reused per directory to avoid per-dir reallocations.
                struct PendingSubdir {
                    name: Vec<u8>,
                    path: PathBuf,
                    is_pkg: bool,
                    inside_cache: bool,
                    inside_app: bool,
                    mtime_sec: i64,
                }
                let mut pending_subdirs: Vec<PendingSubdir> = Vec::with_capacity(64);
                let mut new_work: Vec<DirWorkItem> = Vec::with_capacity(64);

                while let Some(work) = queue.pop(cancel) {
                    // Depth-adaptive per-folder file cap keeps binary payload compact & decoding instant
                    // without losing any byte accuracy or any Top-N largest file!
                    let max_direct = if work.inside_app || work.inside_cache || work.depth >= 5 {
                        max_direct_base.min(12)
                    } else if work.depth >= 3 {
                        max_direct_base.min(40)
                    } else {
                        max_direct_base
                    };
                    let mut dir_size: i64 = 0;
                    let mut dir_alloc: i64 = 0;
                    let mut dir_logical: i64 = 0;
                    let mut dir_files: u64 = 0;
                    let mut direct_files: Vec<DirectFileRecord> = Vec::new();
                    let mut folded_size: i64 = 0;
                    let mut folded_alloc: i64 = 0;
                    let mut folded_logical: i64 = 0;
                    let mut folded_count: u64 = 0;
                    let mut dir_min_kept: i64 = 0;
                    pending_subdirs.clear();
                    new_work.clear();

                    let read_res = read_directory_bulk(
                        &work.path,
                        &mut buf,
                        &|| cancel.load(Ordering::Relaxed),
                        |entry| {
                            if entry.dev != 0 && entry.dev != root_dev {
                                return;
                            }
                            match entry.obj_type {
                                VDIR => {
                                    let child_path = join_path_bytes(&work.path, entry.name);
                                    if scanning_root_vol && is_root_volume_skip_path(&child_path) {
                                        return;
                                    }
                                    let is_pkg = is_package_directory_name(entry.name);
                                    let child_cache =
                                        work.inside_cache || is_cache_folder_name(entry.name);
                                    let child_app =
                                        work.inside_app || is_app_bundle_name(entry.name);
                                    pending_subdirs.push(PendingSubdir {
                                        name: entry.name.to_vec(),
                                        path: child_path,
                                        is_pkg,
                                        inside_cache: child_cache,
                                        inside_app: child_app,
                                        mtime_sec: entry.mtime_sec,
                                    });
                                }
                                VREG => {
                                    if entry.link_count > 1
                                        && !hard_links.insert_if_new(entry.dev, entry.file_id)
                                    {
                                        return;
                                    }
                                    let (eff, alloc, logical) = compute_file_sizes(
                                        entry.flags,
                                        entry.alloc_size,
                                        entry.data_length,
                                    );
                                    let cat = classify(entry.name, work.inside_cache, work.inside_app);

                                    dir_size += eff;
                                    dir_alloc += alloc;
                                    dir_logical += logical;
                                    dir_files += 1;

                                    let ci = cat as usize;
                                    local_cats[ci].0 += eff;
                                    local_cats[ci].1 += 1;

                                    // Keep only top-K direct files per folder; fold tiny tails immediately without retaining Vec<u8> names!
                                    if direct_files.len() < max_direct || eff > dir_min_kept {
                                        direct_files.push(DirectFileRecord {
                                            name: entry.name.to_vec(),
                                            size_bytes: eff,
                                            allocated_bytes: alloc,
                                            logical_bytes: logical,
                                            mtime_sec: entry.mtime_sec,
                                            category: cat,
                                        });
                                        if direct_files.len() >= max_direct * 2 {
                                            direct_files
                                                .sort_unstable_by(|a, b| b.size_bytes.cmp(&a.size_bytes));
                                            for dropped in direct_files.drain(max_direct..) {
                                                folded_size += dropped.size_bytes;
                                                folded_alloc += dropped.allocated_bytes;
                                                folded_logical += dropped.logical_bytes;
                                                folded_count += 1;
                                            }
                                            dir_min_kept = direct_files
                                                .last()
                                                .map(|f| f.size_bytes)
                                                .unwrap_or(0);
                                        } else if direct_files.len() == max_direct {
                                            direct_files
                                                .sort_unstable_by(|a, b| b.size_bytes.cmp(&a.size_bytes));
                                            dir_min_kept = direct_files
                                                .last()
                                                .map(|f| f.size_bytes)
                                                .unwrap_or(0);
                                        }
                                    } else {
                                        folded_size += eff;
                                        folded_alloc += alloc;
                                        folded_logical += logical;
                                        folded_count += 1;
                                    }

                                    // Thread-local Top-N largest files tracking (zero global lock during scan!)
                                    if eff > 0
                                        && (local_largest.len() < max_large || eff > local_min_large)
                                    {
                                        let full_path = join_path_bytes(&work.path, entry.name);
                                        local_largest.push(LargestFileRecord {
                                            path: full_path.into_os_string().into_encoded_bytes(),
                                            size_bytes: eff,
                                            allocated_bytes: alloc,
                                            logical_bytes: logical,
                                            mtime_sec: entry.mtime_sec,
                                            category: cat,
                                        });
                                        if local_largest.len() >= max_large * 2 {
                                            local_largest
                                                .sort_unstable_by(|a, b| b.size_bytes.cmp(&a.size_bytes));
                                            local_largest.truncate(max_large);
                                            local_min_large = local_largest
                                                .last()
                                                .map(|f| f.size_bytes)
                                                .unwrap_or(0);
                                        } else if local_largest.len() == max_large {
                                            local_largest
                                                .sort_unstable_by(|a, b| b.size_bytes.cmp(&a.size_bytes));
                                            local_min_large = local_largest
                                                .last()
                                                .map(|f| f.size_bytes)
                                                .unwrap_or(0);
                                        }
                                    }
                                }
                                _ => {}
                            }
                        },
                    );

                    if read_res.is_err() {
                        skipped_count.fetch_add(1, Ordering::Relaxed);
                    }

                    // Final trim of direct_files if between max_direct and 2*max_direct
                    if direct_files.len() > max_direct {
                        direct_files.sort_unstable_by(|a, b| b.size_bytes.cmp(&a.size_bytes));
                        for dropped in direct_files.drain(max_direct..) {
                            folded_size += dropped.size_bytes;
                            folded_alloc += dropped.allocated_bytes;
                            folded_logical += dropped.logical_bytes;
                            folded_count += 1;
                        }
                    }

                    let sub_count = pending_subdirs.len() as i64;
                    if dir_size != 0 {
                        running_bytes.fetch_add(dir_size, Ordering::Relaxed);
                    }
                    if dir_files != 0 {
                        running_files.fetch_add(dir_files as i64, Ordering::Relaxed);
                    }
                    if sub_count != 0 {
                        running_folders.fetch_add(sub_count, Ordering::Relaxed);
                    }

                    // Lock-free atomic update of root's top-level branch tracker!
                    if work.top_branch_idx >= 0 {
                        if let Some(tb) = top_branches.get(work.top_branch_idx as usize) {
                            if dir_size != 0 {
                                tb.size_bytes.fetch_add(dir_size, Ordering::Relaxed);
                            }
                            if dir_files != 0 {
                                tb.file_count
                                    .fetch_add(dir_files as i64, Ordering::Relaxed);
                            }
                            if sub_count != 0 {
                                tb.folder_count.fetch_add(sub_count, Ordering::Relaxed);
                            }
                        }
                    }

                    // Single arena lock per directory to store direct stats + allocate child directory indices!
                    {
                        let mut arena_guard = arena.lock().unwrap();
                        let mut child_indices = Vec::with_capacity(pending_subdirs.len());
                        let next_depth = work.depth.saturating_add(1);

                        for sub in pending_subdirs.drain(..) {
                            let child_idx = arena_guard.len();
                            arena_guard.push(DirRecord {
                                parent_idx: work.dir_idx as i32,
                                depth: next_depth,
                                name: sub.name,
                                is_package: sub.is_pkg,
                                inside_cache: sub.inside_cache,
                                mtime_sec: sub.mtime_sec,
                                size_bytes: 0,
                                allocated_bytes: 0,
                                logical_bytes: 0,
                                file_count: 0,
                                folder_count: 0,
                                direct_files: Vec::new(),
                                folded_size: 0,
                                folded_alloc: 0,
                                folded_logical: 0,
                                folded_count: 0,
                                child_dirs: Vec::new(),
                                dominant_category: CategoryId::Other,
                            });
                            child_indices.push(child_idx);
                            new_work.push(DirWorkItem {
                                dir_idx: child_idx,
                                path: sub.path,
                                top_branch_idx: work.top_branch_idx,
                                depth: next_depth,
                                inside_cache: sub.inside_cache,
                                inside_app: sub.inside_app,
                            });
                        }

                        let node = &mut arena_guard[work.dir_idx];
                        node.size_bytes = dir_size;
                        node.allocated_bytes = dir_alloc;
                        node.logical_bytes = dir_logical;
                        node.file_count = dir_files;
                        node.direct_files = direct_files;
                        node.folded_size = folded_size;
                        node.folded_alloc = folded_alloc;
                        node.folded_logical = folded_logical;
                        node.folded_count = folded_count;
                        node.child_dirs = child_indices;
                    }

                    queue.finish_and_push(&mut new_work, cancel);

                    // Throttled live progress emission (lock-free top_branches read!)
                    if progress_interval_ms > 0 {
                        if let Some(ref cb) = on_progress {
                            let elapsed_ms = start.elapsed().as_millis() as u64;
                            let prev = last_report_ms.load(Ordering::Relaxed);
                            if elapsed_ms.saturating_sub(prev) >= progress_interval_ms
                                && last_report_ms
                                    .compare_exchange(
                                        prev,
                                        elapsed_ms,
                                        Ordering::AcqRel,
                                        Ordering::Relaxed,
                                    )
                                    .is_ok()
                            {
                                if let Ok(_g) = progress_lock.try_lock() {
                                    if !cancel.load(Ordering::Relaxed) {
                                        let mut preview: Vec<LivePreviewBranch> = top_branches
                                            .iter()
                                            .map(|b| LivePreviewBranch {
                                                name: b.name.clone(),
                                                path: b.path.clone(),
                                                size_bytes: b.size_bytes.load(Ordering::Relaxed),
                                                file_count: b.file_count.load(Ordering::Relaxed),
                                                folder_count: b
                                                    .folder_count
                                                    .load(Ordering::Relaxed),
                                                is_directory: b.is_directory,
                                                is_package: b.is_package,
                                                category: b.category,
                                            })
                                            .collect();
                                        preview.sort_unstable_by(|a, b| {
                                            b.size_bytes.cmp(&a.size_bytes)
                                        });
                                        preview.truncate(12);
                                        let cur_path_c =
                                            CString::new(work.path.as_os_str().as_bytes())
                                                .unwrap_or_else(|_| CString::new("/").unwrap());
                                        cb(&LiveProgressData {
                                            scanned_bytes: running_bytes.load(Ordering::Relaxed),
                                            file_count: running_files.load(Ordering::Relaxed),
                                            folder_count: running_folders.load(Ordering::Relaxed),
                                            current_path: cur_path_c,
                                            elapsed_seconds: start.elapsed().as_secs_f64(),
                                            top_children: preview,
                                        });
                                    }
                                }
                            }
                        }
                    }
                }

                // Merge thread-local categories & largest files ONCE at worker exit.
                {
                    let mut cat_guard = merged_categories.lock().unwrap();
                    for i in 0..CATEGORY_COUNT {
                        cat_guard[i].0 += local_cats[i].0;
                        cat_guard[i].1 += local_cats[i].1;
                    }
                }
                if !local_largest.is_empty() {
                    let mut lg_guard = merged_largest.lock().unwrap();
                    lg_guard.append(&mut local_largest);
                }
            });
        }
        });
    }

    let was_cancelled = cancel.load(Ordering::Relaxed);
    let mut dirs = arena.into_inner().unwrap();

    // Bottom-up roll-up sorted by descending depth: O(N_dirs)
    let mut order: Vec<usize> = (0..dirs.len()).collect();
    order.sort_unstable_by(|&a, &b| dirs[b].depth.cmp(&dirs[a].depth));

    for idx in order {
        // Determine dominant category for this directory
        let mut best_size: i64 = -1;
        let mut best_cat = CategoryId::Other;

        for &child_idx in &dirs[idx].child_dirs {
            let cs = dirs[child_idx].size_bytes;
            if cs > best_size {
                best_size = cs;
                best_cat = dirs[child_idx].dominant_category;
            }
        }
        for f in &dirs[idx].direct_files {
            if f.size_bytes > best_size {
                best_size = f.size_bytes;
                best_cat = f.category;
            }
        }
        if dirs[idx].is_package && is_app_bundle_name(&dirs[idx].name) {
            dirs[idx].dominant_category = CategoryId::Application;
        } else if dirs[idx].inside_cache {
            dirs[idx].dominant_category = CategoryId::CacheAndBuild;
        } else {
            dirs[idx].dominant_category = best_cat;
        }

        let parent = dirs[idx].parent_idx;
        if parent >= 0 {
            let p = parent as usize;
            let sz = dirs[idx].size_bytes;
            let al = dirs[idx].allocated_bytes;
            let lg = dirs[idx].logical_bytes;
            let fc = dirs[idx].file_count;
            let dc = dirs[idx].folder_count;
            dirs[p].size_bytes += sz;
            dirs[p].allocated_bytes += al;
            dirs[p].logical_bytes += lg;
            dirs[p].file_count += fc;
            dirs[p].folder_count += dc + 1;
        }
    }

    // Finalize Top-N largest files across all threads
    let mut largest = merged_largest.into_inner().unwrap();
    largest.sort_unstable_by(|a, b| {
        b.size_bytes
            .cmp(&a.size_bytes)
            .then_with(|| a.path.cmp(&b.path))
    });
    largest.truncate(max_large);

    let cats = merged_categories.into_inner().unwrap();
    let duration_secs = start.elapsed().as_secs_f64();

    encode_binary_result(
        &root_bytes,
        &dirs,
        &largest,
        &cats,
        skipped_count.load(Ordering::Relaxed),
        was_cancelled,
        duration_secs,
    )
}

// MARK: - Compact Little-Endian Binary Serialization

#[inline]
fn put_u8(out: &mut Vec<u8>, v: u8) {
    out.push(v);
}

#[inline]
fn put_u32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}

#[inline]
fn put_i32(out: &mut Vec<u8>, v: i32) {
    out.extend_from_slice(&v.to_le_bytes());
}

#[inline]
fn put_u64(out: &mut Vec<u8>, v: u64) {
    out.extend_from_slice(&v.to_le_bytes());
}

#[inline]
fn put_i64(out: &mut Vec<u8>, v: i64) {
    out.extend_from_slice(&v.to_le_bytes());
}

#[inline]
fn put_f64(out: &mut Vec<u8>, v: f64) {
    out.extend_from_slice(&v.to_le_bytes());
}

#[inline]
fn put_bytes(out: &mut Vec<u8>, b: &[u8]) {
    put_u32(out, b.len() as u32);
    out.extend_from_slice(b);
}

fn encode_empty_result(
    root_path: &[u8],
    display_name: &[u8],
    skipped: u64,
    was_cancelled: bool,
    duration_secs: f64,
) -> Vec<u8> {
    let mut out = Vec::with_capacity(256);
    put_u32(&mut out, BINARY_MAGIC);
    put_u32(&mut out, BINARY_VERSION);
    put_u8(&mut out, u8::from(was_cancelled));
    put_u64(&mut out, skipped);
    put_f64(&mut out, duration_secs);
    put_bytes(&mut out, root_path);
    put_u32(&mut out, 0); // categories
    put_u32(&mut out, 0); // largest files
    put_u32(&mut out, 1); // 1 root node
    put_u8(&mut out, NODE_FLAG_IS_DIR);
    put_u8(&mut out, CategoryId::Other as u8);
    put_i32(&mut out, -1);
    put_bytes(&mut out, display_name);
    put_i64(&mut out, 0);
    put_i64(&mut out, 0);
    put_i64(&mut out, 0);
    put_u64(&mut out, 0);
    put_u64(&mut out, 0);
    put_i64(&mut out, 0);
    out
}

/// Serializes the full tree in pre-order (root = index 0; every parent index < child index!) so
/// Swift can reconstruct the immutable tree in a single bottom-up pass with zero HashMaps.
fn encode_binary_result(
    root_path: &[u8],
    dirs: &[DirRecord],
    largest: &[LargestFileRecord],
    cats: &[(i64, i64); CATEGORY_COUNT],
    skipped: u64,
    was_cancelled: bool,
    duration_secs: f64,
) -> Vec<u8> {
    // Count total emitted nodes first (pre-order flattening)
    let mut out = Vec::with_capacity(dirs.len().saturating_mul(64).max(4096));
    put_u32(&mut out, BINARY_MAGIC);
    put_u32(&mut out, BINARY_VERSION);
    put_u8(&mut out, u8::from(was_cancelled));
    put_u64(&mut out, skipped);
    put_f64(&mut out, duration_secs);
    put_bytes(&mut out, root_path);

    // Category breakdown (sorted descending by size)
    let mut active_cats: Vec<(u8, i64, i64)> = cats
        .iter()
        .enumerate()
        .filter(|(_, &(bytes, _))| bytes > 0)
        .map(|(i, &(bytes, count))| (i as u8, bytes, count))
        .collect();
    active_cats.sort_unstable_by(|a, b| b.1.cmp(&a.1));
    put_u32(&mut out, active_cats.len() as u32);
    for (cat_id, bytes, count) in active_cats {
        put_u8(&mut out, cat_id);
        put_i64(&mut out, bytes);
        put_i64(&mut out, count);
    }

    // Largest files
    put_u32(&mut out, largest.len() as u32);
    for lf in largest {
        put_bytes(&mut out, &lf.path);
        put_i64(&mut out, lf.size_bytes);
        put_i64(&mut out, lf.allocated_bytes);
        put_i64(&mut out, lf.logical_bytes);
        put_i64(&mut out, lf.mtime_sec);
        put_u8(&mut out, lf.category as u8);
    }

    // Reserve placeholder for node count
    let node_count_pos = out.len();
    put_u32(&mut out, 0);
    let mut emitted_nodes: u32 = 0;

    // Pre-order iterative DFS emitting directory + sorted children (subdirs, direct files, synthetic tail)
    enum ChildKind {
        Dir(usize),
        File(usize),
        SyntheticTail,
    }

    struct Frame {
        dir_idx: usize,
        emitted_parent_idx: i32,
    }

    let mut stack = Vec::with_capacity(64);
    stack.push(Frame {
        dir_idx: 0,
        emitted_parent_idx: -1,
    });

    while let Some(frame) = stack.pop() {
        let d = &dirs[frame.dir_idx];
        let my_emitted_idx = emitted_nodes as i32;
        emitted_nodes += 1;

        let mut flags = NODE_FLAG_IS_DIR;
        if d.is_package {
            flags |= NODE_FLAG_IS_PACKAGE;
        }
        if d.mtime_sec > 0 {
            flags |= NODE_FLAG_HAS_MTIME;
        }
        put_u8(&mut out, flags);
        put_u8(&mut out, d.dominant_category as u8);
        put_i32(&mut out, frame.emitted_parent_idx);
        put_bytes(&mut out, &d.name);
        put_i64(&mut out, d.size_bytes);
        put_i64(&mut out, d.allocated_bytes);
        put_i64(&mut out, d.logical_bytes);
        put_u64(&mut out, d.file_count);
        put_u64(&mut out, d.folder_count);
        put_i64(&mut out, d.mtime_sec);

        // Sort children (subdirectories + kept direct files + optional synthetic tail) descending by size
        let mut child_order: Vec<(i64, ChildKind)> =
            Vec::with_capacity(d.child_dirs.len() + d.direct_files.len() + 1);
        for &sub_idx in &d.child_dirs {
            child_order.push((dirs[sub_idx].size_bytes, ChildKind::Dir(sub_idx)));
        }
        for (fi, f) in d.direct_files.iter().enumerate() {
            child_order.push((f.size_bytes, ChildKind::File(fi)));
        }
        if d.folded_count > 0 {
            child_order.push((d.folded_size, ChildKind::SyntheticTail));
        }
        child_order.sort_unstable_by(|a, b| b.0.cmp(&a.0));

        // Emit leaf files directly; push subdirectories in reverse order onto DFS stack so order is preserved.
        let mut sub_frames: Vec<Frame> = Vec::new();
        for (_, kind) in child_order {
            match kind {
                ChildKind::Dir(sub_idx) => {
                    sub_frames.push(Frame {
                        dir_idx: sub_idx,
                        emitted_parent_idx: my_emitted_idx,
                    });
                }
                ChildKind::File(fi) => {
                    let f = &d.direct_files[fi];
                    emitted_nodes += 1;
                    let flags = if f.mtime_sec > 0 {
                        NODE_FLAG_HAS_MTIME
                    } else {
                        0
                    };
                    put_u8(&mut out, flags);
                    put_u8(&mut out, f.category as u8);
                    put_i32(&mut out, my_emitted_idx);
                    put_bytes(&mut out, &f.name);
                    put_i64(&mut out, f.size_bytes);
                    put_i64(&mut out, f.allocated_bytes);
                    put_i64(&mut out, f.logical_bytes);
                    put_u64(&mut out, 1);
                    put_u64(&mut out, 0);
                    put_i64(&mut out, f.mtime_sec);
                }
                ChildKind::SyntheticTail => {
                    emitted_nodes += 1;
                    let tail_name = format!("其余 {} 个较小文件", d.folded_count);
                    put_u8(&mut out, NODE_FLAG_IS_SYNTHETIC);
                    put_u8(&mut out, CategoryId::Other as u8);
                    put_i32(&mut out, my_emitted_idx);
                    put_bytes(&mut out, tail_name.as_bytes());
                    put_i64(&mut out, d.folded_size);
                    put_i64(&mut out, d.folded_alloc);
                    put_i64(&mut out, d.folded_logical);
                    put_u64(&mut out, d.folded_count);
                    put_u64(&mut out, 0);
                    put_i64(&mut out, 0);
                }
            }
        }
        for sf in sub_frames.into_iter().rev() {
            stack.push(sf);
        }
    }

    // Backfill total emitted node count
    out[node_count_pos..node_count_pos + 4].copy_from_slice(&emitted_nodes.to_le_bytes());
    out
}
