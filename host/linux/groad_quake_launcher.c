// Run the packaged game from any working directory on a Linux Wayland desktop.
#define _GNU_SOURCE
#include <errno.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static bool has_arg(char **args, const char *name)
{
    for (; *args; ++args)
        if (!strcmp(*args, name))
            return true;
    return false;
}

int main(int argc, char **argv)
{
    bool tang = argc > 1 && !strcmp(argv[1], "--tang");
    char **extra = argv + 1 + tang;
    if (*extra && !strcmp(*extra, "--help")) {
        puts("Usage: quake [--tang] [Quake options and +commands]");
        return 0;
    }

    char *dir = realpath("/proc/self/exe", NULL);
    if (!dir) {
        perror("quake: locating the launcher");
        return 1;
    }
    *strrchr(dir, '/') = '\0';
    char *engine;
    if (tang)
        engine = "/usr/local/libexec/groadgpu/tyr-glquake-tang-read-stream";
    else if (asprintf(&engine, "%s/tyr-glquake", dir) < 0) {
        perror("quake: constructing the engine path");
        return 1;
    }

    char **args = calloc((size_t)argc + 17, sizeof(*args));
    if (!args) {
        perror("quake: allocating arguments");
        return 1;
    }
    int n = 0;
    // TyrQuake also rebuilds a fixed-size command line from this vector.
    args[n++] = tang ? "tyr-glquake-tang-read-stream" : "tyr-glquake";
    if (!has_arg(extra, "-basedir")) {
        // The engine limits game paths to 128 bytes. Inherit the absolute
        // launcher directory across exec and pass a short path even if moved.
        if (chdir(dir) || access("id1/pak0.pak", R_OK)) {
            fprintf(stderr, "quake: cannot read %s/id1/pak0.pak: %s\n", dir, strerror(errno));
            return 1;
        }
        args[n++] = "-basedir";
        args[n++] = ".";
    }
    if (!has_arg(extra, "-width") && !has_arg(extra, "-height")) {
        args[n++] = "-width";
        args[n++] = "640";
        args[n++] = "-height";
        args[n++] = "360";
    }
    args[n++] = "-window";
    args[n++] = "+m_freelook";
    args[n++] = "1";
    args[n++] = "+viewsize";
    args[n++] = "100";
    bool user_command = false;
    for (; *extra; ++extra) {
        if ((*extra)[0] == '+')
            user_command = true;
        args[n++] = *extra;
    }
    if (!user_command) {
        args[n++] = "+map";
        args[n++] = "start";
    }

    if (setenv("GROAD_REQUIRE_NATIVE_TARGET", "1", 0) ||
        setenv("GROAD_WINDOW_WIDTH", tang ? "1280" : "1600", 0) ||
        setenv("GROAD_WINDOW_HEIGHT", tang ? "720" : "900", 0) ||
        setenv("GROAD_LOG", "quiet", 0) ||
        (tang && setenv("GROAD_TANG_DEVICE", "/dev/gowin_pcie_demo", 0))) {
        perror("quake: preparing the game environment");
        return 1;
    }

    execv(engine, args);
    fprintf(stderr, "quake: cannot start %s: %s\n", engine, strerror(errno));
    if (tang)
        fputs("Install the Tang game executable using the release install.sh first.\n", stderr);
    return 1;
}
