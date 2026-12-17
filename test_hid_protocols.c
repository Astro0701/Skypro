// test_hid_protocols.c — Automated unit + live loopback integration test suite
// Verifies:
//   1) macOS CGKeyCode -> USB HID Usage Page 0x07 mapping
//   2) CH9329 exact packet framing, checksums, coordinate scaling, and live PTY loopback
//   3) SkyDriverHIDBridge <-> Mock Karabiner v9.0.0 unix_domain_stream live socket loopback

#include "sd_hid_keymap.h"
#include "sd_vhid_proto.h"
#include "sd_ch9329.h"

#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

static int writeAll(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t s = 0;
    while (s < len) {
        ssize_t n = write(fd, p + s, len - s);
        if (n <= 0) { if (n < 0 && errno == EINTR) continue; return -1; }
        s += (size_t)n;
    }
    return 0;
}

static int readExact(int fd, void *buf, size_t len) {
    uint8_t *p = (uint8_t *)buf;
    size_t g = 0;
    while (g < len) {
        ssize_t n = read(fd, p + g, len - g);
        if (n <= 0) { if (n < 0 && errno == EINTR) continue; return -1; }
        g += (size_t)n;
    }
    return 0;
}

static uint32_t decBE32(const uint8_t b[4]) {
    return ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3];
}
static void encBE32(uint8_t b[4], uint32_t v) {
    b[0] = (v >> 24) & 0xFF; b[1] = (v >> 16) & 0xFF; b[2] = (v >> 8) & 0xFF; b[3] = v & 0xFF;
}
static uint64_t decBE64(const uint8_t b[8]) {
    return ((uint64_t)b[0] << 56) | ((uint64_t)b[1] << 48) | ((uint64_t)b[2] << 40) | ((uint64_t)b[3] << 32) |
           ((uint64_t)b[4] << 24) | ((uint64_t)b[5] << 16) | ((uint64_t)b[6] << 8)  | b[7];
}
static void encBE64(uint8_t b[8], uint64_t v) {
    b[0] = (v >> 56) & 0xFF; b[1] = (v >> 48) & 0xFF; b[2] = (v >> 40) & 0xFF; b[3] = (v >> 32) & 0xFF;
    b[4] = (v >> 24) & 0xFF; b[5] = (v >> 16) & 0xFF; b[6] = (v >> 8)  & 0xFF; b[7] = v & 0xFF;
}

// ---------------- Test 1: Keymap ----------------
static void test_keymap(void) {
    assert(sdCGKeyCodeToHIDUsage(0x00) == 0x04); // A
    assert(sdCGKeyCodeToHIDUsage(0x08) == 0x06); // C
    assert(sdCGKeyCodeToHIDUsage(0x04) == 0x0B); // H
    assert(sdCGKeyCodeToHIDUsage(0x09) == 0x19); // V
    assert(sdCGKeyCodeToHIDUsage(0x06) == 0x1D); // Z
    assert(sdCGKeyCodeToHIDUsage(0x12) == 0x1E); // 1
    assert(sdCGKeyCodeToHIDUsage(0x1D) == 0x27); // 0
    assert(sdCGKeyCodeToHIDUsage(0x24) == 0x28); // Return
    assert(sdCGKeyCodeToHIDUsage(0x35) == 0x29); // Esc
    assert(sdCGKeyCodeToHIDUsage(0x33) == 0x2A); // Backspace
    assert(sdCGKeyCodeToHIDUsage(0x30) == 0x2B); // Tab
    assert(sdCGKeyCodeToHIDUsage(0x31) == 0x2C); // Space
    assert(sdCGKeyCodeToHIDUsage(0x7A) == 0x3A); // F1
    assert(sdCGKeyCodeToHIDUsage(0x6F) == 0x45); // F12
    assert(sdCGKeyCodeToHIDUsage(0x7B) == 0x50); // Left
    assert(sdCGKeyCodeToHIDUsage(0x7C) == 0x4F); // Right
    assert(sdCGKeyCodeToHIDUsage(0x7D) == 0x51); // Down
    assert(sdCGKeyCodeToHIDUsage(0x7E) == 0x52); // Up
    assert(sdCGKeyCodeToModifierBit(0x37) == SD_HID_MOD_LGUI);
    assert(sdCGKeyCodeToModifierBit(0x38) == SD_HID_MOD_LSHIFT);
    assert(sdModifierMaskFromCGFlags(kCGEventFlagMaskCommand | kCGEventFlagMaskShift) ==
           (SD_HID_MOD_LGUI | SD_HID_MOD_LSHIFT));
    printf("[PASS] Test 1: macOS CGKeyCode -> USB HID keymap\n");
}

