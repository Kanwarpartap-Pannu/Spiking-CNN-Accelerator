// Virtual serial port for the co-simulation (cosim_tb.sv), through SystemVerilog DPI.
//
// Opens a pseudo-terminal pair. The slave side (e.g. /dev/ttys012) behaves like
// a serial port: the host script opens it like the board's USB-UART. The
// simulation reads and writes the master side, one byte at a time.
//
// macOS and Linux only (posix_openpt).

#define _XOPEN_SOURCE 600
#define _DARWIN_C_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

// Verilator compiles this file as C++; DPI functions need C linkage
#ifdef __cplusplus
extern "C" {
#endif

static int master_fd = -1;
static int slave_fd = -1;    // kept open so the port stays valid between host connections

// Create the port, put it in raw mode and write its path to port_file.
// Returns 0 on success.
int pty_open(const char *port_file) {
    master_fd = posix_openpt(O_RDWR | O_NOCTTY);
    if (master_fd < 0 || grantpt(master_fd) != 0 || unlockpt(master_fd) != 0) {
        perror("cosim: posix_openpt");
        return -1;
    }
    const char *name = ptsname(master_fd);
    if (!name) {
        perror("cosim: ptsname");
        return -1;
    }

    slave_fd = open(name, O_RDWR | O_NOCTTY);
    if (slave_fd >= 0) {
        struct termios t;
        if (tcgetattr(slave_fd, &t) == 0) {
            cfmakeraw(&t);                     // bytes pass through unchanged
            tcsetattr(slave_fd, TCSANOW, &t);
        }
    }
    fcntl(master_fd, F_SETFL, fcntl(master_fd, F_GETFL) | O_NONBLOCK);

    FILE *f = fopen(port_file, "w");
    if (f) {
        fprintf(f, "%s\n", name);
        fclose(f);
    }
    printf("cosim: virtual serial port is %s (written to %s)\n", name, port_file);
    fflush(stdout);
    return 0;
}

// Next byte from the host, or -1 if none is waiting.
int pty_read_byte(void) {
    unsigned char b;
    ssize_t n = read(master_fd, &b, 1);
    return (n == 1) ? (int)b : -1;
}

// Send one byte to the host.
void pty_write_byte(int b) {
    unsigned char c = (unsigned char)b;
    for (;;) {
        ssize_t n = write(master_fd, &c, 1);
        if (n == 1) return;
        if (n < 0 && errno != EAGAIN && errno != EINTR) return;
        usleep(100);
    }
}

// Let the CPU rest while the host is not sending.
void pty_sleep_us(int us) {
    usleep((useconds_t)us);
}

#ifdef __cplusplus
}
#endif
