//! Fast macOS `getattrlistbulk(2)` directory enumerator with automatic `read_dir` + `lstat` fallback.
//!
//! Fetching hundreds of directory entries + metadata (`name`, `dev`, `objtype`, `modtime`, `flags`,
//! `fileid`, `linkcount`, `allocsize`, `datalength`) in a single Darwin syscall eliminates per-file
//! `lstat(2)` overhead and scales linearly across Apple Silicon cores.

use std::ffi::{CStr, CString, OsStr};
use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

// Exact Darwin `<sys/attr.h>`, `<sys/vnode.h>`, `<sys/stat.h>`, `<fcntl.h>` constants (verified on arm64 macOS).
const ATTR_BIT_MAP_COUNT: u16 = 5;
const ATTR_CMN_RETURNED_ATTRS: u32 = 0x8000_0000;
const ATTR_CMN_ERROR: u32 = 0x2000_0000;
const ATTR_CMN_NAME: u32 = 0x0000_0001;
const ATTR_CMN_DEVID: u32 = 0x0000_0002;
const ATTR_CMN_OBJTYPE: u32 = 0x0000_0008;
const ATTR_CMN_MODTIME: u32 = 0x0000_0400;
const ATTR_CMN_FLAGS: u32 = 0x0004_0000;
const ATTR_CMN_FILEID: u32 = 0x0200_0000;

const ATTR_FILE_LINKCOUNT: u32 = 0x0000_0001;
const ATTR_FILE_ALLOCSIZE: u32 = 0x0000_0004;
const ATTR_FILE_DATALENGTH: u32 = 0x0000_0200;

const FSOPT_NOFOLLOW: u64 = 0x0000_0001;
const O_RDONLY: i32 = 0x0000_0000;
const O_NONBLOCK: i32 = 0x0000_0004;
const O_NOFOLLOW: i32 = 0x0000_0100;
const O_DIRECTORY: i32 = 0x0010_0000;
const O_CLOEXEC: i32 = 0x0100_0000;

pub const VREG: u32 = 1;
pub const VDIR: u32 = 2;
pub const VLNK: u32 = 5;

/// macOS APFS `SF_DATALESS`: content is evicted to cloud (e.g. iCloud Drive placeholder).
pub const SF_DATALESS: u32 = 0x4000_0000;

const EINTR: i32 = 4;
const EACCES: i32 = 13;
const EPERM: i32 = 1;
const ENOENT: i32 = 2;
const ENOTDIR: i32 = 20;

#[repr(C)]
#[derive(Copy, Clone)]
struct AttrList {
    bitmapcount: u16,
    reserved: u16,
    commonattr: u32,
    volattr: u32,
    dirattr: u32,
    fileattr: u32,
    forkattr: u32,
}

#[repr(C)]
#[derive(Copy, Clone)]
struct AttributeSet {
    commonattr: u32,
    volattr: u32,
    dirattr: u32,
    fileattr: u32,
    forkattr: u32,
}

#[repr(C)]
#[derive(Copy, Clone)]
struct AttrReference {
    attr_dataoffset: i32,
    attr_length: u32,
}

#[repr(C)]
#[derive(Copy, Clone)]
struct Timespec {
    tv_sec: i64,
    tv_nsec: i64,
}

extern "C" {
    fn open(path: *const i8, oflag: i32, ...) -> i32;
    fn close(fd: i32) -> i32;
    fn getattrlistbulk(
        dirfd: i32,
        attr_list: *mut AttrList,
        attr_buf: *mut u8,
        buf_size: usize,
        options: u64,
    ) -> i32;
    fn __error() -> *mut i32;
}

#[inline]
fn last_errno() -> i32 {
    unsafe { *__error() }
}

/// Borrowed per-entry metadata yielded directly out of the bulk kernel buffer (zero allocations).
pub struct BulkEntry<'a> {
    pub name: &'a [u8],
    pub dev: i32,
    pub obj_type: u32,
    pub mtime_sec: i64,
    pub flags: u32,
    pub file_id: u64,
    pub link_count: u32,
    pub alloc_size: i64,
    pub data_length: i64,
}

/// Computes effective display size, actual allocated bytes, and logical bytes from raw file metrics.
#[inline]
pub fn compute_file_sizes(flags: u32, alloc_size: i64, data_length: i64) -> (i64, i64, i64) {
    let logical = data_length.max(0);
    if (flags & SF_DATALESS) != 0 {
        return (0, 0, logical);
    }
    let blocks_bytes = alloc_size.max(0);
    let allocated = if blocks_bytes > 0 { blocks_bytes } else { logical };
    // Sparse / APFS-compressed files (`allocated < logical`) report real allocated size so sparse VM
    // images never exaggerate disk consumption; tiny files keep exact logical size instead of 4 KB rounding.
    let effective = if blocks_bytes > 0 && blocks_bytes < logical {
        blocks_bytes
    } else {
        logical
    };
    (effective, allocated, logical)
}

/// Reads root device ID & modification time of a directory path without following symlinks.
pub fn root_dir_info(path: &Path) -> Option<(i32, i64)> {
    let meta = fs::symlink_metadata(path).ok()?;
    Some((meta.dev() as i32, meta.mtime()))
}