// ---------------- Test 2: CH9329 Framing + Live PTY Loopback ----------------
typedef struct {
    int masterFd;
    volatile int sawGetInfo;
    volatile int sawAbsMouse;
    volatile int sawRelMouse;
    volatile int sawKeyboard;
    volatile int stop;
} MockCH9329State;

static void *mockCH9329Thread(void *arg) {
    MockCH9329State *st = (MockCH9329State *)arg;
    uint8_t rx[256];
    size_t got = 0;
    while (!st->stop) {
        struct pollfd pfd = { st->masterFd, POLLIN, 0 };
        if (poll(&pfd, 1, 50) <= 0) continue;
        ssize_t n = read(st->masterFd, rx + got, sizeof(rx) - got);
        if (n <= 0) continue;
        got += (size_t)n;
        // Parse frames
        size_t pos = 0;
        while (pos + 6 <= got) {
            if (rx[pos] != 0x57 || rx[pos + 1] != 0xAB) { pos++; continue; }
            uint8_t cmd = rx[pos + 3];
            uint8_t dlen = rx[pos + 4];
            size_t flen = 5u + dlen + 1u;
            if (pos + flen > got) break;
            uint32_t sum = 0;
            for (size_t i = pos; i < pos + flen - 1; i++) sum += rx[i];
            assert((uint8_t)(sum & 0xFF) == rx[pos + flen - 1]);

            if (cmd == SD_CH9329_CMD_GET_INFO && dlen == 0) {
                st->sawGetInfo = 1;
                uint8_t infoData[8] = { 0x30, 0x01, 0x02, 0, 0, 0, 0, 0 };
                uint8_t resp[32];
                size_t rlen = sd_ch9329_build_frame(0x81, infoData, 8, resp, sizeof(resp));
                (void)writeAll(st->masterFd, resp, rlen);
            } else if (cmd == SD_CH9329_CMD_SEND_MOUSE_ABS && dlen == 7) {
                const uint8_t *d = rx + pos + 5;
                assert(d[0] == 0x02);
                assert(d[1] == SD_CH9329_BTN_LEFT);
                uint16_t ax = (uint16_t)d[2] | ((uint16_t)d[3] << 8);
                uint16_t ay = (uint16_t)d[4] | ((uint16_t)d[5] << 8);
                assert(ax == 2048 && ay == 1024);
                assert((int8_t)d[6] == 0);
                st->sawAbsMouse = 1;
            } else if (cmd == SD_CH9329_CMD_SEND_MOUSE_REL && dlen == 5) {
                const uint8_t *d = rx + pos + 5;
                assert(d[0] == 0x01);
                assert((int8_t)d[2] == 10);
                assert((int8_t)d[3] == -10);
                assert((int8_t)d[4] == -2);
                st->sawRelMouse = 1;
            } else if (cmd == SD_CH9329_CMD_SEND_KEYBOARD && dlen == 8) {
                const uint8_t *d = rx + pos + 5;
                assert(d[0] == SD_HID_MOD_LGUI);
                assert(d[1] == 0x00);
                assert(d[2] == 0x0B); // 'h'
                assert(d[3] == 0x00);
                st->sawKeyboard = 1;
            }
            pos += flen;
        }
        if (pos > 0) {
            memmove(rx, rx + pos, got - pos);
            got -= pos;
        }
    }
    return NULL;
}

