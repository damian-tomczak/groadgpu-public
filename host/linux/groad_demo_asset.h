#ifndef GROAD_DEMO_ASSET_H
#define GROAD_DEMO_ASSET_H

#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* Explicit paths are relative to the caller. Release binaries carry their
 * default assets alongside the executable; source-tree runs use the cwd. */
static inline const char *groad_demo_asset(const char *requested, const char *relative,
                                           char path[PATH_MAX])
{
    if (requested)
        return requested;
    if (realpath("/proc/self/exe", path)) {
        char *slash = strrchr(path, '/');
        if (slash && strlen(relative) < (size_t)(path + PATH_MAX - slash - 1)) {
            strcpy(slash + 1, relative);
            if (access(path, R_OK) == 0)
                return path;
        }
    }
    return relative;
}

#endif
