// SkyDriverHIDBridge.c — Root helper daemon bridging SkyDriver.app <-> Karabiner-DriverKit-VirtualHIDDevice v9.0.0
//
// Why this bridge exists:
//   Karabiner-VirtualHIDDevice-Daemon creates its Unix socket inside a root-only directory (0700):
//     /Library/Application Support/org.pqrs/tmp/rootonly/karabiner_virtual_hid_device_service.sock
//   SkyDriver.app runs as the logged-in user (needed for Screen Recording, Accessibility, GUI, WindowServer).
//   SkyDriverHIDBridge runs as root (LaunchDaemon), keeps a persistent session + heartbeat with Karabiner,
//   and exposes a low-latency local binary socket at /tmp/skydriver_vhid.sock for SkyDriver.app.

#include "sd_vhid_proto.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static const char *gKarabinerSockPath = SD_KARABINER_DEFAULT_SOCK;
static const char *gBridgeSockPath    = SD_VHID_BRIDGE_DEFAULT_SOCK;
static const char *gLogPath           = "/tmp/skydriver_hidbridge.log";

static volatile sig_atomic_t gRunning = 1;

static pthread_mutex_t gKLock = PTHREAD_MUTEX_INITIALIZER;
static int      gKFd              = -1;
static uint64_t gNextReqId        = 1;
static uint8_t  gConnected        = 0;
static uint8_t  gDriverActivated  = 0;
static uint8_t  gDriverConnected  = 0;
static uint8_t  gVersionMismatch  = 0;
static uint8_t  gKbdReady         = 0;
static uint8_t  gPointingReady    = 0;
static uint64_t gReportsSent      = 0;
static uint64_t gReportsFailed    = 0;

static void blog(const char *fmt, ...) {
    char buf[1024];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    int n = snprintf(buf, sizeof(buf), "[%ld.%03d pid=%d] ",
                     (long)tv.tv_sec, (int)(tv.tv_usec / 1000), (int)getpid());
    va_list ap;
    va_start(ap, fmt);
    n += vsnprintf(buf + n, sizeof(buf) - (size_t)n - 2, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if ((size_t)n > sizeof(buf) - 2) n = (int)sizeof(buf) - 2;
    buf[n++] = '\n';
    buf[n] = '\0';

    int fd = open(gLogPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        (void)write(fd, buf, (size_t)n);
        close(fd);
    }
}

static uint64_t monotonicMs(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000ULL);
}

static void encodeBE32(uint8_t out[4], uint32_t v) {
    out[0] = (uint8_t)((v >> 24) & 0xFF);
    out[1] = (uint8_t)((v >> 16) & 0xFF);
    out[2] = (uint8_t)((v >> 8)  & 0xFF);
    out[3] = (uint8_t)(v & 0xFF);
}

static uint32_t decodeBE32(const uint8_t in[4]) {
    return ((uint32_t)in[0] << 24) |
           ((uint32_t)in[1] << 16) |
           ((uint32_t)in[2] << 8)  |
           (uint32_t)in[3];
}

static void encodeBE64(uint8_t out[8], uint64_t v) {
    out[0] = (uint8_t)((v >> 56) & 0xFF);
    out[1] = (uint8_t)((v >> 48) & 0xFF);
    out[2] = (uint8_t)((v >> 40) & 0xFF);
    out[3] = (uint8_t)((v >> 32) & 0xFF);
    out[4] = (uint8_t)((v >> 24) & 0xFF);
    out[5] = (uint8_t)((v >> 16) & 0xFF);
    out[6] = (uint8_t)((v >> 8)  & 0xFF);
    out[7] = (uint8_t)(v & 0xFF);
}

static uint64_t decodeBE64(const uint8_t in[8]) {
    return ((uint64_t)in[0] << 56) |
           ((uint64_t)in[1] << 48) |
           ((uint64_t)in[2] << 40) |
           ((uint64_t)in[3] << 32) |
           ((uint64_t)in[4] << 24) |
           ((uint64_t)in[5] << 16) |
           ((uint64_t)in[6] << 8)  |
           (uint64_t)in[7];
}