static void test_ch9329(void) {
    // 1) Pure frame & checksum test
    uint8_t kdata[8] = { 0, 0, 0x0B, 0, 0, 0, 0, 0 };
    uint8_t frame[32];
    size_t flen = sd_ch9329_build_frame(SD_CH9329_CMD_SEND_KEYBOARD, kdata, 8, frame, sizeof(frame));
    assert(flen == 14);
    assert(frame[0] == 0x57 && frame[1] == 0xAB && frame[2] == 0x00 && frame[3] == 0x02 && frame[4] == 0x08);
    uint8_t expectedSum = (uint8_t)((0x57 + 0xAB + 0x00 + 0x02 + 0x08 + 0x0B) & 0xFF);
    assert(frame[13] == expectedSum);

    // 2) Coordinate scaling test
    uint16_t ax = 0, ay = 0;
    sd_ch9329_screen_to_abs(0, 0, 1728, 1117, &ax, &ay);
    assert(ax == 0 && ay == 0);
    sd_ch9329_screen_to_abs(864, 558.5, 1728, 1117, &ax, &ay);
    assert(ax == 2048 && ay == 2048);
    sd_ch9329_screen_to_abs(2000, 2000, 1728, 1117, &ax, &ay);
    assert(ax == 4095 && ay == 4095);

    // 3) Live PTY loopback test
    int mfd = -1, sfd = -1;
    char slaveName[128] = {0};
    assert(openpty(&mfd, &sfd, slaveName, NULL, NULL) == 0);
    close(sfd); // sd_ch9329_open will open slaveName itself

    MockCH9329State st;
    memset(&st, 0, sizeof(st));
    st.masterFd = mfd;
    pthread_t th;
    assert(pthread_create(&th, NULL, mockCH9329Thread, &st) == 0);

    SDCH9329Context ctx;
    sd_ch9329_init(&ctx);
    assert(sd_ch9329_open(&ctx, slaveName, 9600) == 0);

    uint8_t ver = 0, usb = 0, led = 0;
    assert(sd_ch9329_get_info(&ctx, 500, &ver, &usb, &led) == 0);
    assert(ver == 0x30 && usb == 0x01 && led == 0x02);

    assert(sd_ch9329_send_mouse_abs(&ctx, SD_CH9329_BTN_LEFT, 2048, 1024, 0) == 0);
    assert(sd_ch9329_send_mouse_rel(&ctx, 0, 10, -10, -2) == 0);
    uint8_t keys6[6] = { 0x0B, 0, 0, 0, 0, 0 };
    assert(sd_ch9329_send_keyboard(&ctx, SD_HID_MOD_LGUI, keys6) == 0);

    for (int i = 0; i < 40 && !(st.sawAbsMouse && st.sawRelMouse && st.sawKeyboard); i++) {
        usleep(10000);
    }
    assert(st.sawGetInfo && st.sawAbsMouse && st.sawRelMouse && st.sawKeyboard);

    st.stop = 1;
    pthread_join(th, NULL);
    sd_ch9329_destroy(&ctx);
    close(mfd);
    printf("[PASS] Test 2: CH9329 framing, checksum, scaling, and live PTY loopback\n");
}

// ---------------- Test 3: SkyDriverHIDBridge <-> Mock Karabiner v9 Server ----------------
typedef struct {
    int listenFd;
    volatile int sawKbdInit;
    volatile int sawPtrInit;
    volatile int sawStatusAck;
    volatile int sawPointingReport;
    volatile int sawKeyboardReport;
    volatile int stop;
} MockKarabinerState;

