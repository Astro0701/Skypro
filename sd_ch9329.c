// sd_ch9329.c — CH9329 UART-to-USB-HID hardware keyboard/mouse controller implementation

#include "sd_ch9329.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

#ifdef __APPLE__
#include <IOKit/serial/ioss.h>
#endif

static void setErrLocked(SDCH9329Context *ctx, const char *msg) {
    snprintf(ctx->lastError, sizeof(ctx->lastError), "%s", msg ? msg : "");
}

void sd_ch9329_init(SDCH9329Context *ctx) {
    memset(ctx, 0, sizeof(*ctx));
    pthread_mutex_init(&ctx->lock, NULL);
    ctx->fd = -1;
    ctx->baud = 9600;
}

void sd_ch9329_destroy(SDCH9329Context *ctx) {
    sd_ch9329_close(ctx);
    pthread_mutex_destroy(&ctx->lock);
}

static int isLikelyUsbSerialName(const char *name) {
    if (strncmp(name, "cu.", 3) != 0) return 0;
    if (strstr(name, "Bluetooth") != NULL) return 0;
    if (strstr(name, "debug-console") != NULL) return 0;
    if (strstr(name, "wlan-debug") != NULL) return 0;
    if (strstr(name, "usbserial") != NULL) return 1;
    if (strstr(name, "wchusbserial") != NULL) return 1;
    if (strstr(name, "usbmodem") != NULL) return 1;
    if (strstr(name, "SLAB_USBtoUART") != NULL) return 1;
    if (strstr(name, "usb") != NULL || strstr(name, "USB") != NULL) return 1;
    return 0;
}

static int cmpPortNames(const void *a, const void *b) {
    return strcmp((const char *)a, (const char *)b);
}

int sd_ch9329_list_ports(char outPaths[][256], int maxPorts) {
    if (!outPaths || maxPorts <= 0) return 0;
    DIR *d = opendir("/dev");
    if (!d) return 0;
    int count = 0;
    struct dirent *ent = NULL;
    while ((ent = readdir(d)) != NULL && count < maxPorts) {
        if (isLikelyUsbSerialName(ent->d_name)) {
            snprintf(outPaths[count], 256, "/dev/%s", ent->d_name);
            count++;
        }
    }
    closedir(d);
    if (count > 1) {
        qsort(outPaths, (size_t)count, 256, cmpPortNames);
    }
    return count;
}

static speed_t baudToSpeed(int baud) {
    switch (baud) {
        case 9600:   return B9600;
        case 19200:  return B19200;
        case 38400:  return B38400;
        case 57600:  return B57600;
        case 115200: return B115200;
        default:     return B9600;
    }
}

int sd_ch9329_open(SDCH9329Context *ctx, const char *portPath, int baud) {
    if (!ctx || !portPath || !portPath[0]) return -1;
    if (baud <= 0) baud = 9600;

    pthread_mutex_lock(&ctx->lock);
    if (ctx->fd >= 0) {
        close(ctx->fd);
        ctx->fd = -1;
        ctx->connected = 0;
    }

    int fd = open(portPath, O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (fd < 0) {
        char ebuf[160];
        snprintf(ebuf, sizeof(ebuf), "open(%s) failed: %s", portPath, strerror(errno));
        setErrLocked(ctx, ebuf);
        pthread_mutex_unlock(&ctx->lock);
        return -1;
    }

    // Clear O_NONBLOCK for predictable writes (reads use poll timeout)
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(fd, F_SETFL, flags & ~O_NONBLOCK);
    }

    struct termios tio;
    if (tcgetattr(fd, &tio) == 0) {
        cfmakeraw(&tio);
        tio.c_cflag &= ~(PARENB | CSTOPB | CSIZE | CRTSCTS);
        tio.c_cflag |= (CS8 | CREAD | CLOCAL);
        tio.c_iflag &= ~(IXON | IXOFF | IXANY);
        tio.c_cc[VMIN]  = 0;
        tio.c_cc[VTIME] = 1; // 100ms read timeout
        speed_t spd = baudToSpeed(baud);
        cfsetispeed(&tio, spd);
        cfsetospeed(&tio, spd);
        (void)tcsetattr(fd, TCSANOW, &tio);
#ifdef IOSSIOSPEED
        speed_t custom = (speed_t)baud;
        (void)ioctl(fd, IOSSIOSPEED, &custom);
#endif
        tcflush(fd, TCIOFLUSH);
    }

    ctx->fd = fd;
    ctx->connected = 1;
    ctx->baud = baud;
    snprintf(ctx->portPath, sizeof(ctx->portPath), "%s", portPath);
    ctx->chipVersion = 0;
    ctx->usbConnected = 0;
    ctx->ledFlags = 0;
    setErrLocked(ctx, "");
    pthread_mutex_unlock(&ctx->lock);
    return 0;
}