static int writeAll(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = write(fd, p + sent, len - sent);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) return -1;
        sent += (size_t)n;
    }
    return 0;
}

static int readExact(int fd, void *buf, size_t len) {
    uint8_t *p = (uint8_t *)buf;
    size_t got = 0;
    while (got < len) {
        ssize_t n = read(fd, p + got, len - got);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) return 0; // EOF
        got += (size_t)n;
    }
    return 1;
}

// Must be called with gKLock held
static int kSendSimpleFrameLocked(uint8_t msgType) {
    if (gKFd < 0) return -1;
    uint8_t frame[5];
    encodeBE32(frame, 1u);
    frame[4] = msgType;
    return writeAll(gKFd, frame, sizeof(frame));
}

// Must be called with gKLock held
static int kSendResponseLocked(uint64_t reqId, const uint8_t *data, size_t len) {
    if (gKFd < 0 || len > 1024) return -1;
    uint8_t frame[4 + 1 + 8 + 1024];
    uint32_t bodySize = (uint32_t)(1u + 8u + len);
    encodeBE32(frame, bodySize);
    frame[4] = SD_UDS_MSG_RESPONSE;
    encodeBE64(frame + 5, reqId);
    if (len > 0 && data) memcpy(frame + 13, data, len);
    return writeAll(gKFd, frame, 4u + bodySize);
}

// Must be called with gKLock held
static int kSendKarabinerReqLocked(uint8_t karabinerReqType, const void *payload, size_t payloadLen) {
    if (gKFd < 0 || payloadLen > 512) return -1;
    uint64_t reqId = gNextReqId++;
    uint8_t frame[4 + 1 + 8 + 2 + 1 + 512];
    uint32_t bodySize = (uint32_t)(1u + 8u + 2u + 1u + payloadLen);
    encodeBE32(frame, bodySize);
    frame[4] = SD_UDS_MSG_REQUEST;
    encodeBE64(frame + 5, reqId);
    uint16_t protoVer = SD_KARABINER_CLIENT_PROTOCOL_VERSION;
    memcpy(frame + 13, &protoVer, sizeof(protoVer)); // little-endian uint16_t = 7
    frame[15] = karabinerReqType;
    if (payloadLen > 0 && payload) {
        memcpy(frame + 16, payload, payloadLen);
    }
    return writeAll(gKFd, frame, 4u + bodySize);
}

static void kApplyStatusPairsLocked(const uint8_t *buf, size_t len) {
    if (!buf || len == 0 || (len % 2) != 0) return;
    for (size_t i = 0; i + 1 < len; i += 2) {
        uint8_t rtype = buf[i];
        uint8_t rval  = buf[i + 1] ? 1 : 0;
        switch (rtype) {
            case SD_KARABINER_RESP_DRIVER_ACTIVATED:
                if (gDriverActivated != rval) {
                    gDriverActivated = rval;
                    blog("karabiner: driver_activated=%u", rval);
                }
                break;
            case SD_KARABINER_RESP_DRIVER_CONNECTED:
                if (gDriverConnected != rval) {
                    gDriverConnected = rval;
                    blog("karabiner: driver_connected=%u", rval);
                }
                break;
            case SD_KARABINER_RESP_DRIVER_VERSION_MISMATCHED:
                if (gVersionMismatch != rval) {
                    gVersionMismatch = rval;
                    blog("karabiner: driver_version_mismatched=%u", rval);
                }
                break;
            case SD_KARABINER_RESP_VIRTUAL_HID_KBD_READY:
                if (gKbdReady != rval) {
                    gKbdReady = rval;
                    blog("karabiner: virtual_hid_keyboard_ready=%u", rval);
                }
                break;
            case SD_KARABINER_RESP_VIRTUAL_HID_POINTING_READY:
                if (gPointingReady != rval) {
                    gPointingReady = rval;
                    blog("karabiner: virtual_hid_pointing_ready=%u", rval);
                }
                break;
            default:
                break;
        }
    }
}

static void kResetStateLocked(void) {
    if (gKFd >= 0) {
        close(gKFd);
        gKFd = -1;
    }
    gConnected       = 0;
    gDriverActivated = 0;
    gDriverConnected = 0;
    gVersionMismatch = 0;
    gKbdReady        = 0;
    gPointingReady   = 0;
}

