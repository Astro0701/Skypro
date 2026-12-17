// sd_mirror.h — Behind-window mirror manager and E-Core adaptive capture loop

#ifndef SD_MIRROR_H
#define SD_MIRROR_H

#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>

void sdMirrorInitMain(void);
void sdMirrorHideAllImmediatelyOnMain(void);
void sdMirrorClearAllOnMain(void);
void sdMirrorStartCaptureThread(void);
void sdMirrorWakeCaptureThread(void);

BOOL sdMirrorIsExcludedOwner(NSString *owner);
int  sdMirrorIsWindowCaptureProtected(CGWindowID wid, int cgSharingState);
int  sdMirrorPointInProtectedChrome(CGPoint pt);
int  sdMirrorTrackedProtectedCount(void);

#endif // SD_MIRROR_H
