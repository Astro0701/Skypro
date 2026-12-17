// sd_event_tap.h — P-Core Mach RT CGEventTap engine (Kernel Virtual HID only)

#ifndef SD_EVENT_TAP_H
#define SD_EVENT_TAP_H

#import <Foundation/Foundation.h>

void sdEventTapStartThread(void);
void sdSetInputMode(int newMode);
void sdSyncPrerequisitesState(BOOL allReady);
void sdSyncTapEnableForMode(int mode);
BOOL sdEventTapSetMoveTunnelEnabled(BOOL enabled);
void sdEventTapHealthCheck(void);

#endif // SD_EVENT_TAP_H