static int kConnectToKarabiner(void) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;

    struct timeval tv;
    tv.tv_sec = 5;
    tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, gKarabinerSockPath, sizeof(addr.sun_path) - 1);

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static void *karabinerClientThread(void *arg) {
    (void)arg;
    uint64_t lastConnectErrLogMs = 0;

    while (gRunning) {
        int fd = kConnectToKarabiner();
        if (fd < 0) {
            uint64_t now = monotonicMs();
            if (now - lastConnectErrLogMs >= 10000) {
                lastConnectErrLogMs = now;
                blog("waiting for Karabiner daemon (%s): %s", gKarabinerSockPath, strerror(errno));
            }
            for (int i = 0; i < 10 && gRunning; i++) usleep(100000);
            continue;
        }

        blog("connected to Karabiner daemon: %s", gKarabinerSockPath);

        pthread_mutex_lock(&gKLock);
        gKFd = fd;
        gConnected = 1;

        SDKarabinerKbdParams kparams;
        kparams.vendor_id    = 0x16c0ULL;
        kparams.product_id   = 0x27dbULL;
        kparams.country_code = 33ULL; // US

        int initOk = 1;
        if (kSendKarabinerReqLocked(SD_KARABINER_REQ_KBD_INITIALIZE, &kparams, sizeof(kparams)) != 0) {
            initOk = 0;
        }
        if (initOk && kSendKarabinerReqLocked(SD_KARABINER_REQ_POINTING_INITIALIZE, NULL, 0) != 0) {
            initOk = 0;
        }
        if (!initOk) {
            blog("failed to send initialize requests to Karabiner daemon");
            kResetStateLocked();
            pthread_mutex_unlock(&gKLock);
            usleep(500000);
            continue;
        }
        pthread_mutex_unlock(&gKLock);

        uint64_t lastHeartbeatMs = monotonicMs();

        while (gRunning) {
            struct pollfd pfd;
            pfd.fd = fd;
            pfd.events = POLLIN;
            pfd.revents = 0;

            int pr = poll(&pfd, 1, 500);
            if (pr < 0) {
                if (errno == EINTR) continue;
                break;
            }

            uint64_t now = monotonicMs();
            if (now - lastHeartbeatMs >= 5000) {
                lastHeartbeatMs = now;
                pthread_mutex_lock(&gKLock);
                int hbrc = kSendSimpleFrameLocked(SD_UDS_MSG_HEARTBEAT);
                pthread_mutex_unlock(&gKLock);
                if (hbrc != 0) {
                    blog("karabiner heartbeat send failed");
                    break;
                }
            }

            if (pr == 0) continue;
            if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) {
                blog("karabiner socket closed (revents=0x%x)", pfd.revents);
                break;
            }
            if (!(pfd.revents & POLLIN)) continue;

            uint8_t hdr[4];
            int rr = readExact(fd, hdr, sizeof(hdr));
            if (rr <= 0) {
                blog("karabiner socket EOF/read error (%d)", rr);
                break;
            }
            uint32_t bodySize = decodeBE32(hdr);
            if (bodySize == 0 || bodySize > 4096) {
                blog("karabiner invalid frame body_size=%u", bodySize);
                break;
            }

            uint8_t body[4096];
            rr = readExact(fd, body, bodySize);
            if (rr <= 0) {
                blog("karabiner frame body read failed");
                break;
            }

            uint8_t msgType = body[0];
            pthread_mutex_lock(&gKLock);
            switch (msgType) {
                case SD_UDS_MSG_HEARTBEAT:
                case SD_UDS_MSG_HEALTH_CHECK_RESPONSE:
                    break;
                case SD_UDS_MSG_HEALTH_CHECK:
                    (void)kSendSimpleFrameLocked(SD_UDS_MSG_HEALTH_CHECK_RESPONSE);
                    break;
                case SD_UDS_MSG_USER_DATA:
                    kApplyStatusPairsLocked(body + 1, bodySize - 1);
                    break;
                case SD_UDS_MSG_REQUEST:
                    if (bodySize >= 9) {
                        uint64_t rid = decodeBE64(body + 1);
                        kApplyStatusPairsLocked(body + 9, bodySize - 9);
                        (void)kSendResponseLocked(rid, NULL, 0);
                    }
                    break;
                case SD_UDS_MSG_RESPONSE:
                    if (bodySize >= 9) {
                        kApplyStatusPairsLocked(body + 9, bodySize - 9);
                    }
                    break;
                default:
                    break;
            }
            pthread_mutex_unlock(&gKLock);
        }

        pthread_mutex_lock(&gKLock);
        kResetStateLocked();
        pthread_mutex_unlock(&gKLock);
        blog("disconnected from Karabiner daemon; retrying in 1s");
        for (int i = 0; i < 10 && gRunning; i++) usleep(100000);
    }

    return NULL;
}

