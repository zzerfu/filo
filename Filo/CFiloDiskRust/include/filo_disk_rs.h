#ifndef FILO_DISK_RS_H
#define FILO_DISK_RS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FiloCancelToken FiloCancelToken;

FiloCancelToken *filo_cancel_token_new(void);
void filo_cancel_token_cancel(const FiloCancelToken *token);
void filo_cancel_token_free(FiloCancelToken *token);

typedef struct {
    int64_t size_bytes;
    int64_t allocated_bytes;
    int64_t logical_bytes;
    int64_t file_count;
    int64_t folder_count;
    uint8_t is_partial;
    uint8_t was_cancelled;
} FiloFolderSizeResult;

typedef void (*FiloFolderSizeProgressCallback)(
    const FiloFolderSizeResult *snapshot,
    void *context
);

FiloFolderSizeResult filo_compute_folder_size(
    const char *root_path,
    uint32_t max_threads,
    uint32_t progress_interval_ms,
    const FiloCancelToken *cancel_token,
    FiloFolderSizeProgressCallback progress_cb,
    void *context
);

typedef struct {
    const char *name;
    const char *path;
    int64_t size_bytes;
    int64_t file_count;
    int64_t folder_count;
    uint8_t is_directory;
    uint8_t is_package;
    uint8_t category_id;
} FiloPreviewChild;

typedef struct {
    int64_t scanned_bytes;
    int64_t file_count;
    int64_t folder_count;
    const char *current_path;
    double elapsed_seconds;
    const FiloPreviewChild *top_children;
    size_t top_children_count;
} FiloScanProgress;

typedef void (*FiloScanProgressCallback)(
    const FiloScanProgress *progress,
    void *context
);

typedef struct {
    uint8_t *ptr;
    size_t len;
    size_t cap;
} FiloBinaryBuffer;

void filo_binary_buffer_free(FiloBinaryBuffer buf);

FiloBinaryBuffer filo_scan_disk(
    const char *root_path,
    const char *root_display_name,
    uint32_t max_largest_files,
    uint32_t max_direct_files_per_folder,
    uint32_t progress_interval_ms,
    const FiloCancelToken *cancel_token,
    FiloScanProgressCallback progress_cb,
    void *context
);

#ifdef __cplusplus
}
#endif

#endif /* FILO_DISK_RS_H */