void sd_ch9329_close(SDCH9329Context *ctx) {
    if (!ctx) return;
    pthread_mutex_lock(&ctx->lock);
    if (ctx->fd >= 0) {
        close(ctx->fd);
        ctx->fd = -1;
    }
    ctx->connected = 0;
    ctx->usbConnected = 0;
    pthread_mutex_unlock(&ctx->lock);
}

int sd_ch9329_is_connected(SDCH9329Context *ctx) {
    if (!ctx) return 0;
    pthread_mutex_lock(&ctx->lock);
    int c = (ctx->fd >= 0 && ctx->connected);
    pthread_mutex_unlock(&ctx->lock);
    return c;
}

size_t sd_ch9329_build_frame(uint8_t cmd, const uint8_t *data, uint8_t dataLen,
                             uint8_t *outBuf, size_t outCap) {
    size_t total = (size_t)dataLen + 6u;
    if (!outBuf || outCap < total) return 0;
    outBuf[0] = SD_CH9329_HEAD1;
    outBuf[1] = SD_CH9329_HEAD2;
    outBuf[2] = SD_CH9329_ADDR;
    outBuf[3] = cmd;
    outBuf[4] = dataLen;
    if (dataLen > 0 && data) {
        memcpy(outBuf + 5, data, dataLen);
    }
    uint32_t sum = 0;
    for (size_t i = 0; i < 5u + (size_t)dataLen; i++) {
        sum += outBuf[i];
    }
    outBuf[5u + dataLen] = (uint8_t)(sum & 0xFFu);
    return total;
}

void sd_ch9329_screen_to_abs(double x, double y, double screenW, double screenH,
                             uint16_t *outX, uint16_t *outY) {
    if (screenW < 1.0) screenW = 1920.0;
    if (screenH < 1.0) screenH = 1080.0;
    if (x < 0.0) x = 0.0;
    if (y < 0.0) y = 0.0;
    if (x > screenW) x = screenW;
    if (y > screenH) y = screenH;
    long ax = lround((x * 4096.0) / screenW);
    long ay = lround((y * 4096.0) / screenH);
    if (ax < 0) ax = 0;
    if (ax > 4095) ax = 4095;
    if (ay < 0) ay = 0;
    if (ay > 4095) ay = 4095;
    if (outX) *outX = (uint16_t)ax;
    if (outY) *outY = (uint16_t)ay;
}

static int writeFrameLocked(SDCH9329Context *ctx, uint8_t cmd, const uint8_t *data, uint8_t dataLen) {
    if (ctx->fd < 0 || !ctx->connected) {
        setErrLocked(ctx, "serial not connected");
        ctx->packetsFailed++;
        return -1;
    }
    uint8_t frame[64];
    size_t flen = sd_ch9329_build_frame(cmd, data, dataLen, frame, sizeof(frame));
    if (flen == 0) {
        ctx->packetsFailed++;
        return -1;
    }

    size_t sent = 0;
    while (sent < flen) {
        ssize_t n = write(ctx->fd, frame + sent, flen - sent);
        if (n < 0) {
            if (errno == EINTR) continue;
            char ebuf[160];
            snprintf(ebuf, sizeof(ebuf), "serial write error: %s", strerror(errno));
            setErrLocked(ctx, ebuf);
            ctx->packetsFailed++;
            // Disconnect on fatal device removal (ENXIO/EIO/EBADF)
            if (errno == ENXIO || errno == EIO || errno == EBADF) {
                close(ctx->fd);
                ctx->fd = -1;
                ctx->connected = 0;
            }
            return -1;
        }
        sent += (size_t)n;
    }
    ctx->packetsSent++;
    return 0;
}