static void fillReplyLocked(SDBridgeReply *rep, uint8_t ok) {
    memset(rep, 0, sizeof(*rep));
    rep->magic            = SD_BRIDGE_MAGIC;
    rep->ok               = ok;
    rep->connected        = gConnected;
    rep->driver_activated = gDriverActivated;
    rep->driver_connected = gDriverConnected;
    rep->version_mismatch = gVersionMismatch;
    rep->kbd_ready        = gKbdReady;
    rep->pointing_ready   = gPointingReady;
    rep->bridge_pid       = (int32_t)getpid();
    rep->reports_sent     = gReportsSent;
    rep->reports_failed   = gReportsFailed;
}

static void handleBridgeRequest(const SDBridgeRequest *req, SDBridgeReply *rep) {
    pthread_mutex_lock(&gKLock);
    if (req->magic != SD_BRIDGE_MAGIC) {
        fillReplyLocked(rep, 0);
        pthread_mutex_unlock(&gKLock);
        return;
    }

    uint8_t ok = 0;
    switch (req->op) {
        case SD_BRIDGE_OP_STATUS:
            ok = 1;
            break;
        case SD_BRIDGE_OP_POINTING:
            if (gKFd >= 0 && gConnected && gPointingReady) {
                if (kSendKarabinerReqLocked(SD_KARABINER_REQ_POST_POINTING_REPORT,
                                            &req->payload.pointing,
                                            sizeof(SDKarabinerPointingInput)) == 0) {
                    gReportsSent++;
                    ok = 1;
                } else {
                    gReportsFailed++;
                }
            } else {
                gReportsFailed++;
            }
            break;
        case SD_BRIDGE_OP_KEYBOARD:
            if (gKFd >= 0 && gConnected && gKbdReady) {
                SDKarabinerKeyboardInput kbd = req->payload.keyboard;
                kbd.report_id = 1;
                kbd.reserved  = 0;
                if (kSendKarabinerReqLocked(SD_KARABINER_REQ_POST_KEYBOARD_REPORT,
                                            &kbd,
                                            sizeof(SDKarabinerKeyboardInput)) == 0) {
                    gReportsSent++;
                    ok = 1;
                } else {
                    gReportsFailed++;
                }
            } else {
                gReportsFailed++;
            }
            break;
        case SD_BRIDGE_OP_RESET:
            if (gKFd >= 0 && gConnected) {
                int r1 = kSendKarabinerReqLocked(SD_KARABINER_REQ_KBD_RESET, NULL, 0);
                int r2 = kSendKarabinerReqLocked(SD_KARABINER_REQ_POINTING_RESET, NULL, 0);
                ok = (r1 == 0 && r2 == 0) ? 1 : 0;
            }
            break;
        default:
            ok = 0;
            break;
    }

    fillReplyLocked(rep, ok);
    pthread_mutex_unlock(&gKLock);
}

