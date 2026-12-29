// The only door from Tanzeel to the UnRAR library: list what is in an archive, and read
// chosen files as a stream of bytes. The library itself never writes to disk here.
#ifndef TANZEEL_RAR_H
#define TANZEEL_RAR_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    const char *path;        // UTF-8, folders separated by "/"
    const char *link_target; // for links and copies of another entry
    int64_t size;            // -1 when the archive doesn't say
    int64_t packed;
    int64_t modified;        // seconds since 1970, 0 when unknown
    uint64_t dictionary;     // bytes of memory needed to unpack it
    int is_folder;
    int is_encrypted;
    int is_solid;            // needs the files before it
    int link_kind;           // 0 none, 1-3 link, 4 hard link, 5 copy of another entry
} tz_rar_entry;

typedef struct {
    int is_volume, is_first_volume, is_solid, has_locked_names;
} tz_rar_info;

typedef enum { TZ_RAR_STOP = -1, TZ_RAR_SKIP = 0, TZ_RAR_READ = 1 } tz_rar_action;

typedef struct {
    void *context;
    // Called for every entry, in archive order.
    tz_rar_action (*entry)(void *context, int index, const tz_rar_entry *entry);
    // Bytes of the entry being read. Anything but 0 stops everything.
    int (*data)(void *context, const uint8_t *bytes, size_t count);
    // The entry has been read; `result` is 0 when it is complete and its checksum is right.
    void (*done)(void *context, int index, int result);
    // A further part of the archive isn't there.
    void (*missing)(void *context, const char *path);
} tz_rar_callbacks;

enum {
    TZ_RAR_OK = 0, TZ_RAR_NO_MEMORY = 11, TZ_RAR_DAMAGED = 12, TZ_RAR_NOT_RAR = 13, TZ_RAR_UNKNOWN_FORMAT = 14,
    TZ_RAR_CANNOT_OPEN = 15, TZ_RAR_NEEDS_PASSWORD = 22, TZ_RAR_WRONG_PASSWORD = 24, TZ_RAR_LARGE_DICTIONARY = 25,
    TZ_RAR_STOPPED = 100
};

// Walks through the archive. `reading` = 0 only lists. Not for two threads at once: the library
// keeps some of its state in globals.
int tz_rar_walk(const char *path, const char *password, int reading, const tz_rar_callbacks *callbacks, tz_rar_info *info);

// "x.part3.rar" or "x.r01" → the first part's path. Free the result with free().
char *tz_rar_first_volume(const char *path, int new_numbering);

#ifdef __cplusplus
}
#endif
#endif
