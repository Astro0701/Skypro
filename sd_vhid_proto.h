// sd_vhid_proto.h — Exact Karabiner-DriverKit-VirtualHIDDevice v9.0.0 wire ABI
// and SkyDriver <-> SkyDriverHIDBridge local Unix socket protocol.
//
// Verified against pqrs-org/Karabiner-DriverKit-VirtualHIDDevice v9.0.0:
//   client_protocol_version = 7 (uint16_t LE)
//   sizeof(virtual_hid_keyboard_parameters) = 24
//   sizeof(pointing_input) = 8
//   sizeof(keyboard_input) = 67

#ifndef SD_VHID_PROTO_H
#define SD_VHID_PROTO_H

#include <stdint.h>
#include <stddef.h>

#define SD_KARABINER_DEFAULT_SOCK \
    "/Library/Application Support/org.pqrs/tmp/rootonly/karabiner_virtual_hid_device_service.sock"

#define SD_VHID_BRIDGE_DEFAULT_SOCK "/tmp/skydriver_vhid.sock"

#define SD_KARABINER_CLIENT_PROTOCOL_VERSION ((uint16_t)7)

// pqrs::unix_domain_stream::impl::protocol::message_type
enum {
    SD_UDS_MSG_HEARTBEAT             = 0,
    SD_UDS_MSG_USER_DATA             = 1,
    SD_UDS_MSG_HEALTH_CHECK          = 2,
    SD_UDS_MSG_HEALTH_CHECK_RESPONSE = 3,
    SD_UDS_MSG_REQUEST               = 4,
    SD_UDS_MSG_RESPONSE              = 5,
};

// pqrs::karabiner::driverkit::virtual_hid_device_service::request
enum {
    SD_KARABINER_REQ_KBD_INITIALIZE           = 0,
    SD_KARABINER_REQ_KBD_TERMINATE            = 1,
    SD_KARABINER_REQ_KBD_RESET                = 2,
    SD_KARABINER_REQ_POINTING_INITIALIZE      = 3,
    SD_KARABINER_REQ_POINTING_TERMINATE       = 4,
    SD_KARABINER_REQ_POINTING_RESET           = 5,
    SD_KARABINER_REQ_POST_KEYBOARD_REPORT     = 6,
    SD_KARABINER_REQ_POST_CONSUMER_REPORT     = 7,
    SD_KARABINER_REQ_POST_APPLE_KBD_REPORT    = 8,
    SD_KARABINER_REQ_POST_APPLE_TOP_REPORT    = 9,
    SD_KARABINER_REQ_POST_GENERIC_REPORT      = 10,
    SD_KARABINER_REQ_POST_POINTING_REPORT     = 11,
};

// pqrs::karabiner::driverkit::virtual_hid_device_service::response
enum {
    SD_KARABINER_RESP_NONE                      = 0,
    SD_KARABINER_RESP_DRIVER_ACTIVATED          = 1,
    SD_KARABINER_RESP_DRIVER_CONNECTED          = 2,
    SD_KARABINER_RESP_DRIVER_VERSION_MISMATCHED = 3,
    SD_KARABINER_RESP_VIRTUAL_HID_KBD_READY     = 4,
    SD_KARABINER_RESP_VIRTUAL_HID_POINTING_READY = 5,
};

typedef struct __attribute__((packed)) {
    uint64_t vendor_id;    // default 0x16c0
    uint64_t product_id;   // default 0x27db
    uint64_t country_code; // 33 = US (0 = not_supported)
} SDKarabinerKbdParams;

typedef struct __attribute__((packed)) {
    uint32_t buttons;         // bit 0 = left, bit 1 = right, bit 2 = middle
    int8_t   x;               // relative delta [-127..127]
    int8_t   y;               // relative delta [-127..127]
    int8_t   vertical_wheel;  // relative vertical wheel
    int8_t   horizontal_wheel;// relative horizontal wheel
} SDKarabinerPointingInput;

typedef struct __attribute__((packed)) {
    uint8_t  report_id;  // always 1
    uint8_t  modifiers;  // SD_HID_MOD_*
    uint8_t  reserved;   // always 0
    uint16_t keys[32];   // USB HID Usage Page 0x07 usage IDs
} SDKarabinerKeyboardInput;

_Static_assert(sizeof(SDKarabinerKbdParams) == 24, "Karabiner kbd params must be 24 bytes");
_Static_assert(sizeof(SDKarabinerPointingInput) == 8, "Karabiner pointing_input must be 8 bytes");
_Static_assert(sizeof(SDKarabinerKeyboardInput) == 67, "Karabiner keyboard_input must be 67 bytes");

// ============================================================
// SkyDriver <-> SkyDriverHIDBridge local IPC protocol
// ============================================================
#define SD_BRIDGE_MAGIC 0x53445648u // 'SDVH'

enum {
    SD_BRIDGE_OP_STATUS   = 1,
    SD_BRIDGE_OP_POINTING = 2,
    SD_BRIDGE_OP_KEYBOARD = 3,
    SD_BRIDGE_OP_RESET    = 4,
};

typedef struct __attribute__((packed)) {
    uint32_t magic;    // SD_BRIDGE_MAGIC
    uint8_t  op;       // SD_BRIDGE_OP_*
    uint8_t  reserved[3];
    union {
        SDKarabinerPointingInput pointing;
        SDKarabinerKeyboardInput keyboard;
        uint8_t raw[68];
    } payload;
} SDBridgeRequest;

typedef struct __attribute__((packed)) {
    uint32_t magic;            // SD_BRIDGE_MAGIC
    uint8_t  ok;               // 1 if request accepted/sent
    uint8_t  connected;        // connected to Karabiner-VirtualHIDDevice-Daemon
    uint8_t  driver_activated;
    uint8_t  driver_connected;
    uint8_t  version_mismatch;
    uint8_t  kbd_ready;
    uint8_t  pointing_ready;
    uint8_t  reserved;
    int32_t  bridge_pid;
    uint64_t reports_sent;
    uint64_t reports_failed;
} SDBridgeReply;

#endif // SD_VHID_PROTO_H