/// Enumerates all direct children of `dir_path` via `getattrlistbulk(2)` using caller-supplied
/// reusable scratch buffer `buf`. Automatically falls back to `fs::read_dir` + `symlink_metadata`
/// on filesystems that don't support `getattrlistbulk` (e.g. certain FUSE/SMB/virtual mounts).
///
/// Returns `Ok(())` on success or `Err(errno)` if the directory could not be opened/read.
pub fn read_directory_bulk<F>(
    dir_path: &Path,
    buf: &mut [u8],
    should_cancel: &dyn Fn() -> bool,
    mut on_entry: F,
) -> Result<(), i32>
where
    F: FnMut(BulkEntry<'_>),
{
    let c_path = match CString::new(dir_path.as_os_str().as_bytes()) {
        Ok(c) => c,
        Err(_) => return Err(ENOENT),
    };

    let fd = unsafe {
        open(
            c_path.as_ptr(),
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK,
        )
    };
    if fd < 0 {
        return Err(last_errno());
    }

    struct FdGuard(i32);
    impl Drop for FdGuard {
        fn drop(&mut self) {
            unsafe {
                close(self.0);
            }
        }
    }
    let _guard = FdGuard(fd);

    let mut attr_list = AttrList {
        bitmapcount: ATTR_BIT_MAP_COUNT,
        reserved: 0,
        commonattr: ATTR_CMN_RETURNED_ATTRS
            | ATTR_CMN_ERROR
            | ATTR_CMN_NAME
            | ATTR_CMN_DEVID
            | ATTR_CMN_OBJTYPE
            | ATTR_CMN_MODTIME
            | ATTR_CMN_FLAGS
            | ATTR_CMN_FILEID,
        volattr: 0,
        dirattr: 0,
        fileattr: ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH,
        forkattr: 0,
    };

    let mut any_returned = false;
    loop {
        if should_cancel() {
            return Ok(());
        }

        let count = unsafe {
            getattrlistbulk(
                fd,
                &mut attr_list as *mut AttrList,
                buf.as_mut_ptr(),
                buf.len(),
                FSOPT_NOFOLLOW,
            )
        };

        if count == 0 {
            return Ok(());
        }
        if count < 0 {
            let err = last_errno();
            if err == EINTR {
                continue;
            }
            if !any_returned && err != EACCES && err != EPERM && err != ENOENT && err != ENOTDIR {
                drop(_guard);
                return read_directory_fallback(dir_path, should_cancel, on_entry);
            }
            return Err(err);
        }

        any_returned = true;
        let mut offset = 0usize;
        let buf_len = buf.len();
        let base_ptr = buf.as_ptr();

        for _ in 0..count {
            if offset + 4 > buf_len {
                break;
            }
            let rec_len = unsafe { (base_ptr.add(offset) as *const u32).read_unaligned() } as usize;
            if rec_len < 24 || offset + rec_len > buf_len {
                break;
            }

            let rec_end = offset + rec_len;
            let mut cur = offset + 4;

            if cur + std::mem::size_of::<AttributeSet>() > rec_end {
                offset = rec_end;
                continue;
            }
            let returned =
                unsafe { (base_ptr.add(cur) as *const AttributeSet).read_unaligned() };
            cur += std::mem::size_of::<AttributeSet>();

            // Per man 2 getattrlistbulk: ATTR_CMN_ERROR immediately follows ATTR_CMN_RETURNED_ATTRS when present.
            if (returned.commonattr & ATTR_CMN_ERROR) != 0 {
                if cur + 4 > rec_end {
                    offset = rec_end;
                    continue;
                }
                let entry_err = unsafe { (base_ptr.add(cur) as *const u32).read_unaligned() };
                cur += 4;
                if entry_err != 0 {
                    offset = rec_end;
                    continue;
                }
            }

            let mut name_slice: &[u8] = &[];
            if (returned.commonattr & ATTR_CMN_NAME) != 0 {
                if cur + std::mem::size_of::<AttrReference>() > rec_end {
                    offset = rec_end;
                    continue;
                }
                let ref_pos = cur;
                let name_ref =
                    unsafe { (base_ptr.add(cur) as *const AttrReference).read_unaligned() };
                cur += std::mem::size_of::<AttrReference>();

                let name_start = (ref_pos as isize) + (name_ref.attr_dataoffset as isize);
                if name_start >= 0 && (name_start as usize) < rec_end {
                    let ns = name_start as usize;
                    let max_len = (rec_end - ns).min(name_ref.attr_length as usize);
                    let raw = &buf[ns..ns + max_len];
                    let nul = raw.iter().position(|&b| b == 0).unwrap_or(raw.len());
                    name_slice = &raw[..nul];
                }
            }

            let mut dev: i32 = 0;
            if (returned.commonattr & ATTR_CMN_DEVID) != 0 && cur + 4 <= rec_end {
                dev = unsafe { (base_ptr.add(cur) as *const i32).read_unaligned() };
                cur += 4;
            }

            let mut obj_type: u32 = 0;
            if (returned.commonattr & ATTR_CMN_OBJTYPE) != 0 && cur + 4 <= rec_end {
                obj_type = unsafe { (base_ptr.add(cur) as *const u32).read_unaligned() };
                cur += 4;
            }

            let mut mtime_sec: i64 = 0;
            if (returned.commonattr & ATTR_CMN_MODTIME) != 0
                && cur + std::mem::size_of::<Timespec>() <= rec_end
            {
                let ts = unsafe { (base_ptr.add(cur) as *const Timespec).read_unaligned() };
                mtime_sec = ts.tv_sec;
                cur += std::mem::size_of::<Timespec>();
            }

            let mut flags: u32 = 0;
            if (returned.commonattr & ATTR_CMN_FLAGS) != 0 && cur + 4 <= rec_end {
                flags = unsafe { (base_ptr.add(cur) as *const u32).read_unaligned() };
                cur += 4;
            }

            let mut file_id: u64 = 0;
            if (returned.commonattr & ATTR_CMN_FILEID) != 0 && cur + 8 <= rec_end {
                file_id = unsafe { (base_ptr.add(cur) as *const u64).read_unaligned() };
                cur += 8;
            }

            let mut link_count: u32 = 1;
            if (returned.fileattr & ATTR_FILE_LINKCOUNT) != 0 && cur + 4 <= rec_end {
                link_count = unsafe { (base_ptr.add(cur) as *const u32).read_unaligned() };
                cur += 4;
            }

            let mut alloc_size: i64 = 0;
            if (returned.fileattr & ATTR_FILE_ALLOCSIZE) != 0 && cur + 8 <= rec_end {
                alloc_size = unsafe { (base_ptr.add(cur) as *const i64).read_unaligned() };
                cur += 8;
            }

            let mut data_length: i64 = 0;
            if (returned.fileattr & ATTR_FILE_DATALENGTH) != 0 && cur + 8 <= rec_end {
                data_length = unsafe { (base_ptr.add(cur) as *const i64).read_unaligned() };
            }

            if !name_slice.is_empty() && name_slice != b"." && name_slice != b".." {
                on_entry(BulkEntry {
                    name: name_slice,
                    dev,
                    obj_type,
                    mtime_sec,
                    flags,
                    file_id,
                    link_count,
                    alloc_size,
                    data_length,
                });
            }

            offset = rec_end;
        }
    }
}

/// Portable fallback using `read_dir` + `symlink_metadata` for filesystems where `getattrlistbulk` is unsupported.
fn read_directory_fallback<F>(
    dir_path: &Path,
    should_cancel: &dyn Fn() -> bool,
    mut on_entry: F,
) -> Result<(), i32>
where
    F: FnMut(BulkEntry<'_>),
{
    let rd = match fs::read_dir(dir_path) {
        Ok(rd) => rd,
        Err(e) => return Err(e.raw_os_error().unwrap_or(EACCES)),
    };
    for entry_res in rd {
        if should_cancel() {
            return Ok(());
        }
        let entry = match entry_res {
            Ok(e) => e,
            Err(_) => continue,
        };
        let fname = entry.file_name();
        let name_bytes = fname.as_bytes();
        if name_bytes.is_empty() || name_bytes == b"." || name_bytes == b".." {
            continue;
        }
        let meta = match fs::symlink_metadata(entry.path()) {
            Ok(m) => m,
            Err(_) => continue,
        };
        let ft = meta.file_type();
        let obj_type = if ft.is_dir() {
            VDIR
        } else if ft.is_file() {
            VREG
        } else if ft.is_symlink() {
            VLNK
        } else {
            0
        };
        let flags = {
            use std::os::macos::fs::MetadataExt as MacMetaExt;
            meta.st_flags()
        };
        on_entry(BulkEntry {
            name: name_bytes,
            dev: meta.dev() as i32,
            obj_type,
            mtime_sec: meta.mtime(),
            flags,
            file_id: meta.ino(),
            link_count: meta.nlink() as u32,
            alloc_size: (meta.blocks() as i64).saturating_mul(512),
            data_length: meta.size() as i64,
        });
    }
    Ok(())
}

/// Joins parent path bytes and a child filename byte slice cleanly without double slashes.
#[inline]
pub fn join_path_bytes(parent: &Path, name: &[u8]) -> std::path::PathBuf {
    let p_bytes = parent.as_os_str().as_bytes();
    let mut out = Vec::with_capacity(p_bytes.len() + 1 + name.len());
    out.extend_from_slice(p_bytes);
    if !p_bytes.ends_with(b"/") {
        out.push(b'/');
    }
    out.extend_from_slice(name);
    std::path::PathBuf::from(OsStr::from_bytes(&out))
}

#[allow(dead_code)]
pub fn cstr_to_path(ptr: *const i8) -> Option<std::path::PathBuf> {
    if ptr.is_null() {
        return None;
    }
    let bytes = unsafe { CStr::from_ptr(ptr).to_bytes() };
    Some(std::path::PathBuf::from(OsStr::from_bytes(bytes)))
}