static void *mockKarabinerServerThread(void *arg) {
    MockKarabinerState *st = (MockKarabinerState *)arg;
    struct pollfd lpfd = { st->listenFd, POLLIN, 0 };
    if (poll(&lpfd, 1, 3000) <= 0) return NULL;
    int cfd = accept(st->listenFd, NULL, NULL);
    if (cfd < 0) return NULL;

    // Immediately push server request status (activated=1, connected=1, kbd_ready=1, pointing_ready=1)
    uint8_t statusPairs[8] = {
        SD_KARABINER_RESP_DRIVER_ACTIVATED, 1,
        SD_KARABINER_RESP_DRIVER_CONNECTED, 1,
        SD_KARABINER_RESP_VIRTUAL_HID_KBD_READY, 1,
        SD_KARABINER_RESP_VIRTUAL_HID_POINTING_READY, 1,
    };
    uint8_t pushFrame[4 + 1 + 8 + 8];
    encBE32(pushFrame, 1 + 8 + 8);
    pushFrame[4] = SD_UDS_MSG_REQUEST;
    encBE64(pushFrame + 5, 999ULL);
    memcpy(pushFrame + 13, statusPairs, 8);
    (void)writeAll(cfd, pushFrame, sizeof(pushFrame));

    while (!st->stop) {
        struct pollfd pfd = { cfd, POLLIN, 0 };
        if (poll(&pfd, 1, 50) <= 0) continue;
        uint8_t hdr[4];
        if (readExact(cfd, hdr, 4) != 0) break;
        uint32_t bsz = decBE32(hdr);
        assert(bsz >= 1 && bsz <= 2048);
        uint8_t body[2048];
        if (readExact(cfd, body, bsz) != 0) break;

        uint8_t mtype = body[0];
        if (mtype == SD_UDS_MSG_RESPONSE) {
            uint64_t rid = decBE64(body + 1);
            if (rid == 999ULL) st->sawStatusAck = 1;
        } else if (mtype == SD_UDS_MSG_REQUEST) {
            assert(bsz >= 12);
            uint64_t rid = decBE64(body + 1);
            uint16_t pver = 0;
            memcpy(&pver, body + 9, 2);
            assert(pver == SD_KARABINER_CLIENT_PROTOCOL_VERSION);
            uint8_t reqType = body[11];
            const uint8_t *payload = body + 12;
            size_t plen = bsz - 12;

            if (reqType == SD_KARABINER_REQ_KBD_INITIALIZE) {
                assert(plen == sizeof(SDKarabinerKbdParams));
                SDKarabinerKbdParams kp;
                memcpy(&kp, payload, sizeof(kp));
                assert(kp.vendor_id == 0x16c0ULL && kp.product_id == 0x27dbULL && kp.country_code == 33ULL);
                st->sawKbdInit = 1;
            } else if (reqType == SD_KARABINER_REQ_POINTING_INITIALIZE) {
                assert(plen == 0);
                st->sawPtrInit = 1;
            } else if (reqType == SD_KARABINER_REQ_POST_POINTING_REPORT) {
                assert(plen == sizeof(SDKarabinerPointingInput));
                SDKarabinerPointingInput pi;
                memcpy(&pi, payload, sizeof(pi));
                assert(pi.buttons == 1 && pi.x == 15 && pi.y == -20 && pi.vertical_wheel == 3 && pi.horizontal_wheel == 0);
                st->sawPointingReport = 1;
            } else if (reqType == SD_KARABINER_REQ_POST_KEYBOARD_REPORT) {
                assert(plen == sizeof(SDKarabinerKeyboardInput));
                SDKarabinerKeyboardInput ki;
                memcpy(&ki, payload, sizeof(ki));
                assert(ki.report_id == 1 && ki.modifiers == SD_HID_MOD_LGUI && ki.reserved == 0 && ki.keys[0] == 0x06);
                st->sawKeyboardReport = 1;
            }

            // Send empty response frame acknowledging client request
            uint8_t ack[13];
            encBE32(ack, 9);
            ack[4] = SD_UDS_MSG_RESPONSE;
            encBE64(ack + 5, rid);
            (void)writeAll(cfd, ack, sizeof(ack));
        }
    }
    close(cfd);
    return NULL;
}

