#include "src/rar.hpp"
#include "src/dll.hpp"
#include "include/tanzeel_rar.h"

namespace {

std::wstring wide(const char *text) {
    std::wstring out;
    if (text != nullptr) UtfToWide(text, out);
    return out;
}

std::string narrow(const wchar_t *text) {
    std::string out;
    if (text != nullptr) WideToUtf(std::wstring(text), out);
    return out;
}

struct Walk {
    const tz_rar_callbacks *callbacks = nullptr;
    std::wstring password;
    bool reading_now = false, stopped = false, asked = false;
};

int CALLBACK on_message(UINT message, LPARAM user, LPARAM p1, LPARAM p2) {
    Walk *walk = reinterpret_cast<Walk *>(user);
    switch (message) {
    case UCM_PROCESSDATA:
        if (walk->callbacks->data(walk->callbacks->context, reinterpret_cast<const uint8_t *>(p1), static_cast<size_t>(p2)) != 0) {
            walk->stopped = true;
            return -1;
        }
        return 1;
    case UCM_CHANGEVOLUMEW:
        if (p2 == RAR_VOL_ASK) {
            if (walk->callbacks->missing) walk->callbacks->missing(walk->callbacks->context, narrow(reinterpret_cast<const wchar_t *>(p1)).c_str());
            return -1;
        }
        return 1;
    case UCM_CHANGEVOLUME:
        return p2 == RAR_VOL_ASK ? -1 : 1;
    case UCM_NEEDPASSWORDW: {
        walk->asked = true;
        if (walk->password.empty()) return -1;
        wchar_t *out = reinterpret_cast<wchar_t *>(p1);
        size_t room = static_cast<size_t>(p2);
        if (room == 0) return -1;
        wcsncpy(out, walk->password.c_str(), room - 1);
        out[room - 1] = 0;
        return 1;
    }
    case UCM_NEEDPASSWORD:
        return -1;
    case UCM_LARGEDICT:
        return 1; // the caller has looked at `dictionary` before asking for the file
    }
    return 0;
}

} // namespace

int tz_rar_walk(const char *path, const char *password, int reading, const tz_rar_callbacks *callbacks, tz_rar_info *info) {
    Walk walk;
    walk.callbacks = callbacks;
    walk.password = wide(password);
    std::wstring name = wide(path);

    RAROpenArchiveDataEx open{};
    open.ArcNameW = const_cast<wchar_t *>(name.c_str());
    open.OpenMode = reading ? RAR_OM_EXTRACT : RAR_OM_LIST;
    open.Callback = on_message;
    open.UserData = reinterpret_cast<LPARAM>(&walk);
    HANDLE archive = RAROpenArchiveEx(&open);
    if (info != nullptr) {
        info->is_volume = (open.Flags & ROADF_VOLUME) != 0;
        info->is_first_volume = (open.Flags & ROADF_FIRSTVOLUME) != 0;
        info->is_solid = (open.Flags & ROADF_SOLID) != 0;
        info->has_locked_names = (open.Flags & ROADF_ENCHEADERS) != 0;
    }
    if (archive == nullptr || open.OpenResult != 0) {
        if (archive != nullptr) RARCloseArchive(archive);
        int why = open.OpenResult == 0 ? ERAR_EOPEN : static_cast<int>(open.OpenResult);
        return walk.asked ? (walk.password.empty() ? TZ_RAR_NEEDS_PASSWORD : TZ_RAR_WRONG_PASSWORD) : why;
    }

    std::vector<wchar_t> long_name(0x10000), link_name(0x10000);
    int result = 0, index = 0;
    while (true) {
        RARHeaderDataEx header{};
        header.FileNameEx = long_name.data();
        header.FileNameExSize = static_cast<unsigned>(long_name.size());
        header.RedirName = link_name.data();
        header.RedirNameSize = static_cast<unsigned>(link_name.size());
        long_name[0] = link_name[0] = 0;
        result = RARReadHeaderEx(archive, &header);
        if (result == ERAR_END_ARCHIVE) { result = 0; break; }
        if (result != 0) break;
        // The rest of a file that began in an earlier part: not an entry of its own.
        if (header.Flags & RHDF_SPLITBEFORE) {
            result = RARProcessFileW(archive, RAR_SKIP, nullptr, nullptr);
            if (result != 0) break;
            continue;
        }
        std::string text = narrow(long_name.data()), target = narrow(link_name.data());
        tz_rar_entry entry{};
        entry.path = text.c_str();
        entry.link_target = target.c_str();
        uint64_t size = (static_cast<uint64_t>(header.UnpSizeHigh) << 32) | header.UnpSize;
        entry.size = size > 0x3FFFFFFFFFFFFFFFULL ? -1 : static_cast<int64_t>(size);
        entry.packed = static_cast<int64_t>(((static_cast<uint64_t>(header.PackSizeHigh) << 32) | header.PackSize) & 0x3FFFFFFFFFFFFFFFULL);
        uint64_t raw = (static_cast<uint64_t>(header.MtimeHigh) << 32) | header.MtimeLow; // 100 ns since 1601
        entry.modified = raw > 116444736000000000ULL ? static_cast<int64_t>((raw - 116444736000000000ULL) / 10000000ULL) : 0;
        entry.dictionary = static_cast<uint64_t>(header.DictSize) * 1024;
        entry.is_folder = (header.Flags & RHDF_DIRECTORY) != 0;
        entry.is_encrypted = (header.Flags & RHDF_ENCRYPTED) != 0;
        entry.is_solid = (header.Flags & RHDF_SOLID) != 0;
        entry.link_kind = static_cast<int>(header.RedirType);

        tz_rar_action action = callbacks->entry(callbacks->context, index, &entry);
        if (action == TZ_RAR_STOP) { result = 0; break; }
        bool read = reading && action == TZ_RAR_READ;
        walk.asked = false;
        ErrHandler.Clean(); // one damaged file says nothing about the next
        int one = RARProcessFileW(archive, read ? RAR_TEST : RAR_SKIP, nullptr, nullptr);
        if (walk.stopped) { result = TZ_RAR_STOPPED; break; }
        if (read) {
            // Without a password the library reports damage, or a missing password.
            if (one != 0 && entry.is_encrypted && walk.password.empty()) one = TZ_RAR_NEEDS_PASSWORD;
            callbacks->done(callbacks->context, index, one);
            if (one == ERAR_BAD_ARCHIVE || one == ERAR_EOPEN || one == ERAR_EREAD || one == ERAR_NO_MEMORY || one == TZ_RAR_NEEDS_PASSWORD || one == ERAR_BAD_PASSWORD) { result = one; break; }
        } else if (one != 0) {
            result = one;
            break;
        }
        index++;
    }
    RARCloseArchive(archive);
    if (walk.stopped) return TZ_RAR_STOPPED;
    return result;
}

char *tz_rar_first_volume(const char *path, int new_numbering) {
    std::wstring first;
    VolNameToFirstName(wide(path), first, new_numbering != 0);
    return strdup(narrow(first.c_str()).c_str());
}
