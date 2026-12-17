// sd_ch9329.h — CH9329 UART-to-USB-HID hardware keyboard/mouse controller
// Supports Mode 2B: intercept synthetic CGEvent -> drop -> send physical USB HID via CH9329.
//
// Wire framing (Protocol Mode 0, 9600 or 115200 8N1):
//   [0x57] [0xAB] [0x00] [CMD] [LEN] [DATA...] [SUM]
//   SUM = (0x57 + 0xAB + 0x00 + CMD + LEN + sum(DATA)) & 0xFF

#ifndef SD_CH9329_H
#define SD_CH9329_H

#include <stdint.h>
#include <stddef.h>
#include <pthread.h>

#define SD_CH9329_HEAD1 0x57u
#define SD_CH9329_HEAD2 0xABu
#define SD_CH9329_ADDR  0x00u

#define SD_CH9329_CMD_GET_INFO       0x01u
#define SD_CH9329_CMD_SEND_KEYBOARD  0x02u
#define SD_CH9329_CMD_SEND_MOUSE_ABS 0x04u
#define SD_CH9329_CMD_SEND_MOUSE_REL 0x05u

#define SD_CH9329_BTN_LEFT   (1u << 0)
#define SD_CH9329_BTN_RIGHT  (1u << 1)
#define SD_CH9329_BTN_MIDDLE (1u << 2)

typedef struct {
    pthread_mutex_t lock;
    int      fd;
    int      connected;
    int      baud;
    char     portPath[256];
    uint8_t  chipVersion;
    uint8_t  usbConnected;
    uint8_t  ledFlags;
    uint64_t packetsSent;
    uint64_t packetsFailed;
    char     lastError[160];
} SDCH9329Context;

void   sd_ch9329_init(SDCH9329Context *ctx);
void   sd_ch9329_destroy(SDCH9329Context *ctx);

// Scan /dev/cu.* for likely USB-UART serial adapters. Returns count placed in outPaths.
int    sd_ch9329_list_ports(char outPaths[][256], int maxPorts);

// Open serial port (or PTY path for testing). Returns 0 on success, -1 on failure.
int    sd_ch9329_open(SDCH9329Context *ctx, const char *portPath, int baud);
void   sd_ch9329_close(SDCH9329Context *ctx);
int    sd_ch9329_is_connected(SDCH9329Context *ctx);

// Build a CH9329 command frame into outBuf (must be >= dataLen + 6). Returns frame length.
size_t sd_ch9329_build_frame(uint8_t cmd, const uint8_t *data, uint8_t dataLen,
                             uint8_t *outBuf, size_t outCap);

// Convert screen coordinates (0..screenW, 0..screenH) to CH9329 12-bit absolute (0..4095).
void   sd_ch9329_screen_to_abs(double x, double y, double screenW, double screenH,
                               uint16_t *outX, uint16_t *outY);

// Probe chip with CMD 0x01 (GET_INFO). Returns 0 if valid reply received within timeoutMs.
int    sd_ch9329_get_info(SDCH9329Context *ctx, int timeoutMs,
                          uint8_t *outVersion, uint8_t *outUsbConnected, uint8_t *outLedFlags);

// Send CMD 0x04 absolute mouse packet (x,y in 0..4095, wheel in -127..127).
int    sd_ch9329_send_mouse_abs(SDCH9329Context *ctx, uint8_t buttons,
                                uint16_t absX, uint16_t absY, int8_t wheel);

// Send CMD 0x05 relative mouse packet (dx,dy,wheel in -127..127).
int    sd_ch9329_send_mouse_rel(SDCH9329Context *ctx, uint8_t buttons,
                                int8_t dx, int8_t dy, int8_t wheel);

// Send CMD 0x02 standard 8-byte USB HID keyboard report.
int    sd_ch9329_send_keyboard(SDCH9329Context *ctx, uint8_t modifiers, const uint8_t keys6[6]);

// Release all pressed keys and mouse buttons.
int    sd_ch9329_release_all(SDCH9329Context *ctx);

#endif // SD_CH9329_H
