/* The ELF and the Python zip application share one release file. */
#define _XOPEN_SOURCE 700
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    char *archive = realpath("/proc/self/exe", NULL);
    if (!archive) {
        perror("piglit: resolving /proc/self/exe");
        return 1;
    }

    char **args = calloc((size_t)argc + 3, sizeof(*args));
    if (!args) {
        perror("piglit: allocating Python arguments");
        return 1;
    }

    args[0] = "/usr/bin/python3";
    args[1] = "-I";
    args[2] = archive;
    for (int i = 1; i < argc; ++i)
        args[i + 2] = argv[i];
    execv(args[0], args);
    perror("piglit: starting /usr/bin/python3");
    return 1;
}