static void test_karabiner_bridge_loopback(const char *bridgeBin) {
    char ksock[100], bsock[100], blog[100];
    snprintf(ksock, sizeof(ksock), "/tmp/sd_mock_karabiner_%d.sock", (int)getpid());
    snprintf(bsock, sizeof(bsock), "/tmp/sd_mock_bridge_%d.sock", (int)getpid());
    snprintf(blog,  sizeof(blog),  "/tmp/sd_mock_bridge_%d.log", (int)getpid());
    unlink(ksock);
    unlink(bsock);
    unlink(blog);

    int lfd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(lfd >= 0);
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, ksock, sizeof(addr.sun_path) - 1);
    assert(bind(lfd, (struct sockaddr *)&addr, sizeof(addr)) == 0);
    assert(listen(lfd, 4) == 0);

    MockKarabinerState mst;
    memset(&mst, 0, sizeof(mst));
    mst.listenFd = lfd;
    pthread_t sth;
    assert(pthread_create(&sth, NULL, mockKarabinerServerThread, &mst) == 0);

    pid_t cpid = fork();
    assert(cpid >= 0);
    if (cpid == 0) {
        execl(bridgeBin, bridgeBin,
              "--karabiner-sock", ksock,
              "--bridge-sock", bsock,
              "--log", blog,
              (char *)NULL);
        _exit(127);
    }

    // Connect to SkyDriverHIDBridge once ready
    int bfd = -1;
    for (int i = 0; i < 40; i++) {
        bfd = socket(AF_UNIX, SOCK_STREAM, 0);
        struct sockaddr_un baddr;
        memset(&baddr, 0, sizeof(baddr));
        baddr.sun_family = AF_UNIX;
        strncpy(baddr.sun_path, bsock, sizeof(baddr.sun_path) - 1);
        if (connect(bfd, (struct sockaddr *)&baddr, sizeof(baddr)) == 0) break;
        close(bfd);
        bfd = -1;
        usleep(50000);
    }
    assert(bfd >= 0);

    // Wait for status to reflect kbd_ready && pointing_ready
    SDBridgeReply rep;
    memset(&rep, 0, sizeof(rep));
    for (int i = 0; i < 40; i++) {
        SDBridgeRequest req;
        memset(&req, 0, sizeof(req));
        req.magic = SD_BRIDGE_MAGIC;
        req.op = SD_BRIDGE_OP_STATUS;
        assert(writeAll(bfd, &req, sizeof(req)) == 0);
        assert(readExact(bfd, &rep, sizeof(rep)) == 0);
        if (rep.connected && rep.kbd_ready && rep.pointing_ready) break;
        usleep(50000);
    }
    assert(rep.ok == 1 && rep.connected == 1 && rep.driver_activated == 1 &&
           rep.driver_connected == 1 && rep.kbd_ready == 1 && rep.pointing_ready == 1);

    // Send pointing report
    SDBridgeRequest preq;
    memset(&preq, 0, sizeof(preq));
    preq.magic = SD_BRIDGE_MAGIC;
    preq.op = SD_BRIDGE_OP_POINTING;
    preq.payload.pointing.buttons = 1;
    preq.payload.pointing.x = 15;
    preq.payload.pointing.y = -20;
    preq.payload.pointing.vertical_wheel = 3;
    assert(writeAll(bfd, &preq, sizeof(preq)) == 0);
    assert(readExact(bfd, &rep, sizeof(rep)) == 0);
    assert(rep.ok == 1);

    // Send keyboard report (Cmd+C)
    SDBridgeRequest kreq;
    memset(&kreq, 0, sizeof(kreq));
    kreq.magic = SD_BRIDGE_MAGIC;
    kreq.op = SD_BRIDGE_OP_KEYBOARD;
    kreq.payload.keyboard.report_id = 1;
    kreq.payload.keyboard.modifiers = SD_HID_MOD_LGUI;
    kreq.payload.keyboard.keys[0] = 0x06; // C
    assert(writeAll(bfd, &kreq, sizeof(kreq)) == 0);
    assert(readExact(bfd, &rep, sizeof(rep)) == 0);
    assert(rep.ok == 1 && rep.reports_sent >= 2);

    for (int i = 0; i < 40 && !(mst.sawPointingReport && mst.sawKeyboardReport && mst.sawStatusAck); i++) {
        usleep(10000);
    }
    assert(mst.sawKbdInit && mst.sawPtrInit && mst.sawStatusAck && mst.sawPointingReport && mst.sawKeyboardReport);

    close(bfd);
    kill(cpid, SIGTERM);
    int wstatus = 0;
    waitpid(cpid, &wstatus, 0);
    mst.stop = 1;
    pthread_join(sth, NULL);
    close(lfd);
    unlink(ksock);
    unlink(bsock);
    unlink(blog);
    printf("[PASS] Test 3: SkyDriverHIDBridge <-> Mock Karabiner v9.0.0 live socket loopback\n");
}

int main(int argc, char **argv) {
    const char *bridgeBin = (argc > 1) ? argv[1] : "./SkyDriverHIDBridge";
    test_keymap();
    test_ch9329();
    test_karabiner_bridge_loopback(bridgeBin);
    printf("ALL HID PROTOCOL & LOOPBACK TESTS PASSED!\n");
    return 0;
}