int sd_ch9329_get_info(SDCH9329Context *ctx, int timeoutMs,
                       uint8_t *outVersion, uint8_t *outUsbConnected, uint8_t *outLedFlags) {
    if (!ctx) return -1;
    if (timeoutMs <= 0) timeoutMs = 300;

    pthread_mutex_lock(&ctx->lock);
    if (ctx->fd < 0 || !ctx->connected) {
        setErrLocked(ctx, "serial not connected");
        pthread_mutex_unlock(&ctx->lock);
        return -1;
    }
    tcflush(ctx->fd, TCIFLUSH);

    if (writeFrameLocked(ctx, SD_CH9329_CMD_GET_INFO, NULL, 0) != 0) {
        pthread_mutex_unlock(&ctx->lock);
        return -1;
    }

    // Expected reply: 57 AB 00 81 08 [ver] [usb] [led] [5 reserved bytes] [sum] = 14 bytes
    uint8_t rx[64];
    size_t got = 0;
    int remaining = timeoutMs;
    while (remaining > 0 && got < sizeof(rx)) {
        struct pollfd pfd;
        pfd.fd = ctx->fd;
        pfd.events = POLLIN;
        pfd.revents = 0;
        int step = remaining > 50 ? 50 : remaining;
        int pr = poll(&pfd, 1, step);
        remaining -= step;
        if (pr <= 0) continue;
        if (pfd.revents & POLLIN) {
            ssize_t n = read(ctx->fd, rx + got, sizeof(rx) - got);
            if (n > 0) {
                got += (size_t)n;
                // Scan for valid 57 AB ... 81 reply frame
                for (size_t i = 0; i + 6 <= got; i++) {
                    if (rx[i] == SD_CH9329_HEAD1 && rx[i + 1] == SD_CH9329_HEAD2 && rx[i + 3] == 0x81u) {
                        uint8_t plen = rx[i + 4];
                        size_t need = i + 5u + plen + 1u;
                        if (got >= need && plen >= 3) {
                            uint32_t sum = 0;
                            for (size_t j = i; j < need - 1; j++) sum += rx[j];
                            if ((uint8_t)(sum & 0xFFu) == rx[need - 1]) {
                                ctx->chipVersion  = rx[i + 5];
                                ctx->usbConnected = rx[i + 6];
                                ctx->ledFlags     = rx[i + 7];
                                if (outVersion)      *outVersion      = ctx->chipVersion;
                                if (outUsbConnected) *outUsbConnected = ctx->usbConnected;
                                if (outLedFlags)     *outLedFlags     = ctx->ledFlags;
                                setErrLocked(ctx, "");
                                pthread_mutex_unlock(&ctx->lock);
                                return 0;
                            }
                        }
                    }
                }
            }
        }
    }

    setErrLocked(ctx, "CH9329 GET_INFO timeout (no valid 0x81 reply)");
    pthread_mutex_unlock(&ctx->lock);
    return -1;
}

int sd_ch9329_send_mouse_abs(SDCH9329Context *ctx, uint8_t buttons,
                             uint16_t absX, uint16_t absY, int8_t wheel) {
    if (!ctx) return -1;
    if (absX > 4095) absX = 4095;
    if (absY > 4095) absY = 4095;
    uint8_t data[7];
    data[0] = 0x02u; // absolute mode flag
    data[1] = buttons & 0x07u;
    data[2] = (uint8_t)(absX & 0xFFu);
    data[3] = (uint8_t)((absX >> 8) & 0xFFu);
    data[4] = (uint8_t)(absY & 0xFFu);
    data[5] = (uint8_t)((absY >> 8) & 0xFFu);
    data[6] = (uint8_t)wheel;

    pthread_mutex_lock(&ctx->lock);
    int rc = writeFrameLocked(ctx, SD_CH9329_CMD_SEND_MOUSE_ABS, data, sizeof(data));
    pthread_mutex_unlock(&ctx->lock);
    return rc;
}

int sd_ch9329_send_mouse_rel(SDCH9329Context *ctx, uint8_t buttons,
                             int8_t dx, int8_t dy, int8_t wheel) {
    if (!ctx) return -1;
    uint8_t data[5];
    data[0] = 0x01u; // relative mode flag
    data[1] = buttons & 0x07u;
    data[2] = (uint8_t)dx;
    data[3] = (uint8_t)dy;
    data[4] = (uint8_t)wheel;

    pthread_mutex_lock(&ctx->lock);
    int rc = writeFrameLocked(ctx, SD_CH9329_CMD_SEND_MOUSE_REL, data, sizeof(data));
    pthread_mutex_unlock(&ctx->lock);
    return rc;
}

int sd_ch9329_send_keyboard(SDCH9329Context *ctx, uint8_t modifiers, const uint8_t keys6[6]) {
    if (!ctx) return -1;
    uint8_t data[8];
    data[0] = modifiers;
    data[1] = 0x00u;
    if (keys6) {
        memcpy(data + 2, keys6, 6);
    } else {
        memset(data + 2, 0, 6);
    }

    pthread_mutex_lock(&ctx->lock);
    int rc = writeFrameLocked(ctx, SD_CH9329_CMD_SEND_KEYBOARD, data, sizeof(data));
    pthread_mutex_unlock(&ctx->lock);
    return rc;
}

int sd_ch9329_release_all(SDCH9329Context *ctx) {
    if (!ctx) return -1;
    uint8_t zeros[6] = {0};
    int r1 = sd_ch9329_send_keyboard(ctx, 0, zeros);
    int r2 = sd_ch9329_send_mouse_rel(ctx, 0, 0, 0, 0);
    return (r1 == 0 && r2 == 0) ? 0 : -1;
}
