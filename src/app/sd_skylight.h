// sd_skylight.h — Thread-safe SkyLight private API loader and window capture/order wrappers

#ifndef SD_SKYLIGHT_H
#define SD_SKYLIGHT_H

#import <CoreGraphics/CoreGraphics.h>
#include <stdint.h>

int sdInitSkyLight(void);
CGImageRef sdSLSCaptureWindow(CGWindowID wid, CGRect bounds);
void sdSLSOrderWindow(uint32_t wid, int32_t mode, uint32_t relativeToWid);
int32_t sdSLSGetWindowSharingState(uint32_t wid, int32_t *outState);

#endif // SD_SKYLIGHT_H
