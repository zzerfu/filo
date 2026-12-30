//! Zero-allocation byte-slice file category classifier matching `DiskFileCategory` in `FiloCore`.

#[repr(u8)]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
pub enum CategoryId {
    Video = 0,
    ArchiveAndImage = 1,
    Application = 2,
    Image = 3,
    Audio = 4,
    DocumentAndCode = 5,
    CacheAndBuild = 6,
    Other = 7,
}

pub const CATEGORY_COUNT: usize = 8;

/// Case-insensitive ASCII check for cache / build artifact directory names.
#[inline]
pub fn is_cache_folder_name(name: &[u8]) -> bool {
    let mut buf = [0u8; 24];
    if name.len() > buf.len() {
        return false;
    }
    for (i, &b) in name.iter().enumerate() {
        buf[i] = b.to_ascii_lowercase();
    }
    matches!(
        &buf[..name.len()],
        b"caches"
            | b"cache"
            | b".cache"
            | b"deriveddata"
            | b"node_modules"
            | b".build"
            | b"target"
            | b"__pycache__"
            | b".gradle"
            | b"pods"
            | b"logs"
            | b".next"
            | b".nuxt"
            | b"dist"
            | b"build"
            | b".npm"
            | b".yarn"
            | b".pnpm-store"
    )
}

#[inline]
pub fn is_app_bundle_name(name: &[u8]) -> bool {
    ends_with_ignore_ascii_case(name, b".app")
}

#[inline]
pub fn is_package_directory_name(name: &[u8]) -> bool {
    ends_with_ignore_ascii_case(name, b".app")
        || ends_with_ignore_ascii_case(name, b".bundle")
        || ends_with_ignore_ascii_case(name, b".framework")
        || ends_with_ignore_ascii_case(name, b".xcodeproj")
        || ends_with_ignore_ascii_case(name, b".xcworkspace")
        || ends_with_ignore_ascii_case(name, b".photoslibrary")
        || ends_with_ignore_ascii_case(name, b".rtfd")
        || ends_with_ignore_ascii_case(name, b".pages")
        || ends_with_ignore_ascii_case(name, b".numbers")
        || ends_with_ignore_ascii_case(name, b".key")
}

#[inline]
fn ends_with_ignore_ascii_case(haystack: &[u8], suffix: &[u8]) -> bool {
    if haystack.len() < suffix.len() {
        return false;
    }
    let start = haystack.len() - suffix.len();
    haystack[start..].eq_ignore_ascii_case(suffix)
}

/// Zero-allocation classification directly from raw filename bytes.
#[inline]
pub fn classify(name: &[u8], inside_cache_dir: bool, inside_app_bundle: bool) -> CategoryId {
    if inside_app_bundle {
        return CategoryId::Application;
    }
    if inside_cache_dir {
        return CategoryId::CacheAndBuild;
    }
    let dot = match name.iter().rposition(|&b| b == b'.') {
        Some(pos) if pos > 0 && pos + 1 < name.len() => pos,
        _ => return CategoryId::Other,
    };
    let ext_raw = &name[dot + 1..];
    if ext_raw.len() > 16 {
        return CategoryId::Other;
    }
    let mut buf = [0u8; 16];
    for (i, &b) in ext_raw.iter().enumerate() {
        buf[i] = b.to_ascii_lowercase();
    }
    match &buf[..ext_raw.len()] {
        // Video
        b"mp4" | b"mov" | b"mkv" | b"avi" | b"webm" | b"m4v" | b"flv" | b"m2ts"
        | b"wmv" | b"mpg" | b"mpeg" | b"rmvb" | b"3gp" => CategoryId::Video,

        // Archive & Disk Image
        b"zip" | b"7z" | b"rar" | b"tar" | b"gz" | b"tgz" | b"bz2" | b"tbz2" | b"xz"
        | b"txz" | b"zst" | b"lz4" | b"dmg" | b"iso" | b"img" | b"pkg" | b"xip" | b"ipsw"
        | b"ova" | b"vmdk" | b"qcow2" | b"raw" | b"bin" | b"apk" | b"ipa" | b"wim" | b"cab" => {
            CategoryId::ArchiveAndImage
        }

        // Application
        b"app" | b"framework" | b"dylib" | b"kext" | b"plugin" | b"prefpane" | b"xpc"
        | b"bundle" | b"appex" | b"so" => CategoryId::Application,

        // Image
        b"png" | b"jpg" | b"jpeg" | b"heic" | b"heif" | b"webp" | b"gif" | b"tiff" | b"tif"
        | b"bmp" | b"svg" | b"psd" | b"ai" | b"cr2" | b"cr3" | b"nef" | b"arw" | b"dng"
        | b"ico" | b"icns" | b"avif" | b"exr" | b"tga" => CategoryId::Image,

        // Audio
        b"mp3" | b"flac" | b"wav" | b"m4a" | b"aac" | b"ogg" | b"opus" | b"aiff" | b"aif"
        | b"alac" | b"wma" | b"mid" | b"midi" | b"caf" => CategoryId::Audio,

        // Document & Code
        b"pdf" | b"doc" | b"docx" | b"xls" | b"xlsx" | b"ppt" | b"pptx" | b"pages"
        | b"numbers" | b"key" | b"txt" | b"md" | b"markdown" | b"rtf" | b"csv" | b"tsv"
        | b"json" | b"xml" | b"yaml" | b"yml" | b"toml" | b"swift" | b"py" | b"js" | b"ts"
        | b"tsx" | b"jsx" | b"rs" | b"go" | b"c" | b"cpp" | b"cc" | b"h" | b"hpp" | b"m"
        | b"mm" | b"java" | b"kt" | b"kts" | b"html" | b"htm" | b"css" | b"scss" | b"sql"
        | b"sh" | b"zsh" | b"bash" | b"epub" | b"sketch" | b"fig" => CategoryId::DocumentAndCode,

        // Cache & Build
        b"log" | b"cache" | b"tmp" | b"temp" | b"o" | b"a" | b"pch" | b"dsym"
        | b"xcuserstate" | b"pyc" | b"class" | b"map" | b"bak" => CategoryId::CacheAndBuild,

        _ => CategoryId::Other,
    }
}
