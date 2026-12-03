#define _POSIX_C_SOURCE 200809L

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

static void usage(const char *prog)
{
    fprintf(stderr,
            "Usage: %s [-d /dev/xdma0] [-a axi_addr] [-s size] [-p seed]\n"
            "\n"
            "Defaults: -d /dev/xdma0 -a 0x80000000 -s 4096 -p 0x5a\n",
            prog);
}

static uint64_t parse_u64(const char *text, const char *name)
{
    char *end = NULL;
    errno = 0;
    uint64_t value = strtoull(text, &end, 0);
    if (errno != 0 || end == text || *end != '\0') {
        fprintf(stderr, "Invalid %s: %s\n", name, text);
        exit(2);
    }
    return value;
}

static void make_dev_name(char *out, size_t out_size, const char *base,
                          const char *suffix)
{
    int n = snprintf(out, out_size, "%s_%s", base, suffix);
    if (n < 0 || (size_t)n >= out_size) {
        fprintf(stderr, "Device path is too long: %s_%s\n", base, suffix);
        exit(2);
    }
}

static void fill_pattern(uint8_t *buf, size_t size, uint8_t seed)
{
    for (size_t i = 0; i < size; ++i) {
        buf[i] = (uint8_t)(seed + (uint8_t)i);
    }
}

static void full_pwrite(int fd, const uint8_t *buf, size_t size, off_t offset,
                        const char *path)
{
    size_t done = 0;
    while (done < size) {
        ssize_t n = pwrite(fd, buf + done, size - done, offset + (off_t)done);
        if (n < 0) {
            perror(path);
            exit(1);
        }
        if (n == 0) {
            fprintf(stderr, "%s: short write at %zu bytes\n", path, done);
            exit(1);
        }
        done += (size_t)n;
    }
}

static void full_pread(int fd, uint8_t *buf, size_t size, off_t offset,
                       const char *path)
{
    size_t done = 0;
    while (done < size) {
        ssize_t n = pread(fd, buf + done, size - done, offset + (off_t)done);
        if (n < 0) {
            perror(path);
            exit(1);
        }
        if (n == 0) {
            fprintf(stderr, "%s: short read at %zu bytes\n", path, done);
            exit(1);
        }
        done += (size_t)n;
    }
}

int main(int argc, char **argv)
{
    const char *base_dev = "/dev/xdma0";
    uint64_t axi_addr = 0x80000000ull;
    size_t size = 4096;
    uint8_t seed = 0x5a;

    int opt;
    while ((opt = getopt(argc, argv, "d:a:s:p:h")) != -1) {
        switch (opt) {
        case 'd':
            base_dev = optarg;
            break;
        case 'a':
            axi_addr = parse_u64(optarg, "AXI address");
            break;
        case 's':
            size = (size_t)parse_u64(optarg, "size");
            if (size == 0) {
                fprintf(stderr, "Size must be non-zero\n");
                return 2;
            }
            break;
        case 'p':
            seed = (uint8_t)parse_u64(optarg, "seed");
            break;
        case 'h':
        default:
            usage(argv[0]);
            return opt == 'h' ? 0 : 2;
        }
    }

    if (axi_addr > (uint64_t)INT64_MAX) {
        fprintf(stderr, "AXI address is too large for pwrite/pread offset\n");
        return 2;
    }

    char h2c_path[256];
    char c2h_path[256];
    make_dev_name(h2c_path, sizeof(h2c_path), base_dev, "h2c_0");
    make_dev_name(c2h_path, sizeof(c2h_path), base_dev, "c2h_0");

    uint8_t *tx = NULL;
    uint8_t *rx = NULL;
    if (posix_memalign((void **)&tx, 4096, size) != 0 ||
        posix_memalign((void **)&rx, 4096, size) != 0) {
        fprintf(stderr, "Could not allocate %zu-byte buffers\n", size);
        free(tx);
        free(rx);
        return 1;
    }

    fill_pattern(tx, size, seed);
    memset(rx, 0, size);

    int h2c = open(h2c_path, O_WRONLY);
    if (h2c < 0) {
        perror(h2c_path);
        free(tx);
        free(rx);
        return 1;
    }

    int c2h = open(c2h_path, O_RDONLY);
    if (c2h < 0) {
        perror(c2h_path);
        close(h2c);
        free(tx);
        free(rx);
        return 1;
    }

    full_pwrite(h2c, tx, size, (off_t)axi_addr, h2c_path);
    full_pread(c2h, rx, size, (off_t)axi_addr, c2h_path);

    int ok = 1;
    for (size_t i = 0; i < size; ++i) {
        if (tx[i] != rx[i]) {
            fprintf(stderr,
                    "Mismatch at AXI 0x%llx: wrote 0x%02x read 0x%02x\n",
                    (unsigned long long)(axi_addr + i), tx[i], rx[i]);
            ok = 0;
            break;
        }
    }

    close(c2h);
    close(h2c);
    free(tx);
    free(rx);

    if (!ok) {
        return 1;
    }

    printf("PASS: verified %zu bytes at AXI 0x%llx via %s/%s\n",
           size, (unsigned long long)axi_addr, h2c_path, c2h_path);
    return 0;
}