static void handleSignal(int sig) {
    (void)sig;
    gRunning = 0;
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--karabiner-sock") == 0 && i + 1 < argc) {
            gKarabinerSockPath = argv[++i];
        } else if (strcmp(argv[i], "--bridge-sock") == 0 && i + 1 < argc) {
            gBridgeSockPath = argv[++i];
        } else if (strcmp(argv[i], "--log") == 0 && i + 1 < argc) {
            gLogPath = argv[++i];
        } else if (strcmp(argv[i], "--help") == 0 || strcmp(argv[i], "-h") == 0) {
            fprintf(stderr, "Usage: %s [--karabiner-sock PATH] [--bridge-sock PATH] [--log PATH]\n", argv[0]);
            return 0;
        }
    }

    signal(SIGPIPE, SIG_IGN);
    signal(SIGINT, handleSignal);
    signal(SIGTERM, handleSignal);

    blog("SkyDriverHIDBridge starting (euid=%d karabiner=%s bridge=%s)",
         (int)geteuid(), gKarabinerSockPath, gBridgeSockPath);

    unlink(gBridgeSockPath);
    int listenFd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (listenFd < 0) {
        blog("bridge socket() failed: %s", strerror(errno));
        return 1;
    }
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, gBridgeSockPath, sizeof(addr.sun_path) - 1);
    if (bind(listenFd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        blog("bridge bind(%s) failed: %s", gBridgeSockPath, strerror(errno));
        close(listenFd);
        return 1;
    }
    chmod(gBridgeSockPath, 0666);
    if (listen(listenFd, 16) < 0) {
        blog("bridge listen() failed: %s", strerror(errno));
        close(listenFd);
        unlink(gBridgeSockPath);
        return 1;
    }
    blog("bridge listening on %s (mode 0666)", gBridgeSockPath);

    pthread_t kth;
    if (pthread_create(&kth, NULL, karabinerClientThread, NULL) != 0) {
        blog("failed to start karabinerClientThread");
        close(listenFd);
        unlink(gBridgeSockPath);
        return 1;
    }

    enum { MAX_CLIENTS = 16 };
    int clients[MAX_CLIENTS];
    for (int i = 0; i < MAX_CLIENTS; i++) clients[i] = -1;

    while (gRunning) {
        struct pollfd pfds[1 + MAX_CLIENTS];
        int nfds = 0;
        pfds[nfds].fd = listenFd;
        pfds[nfds].events = POLLIN;
        pfds[nfds].revents = 0;
        nfds++;

        int slotMap[1 + MAX_CLIENTS];
        slotMap[0] = -1;
        for (int i = 0; i < MAX_CLIENTS; i++) {
            if (clients[i] >= 0) {
                pfds[nfds].fd = clients[i];
                pfds[nfds].events = POLLIN;
                pfds[nfds].revents = 0;
                slotMap[nfds] = i;
                nfds++;
            }
        }

        int pr = poll(pfds, (nfds_t)nfds, 500);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (pr == 0) continue;

        if (pfds[0].revents & POLLIN) {
            int cfd = accept(listenFd, NULL, NULL);
            if (cfd >= 0) {
                struct timeval tv = { 2, 0 };
                setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
                setsockopt(cfd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
                int placed = 0;
                for (int i = 0; i < MAX_CLIENTS; i++) {
                    if (clients[i] < 0) {
                        clients[i] = cfd;
                        placed = 1;
                        break;
                    }
                }
                if (!placed) close(cfd);
            }
        }

        for (int k = 1; k < nfds; k++) {
            int slot = slotMap[k];
            if (slot < 0) continue;
            if (pfds[k].revents & (POLLERR | POLLHUP | POLLNVAL)) {
                close(clients[slot]);
                clients[slot] = -1;
                continue;
            }
            if (pfds[k].revents & POLLIN) {
                SDBridgeRequest req;
                int rr = readExact(clients[slot], &req, sizeof(req));
                if (rr <= 0) {
                    close(clients[slot]);
                    clients[slot] = -1;
                    continue;
                }
                SDBridgeReply rep;
                handleBridgeRequest(&req, &rep);
                if (writeAll(clients[slot], &rep, sizeof(rep)) != 0) {
                    close(clients[slot]);
                    clients[slot] = -1;
                }
            }
        }
    }

    blog("SkyDriverHIDBridge shutting down");
    for (int i = 0; i < MAX_CLIENTS; i++) {
        if (clients[i] >= 0) close(clients[i]);
    }
    close(listenFd);
    unlink(gBridgeSockPath);
    pthread_join(kth, NULL);
    return 0;
}
