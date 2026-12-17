// sd_mirror.m — Behind-window mirror manager and global capture-protected window discovery

#import "sd_mirror.h"
#import "sd_skylight.h"
#import "sd_state.h"

#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <pthread.h>
#include <unistd.h>

#define SD_MAX_TRACKED_WINDOWS 32
#define SD_MAX_MIRROR_WINDOWS  64

@interface SDMirrorWindow : NSWindow
@end

@implementation SDMirrorWindow
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface SDMirrorEntry : NSObject
@property (nonatomic, assign) CGWindowID targetWid;
@property (nonatomic, retain) SDMirrorWindow *window;
@property (nonatomic, assign) CGRect lastCocoaFrame;
@property (nonatomic, assign) int lastLayer;
@property (nonatomic, assign) BOOL orderedIn;
@end

static void orderOutMirrorWindow(SDMirrorWindow *mw, BOOL destroyWin) {
    if (!mw) return;
    NSInteger wn = mw.windowNumber;
    [mw orderOut:nil];
    if (wn > 0) {
        sdSLSOrderWindow((uint32_t)wn, 0 /* kCGSOrderOut */, 0);
    }
    if (destroyWin) {
        [mw close];
    }
}

@implementation SDMirrorEntry
- (void)dealloc {
    orderOutMirrorWindow(_window, YES);
    [_window release];
    [super dealloc];
}
@end

typedef struct {
    CGWindowID targetWid;
    CGWindowID mirrorWid;
} SDWidPair;

typedef struct {
    CGWindowID wid;
    pid_t      ownerPid;
    char       ownerName[64];
    CGRect     frame;
    int        layer;
    int        zIndex;
} SDWinInfo;

typedef struct {
    CGWindowID wid;
    CGRect     lastFrame;
    uint64_t   lastMoveUsec;
} SDMotionTrack;

static NSMutableDictionary *gMirrorsByWid = nil; // Main thread only

static pthread_mutex_t gMirrorWidMapLock = PTHREAD_MUTEX_INITIALIZER;
static SDWidPair       gMirrorWidPairs[SD_MAX_MIRROR_WINDOWS];
static int             gMirrorWidPairCount = 0;

static pthread_mutex_t gTrackRectLock = PTHREAD_MUTEX_INITIALIZER;
static CGRect          gTrackedProtectedRects[SD_MAX_TRACKED_WINDOWS];
static int             gTrackedProtectedCount = 0;

static _Atomic int     gApplyInFlight = 0;

static SDMotionTrack   gMotionTracks[SD_MAX_MIRROR_WINDOWS];
static int             gMotionTrackCount = 0;

void sdMirrorInitMain(void) {
    if (!gMirrorsByWid) {
        gMirrorsByWid = [[NSMutableDictionary alloc] init];
    }
}

static void syncMirrorWidPairsOnMain(void) {
    pthread_mutex_lock(&gMirrorWidMapLock);
    gMirrorWidPairCount = 0;
    for (NSNumber *key in gMirrorsByWid) {
        if (gMirrorWidPairCount >= SD_MAX_MIRROR_WINDOWS) break;
        SDMirrorEntry *e = [gMirrorsByWid objectForKey:key];
        if (e && e.window && e.window.windowNumber > 0) {
            gMirrorWidPairs[gMirrorWidPairCount].targetWid = e.targetWid;
            gMirrorWidPairs[gMirrorWidPairCount].mirrorWid = (CGWindowID)e.window.windowNumber;
            gMirrorWidPairCount++;
        }
    }
    pthread_mutex_unlock(&gMirrorWidMapLock);
}

static CGWindowID lookupMirrorWid(CGWindowID targetWid) {
    CGWindowID res = 0;
    pthread_mutex_lock(&gMirrorWidMapLock);
    for (int i = 0; i < gMirrorWidPairCount; i++) {
        if (gMirrorWidPairs[i].targetWid == targetWid) {
            res = gMirrorWidPairs[i].mirrorWid;
            break;
        }
    }
    pthread_mutex_unlock(&gMirrorWidMapLock);
    return res;
}

static NSScreen *bestScreenForCocoaRect(NSRect cocoaRect) {
    NSScreen *best = nil;
    CGFloat bestArea = 0;
    for (NSScreen *scr in [NSScreen screens]) {
        NSRect inter = NSIntersectionRect(cocoaRect, scr.frame);
        if (NSIsEmptyRect(inter)) continue;
        CGFloat area = inter.size.width * inter.size.height;
        if (area > bestArea) {
            bestArea = area;
            best = scr;
        }
    }
    return best ? best : [NSScreen mainScreen];
}

static SDMirrorEntry *createMirrorEntry(CGWindowID targetWid, NSRect cocoaRect, int targetLayer) {
    SDMirrorWindow *w = [[SDMirrorWindow alloc] initWithContentRect:cocoaRect
                                                          styleMask:NSWindowStyleMaskBorderless
                                                            backing:NSBackingStoreBuffered
                                                              defer:NO];
    w.opaque = NO;
    w.backgroundColor = [NSColor clearColor];
    w.hasShadow = NO;
    w.level = targetLayer;
    w.ignoresMouseEvents = YES;
    w.hidesOnDeactivate = NO;
    w.canHide = NO;
    w.releasedWhenClosed = NO;
    w.acceptsMouseMovedEvents = NO;
    w.collectionBehavior = NSWindowCollectionBehaviorStationary |
                           NSWindowCollectionBehaviorIgnoresCycle |
                           NSWindowCollectionBehaviorFullScreenAuxiliary;
    w.sharingType = NSWindowSharingReadOnly;

    NSView *v = w.contentView;
    v.wantsLayer = YES;
    v.layer.opaque = YES;
    v.layer.drawsAsynchronously = YES;
    v.layer.backgroundColor = [[NSColor clearColor] CGColor];
    v.layer.contentsGravity = kCAGravityResize;
    v.layer.masksToBounds = YES;
    NSScreen *scr = bestScreenForCocoaRect(cocoaRect);
    v.layer.contentsScale = scr ? scr.backingScaleFactor : 2.0;

    SDMirrorEntry *e = [[SDMirrorEntry alloc] init];
    e.targetWid = targetWid;
    e.window = w;
    e.lastCocoaFrame = cocoaRect;
    e.lastLayer = targetLayer;
    e.orderedIn = NO;
    [w release];
    return e;
}

void sdMirrorHideAllImmediatelyOnMain(void) {
    if (!gMirrorsByWid) return;
    for (NSNumber *key in gMirrorsByWid) {
        SDMirrorEntry *e = [gMirrorsByWid objectForKey:key];
        if (e.orderedIn) {
            orderOutMirrorWindow(e.window, NO);
            e.orderedIn = NO;
        }
    }
    atomic_store(&gMirrorWindows, 0);
}

void sdMirrorClearAllOnMain(void) {
    if (!gMirrorsByWid) return;
    for (NSNumber *key in [gMirrorsByWid allKeys]) {
        SDMirrorEntry *e = [gMirrorsByWid objectForKey:key];
        orderOutMirrorWindow(e.window, YES);
        sdLog("mirror remove wid=%u", key.unsignedIntValue);
    }
    [gMirrorsByWid removeAllObjects];
    syncMirrorWidPairsOnMain();
    atomic_store(&gMirrorWindows, 0);
}

static void applySnapshotOnMain(NSArray *items) {
    sdMirrorInitMain();

    if (!atomic_load(&gMirrorEnabled) || !atomic_load(&gPrerequisitesReady)) {
        for (NSDictionary *it in items) {
            CGImageRef img = (CGImageRef)[[it objectForKey:@"img"] pointerValue];
            if (img) CGImageRelease(img);
        }
        sdMirrorClearAllOnMain();
        return;
    }

    NSMutableSet *seen = [NSMutableSet set];
    NSArray *screens = [NSScreen screens];
    CGFloat mainH = screens.count > 0 ? ((NSScreen *)screens.firstObject).frame.size.height : 967.0;
    int activeVisible = 0;
    BOOL mapChanged = NO;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    for (NSDictionary *it in items) {
        CGWindowID wid = [[it objectForKey:@"wid"] unsignedIntValue];
        CGRect cg = [[it objectForKey:@"frame"] rectValue];
        int targetLayer = [[it objectForKey:@"layer"] intValue];
        BOOL moving = [[it objectForKey:@"moving"] boolValue];
        BOOL needsReorder = [[it objectForKey:@"needsReorder"] boolValue];
        CGImageRef img = (CGImageRef)[[it objectForKey:@"img"] pointerValue];

        NSNumber *key = @(wid);
        [seen addObject:key];

        NSRect cocoa = NSMakeRect(cg.origin.x, mainH - (cg.origin.y + cg.size.height),
                                  cg.size.width, cg.size.height);

        SDMirrorEntry *e = [gMirrorsByWid objectForKey:key];
        if (moving) {
            if (img) CGImageRelease(img);
            if (e && e.orderedIn) {
                orderOutMirrorWindow(e.window, NO);
                e.orderedIn = NO;
            }
            continue;
        }

        if (!e) {
            e = createMirrorEntry(wid, cocoa, targetLayer);
            [gMirrorsByWid setObject:e forKey:key];
            [e release];
            mapChanged = YES;
            needsReorder = YES;
            sdLog("mirror add wid=%u mirrorWid=%ld layer=%d cg=(%.0f,%.0f %.0fx%.0f) img=%zux%zu",
                  (unsigned)wid, (long)e.window.windowNumber, targetLayer,
                  cg.origin.x, cg.origin.y, cg.size.width, cg.size.height,
                  img ? CGImageGetWidth(img) : 0, img ? CGImageGetHeight(img) : 0);
        }

        SDMirrorWindow *mw = e.window;
        if (e.lastLayer != targetLayer) {
            mw.level = targetLayer;
            e.lastLayer = targetLayer;
            needsReorder = YES;
        }
        if (!NSEqualRects(e.lastCocoaFrame, cocoa)) {
            [mw setFrame:cocoa display:NO];
            e.lastCocoaFrame = cocoa;
            NSScreen *scr = bestScreenForCocoaRect(cocoa);
            if (scr) mw.contentView.layer.contentsScale = scr.backingScaleFactor;
            needsReorder = YES;
        }
        if (img) {
            mw.contentView.layer.contents = (__bridge id)img;
            CGImageRelease(img);
        }

        if (!e.orderedIn || needsReorder) {
            [mw orderWindow:NSWindowBelow relativeTo:(NSInteger)wid];
            if (mw.windowNumber > 0) {
                sdSLSOrderWindow((uint32_t)mw.windowNumber, -1 /* kCGSOrderBelow */, wid);
            }
            e.orderedIn = YES;
        }
        activeVisible++;
    }

    for (NSNumber *key in [gMirrorsByWid allKeys]) {
        if (![seen containsObject:key]) {
            SDMirrorEntry *e = [gMirrorsByWid objectForKey:key];
            orderOutMirrorWindow(e.window, YES);
            [gMirrorsByWid removeObjectForKey:key];
            mapChanged = YES;
            sdLog("mirror remove wid=%u", key.unsignedIntValue);
        }
    }

    [CATransaction commit];
    if (mapChanged) syncMirrorWidPairsOnMain();
    atomic_store(&gMirrorWindows, activeVisible);
}

BOOL sdMirrorIsExcludedOwner(NSString *owner) {
    if (!owner || owner.length == 0) return YES;
    static NSSet *excluded = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        excluded = [[NSSet alloc] initWithObjects:
            @"SkyPro", @"SkyDriver", @"Window Server",
            @"Dock", @"程序坞",
            @"ControlCenter", @"控制中心",
            @"NotificationCenter", @"通知中心",
            @"SystemUIServer", @"loginwindow",
            @"Spotlight", @"聚焦",
            @"Screen Sharing", @"屏幕共享",
            @"Wallpaper", @"UniversalControl", @"AirPlayUIAgent",
            nil];
    });
    return [excluded containsObject:owner];
}

int sdMirrorIsWindowCaptureProtected(CGWindowID wid, int cgSharingState) {
    if (!CGPreflightScreenCaptureAccess()) return 0;
    if (cgSharingState != 0) return 0;
    int32_t slsState = -1;
    if (sdSLSGetWindowSharingState((uint32_t)wid, &slsState) == 0 && slsState > 0) {
        return 0;
    }
    return 1;
}

int sdMirrorPointInProtectedChrome(CGPoint pt) {
    int hit = 0;
    pthread_mutex_lock(&gTrackRectLock);
    for (int i = 0; i < gTrackedProtectedCount; i++) {
        CGRect r = gTrackedProtectedRects[i];
        CGRect outer = CGRectInset(r, -6, -6);
        if (!CGRectContainsPoint(outer, pt)) continue;
        BOOL inTitleBar = (pt.y <= r.origin.y + 44.0);
        BOOL nearEdge = (fabs(pt.x - r.origin.x) <= 8.0 ||
                         fabs(pt.x - (r.origin.x + r.size.width)) <= 8.0 ||
                         fabs(pt.y - (r.origin.y + r.size.height)) <= 8.0);
        if (inTitleBar || nearEdge) {
            hit = 1;
            break;
        }
    }
    pthread_mutex_unlock(&gTrackRectLock);
    return hit;
}

int sdMirrorTrackedProtectedCount(void) {
    pthread_mutex_lock(&gTrackRectLock);
    int c = gTrackedProtectedCount;
    pthread_mutex_unlock(&gTrackRectLock);
    return c;
}

static SDMotionTrack *findOrAddMotionTrack(CGWindowID wid, CGRect curFrame, BOOL *isNew) {
    for (int i = 0; i < gMotionTrackCount; i++) {
        if (gMotionTracks[i].wid == wid) {
            *isNew = NO;
            return &gMotionTracks[i];
        }
    }
    if (gMotionTrackCount < SD_MAX_MIRROR_WINDOWS) {
        SDMotionTrack *t = &gMotionTracks[gMotionTrackCount++];
        t->wid = wid;
        t->lastFrame = curFrame;
        t->lastMoveUsec = 0;
        *isNew = YES;
        return t;
    }
    *isNew = YES;
    return NULL;
}

static void pruneMotionTracks(const SDWinInfo *wins, int nw) {
    int out = 0;
    for (int i = 0; i < gMotionTrackCount; i++) {
        BOOL alive = NO;
        for (int j = 0; j < nw; j++) {
            if (wins[j].wid == gMotionTracks[i].wid) { alive = YES; break; }
        }
        if (alive) {
            if (out != i) gMotionTracks[out] = gMotionTracks[i];
            out++;
        }
    }
    gMotionTrackCount = out;
}

static BOOL rectRoughlyEqual(CGRect a, CGRect b) {
    return fabs(a.origin.x - b.origin.x) < 0.5 &&
           fabs(a.origin.y - b.origin.y) < 0.5 &&
           fabs(a.size.width - b.size.width) < 0.5 &&
           fabs(a.size.height - b.size.height) < 0.5;
}

static void *captureThread(void *arg) {
    (void)arg;
    // Pin to Apple Silicon E-Core (UTILITY) so 200Hz input threads on P-Cores are never preempted.
    (void)pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
    unsigned long long lastLoggedFrames = 0;
    time_t lastLogTime = 0;
    int slsNullLogged = 0;

    while (1) {
        @autoreleasepool {
            BOOL wantMirror = (atomic_load(&gMirrorEnabled) != 0 && atomic_load(&gPrerequisitesReady) != 0);
            if (!wantMirror) {
                usleep(300000);
                continue;
            }
            BOOL acquiredApplySlot = NO;
            if (wantMirror) {
                int expected = 0;
                if (!atomic_compare_exchange_strong(&gApplyInFlight, &expected, 1)) {
                    usleep(8000);
                    continue;
                }
                acquiredApplySlot = YES;
            }

            CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
            if (!list) {
                if (acquiredApplySlot) atomic_store(&gApplyInFlight, 0);
                usleep(100000);
                continue;
            }

            uint64_t now = sdNowUsec();
            SDWinInfo wins[SD_MAX_TRACKED_WINDOWS];
            int nw = 0;
            CGWindowID selfWids[SD_MAX_MIRROR_WINDOWS];
            int selfZ[SD_MAX_MIRROR_WINDOWS];
            int nSelf = 0;
            pid_t myPid = getpid();

            CFIndex n = CFArrayGetCount(list);
            for (CFIndex i = 0; i < n; i++) {
                CFDictionaryRef d = (CFDictionaryRef)CFArrayGetValueAtIndex(list, i);
                CFNumberRef pidRef = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowOwnerPID);
                if (!pidRef) continue;
                int ownerPid = 0;
                CFNumberGetValue(pidRef, kCFNumberIntType, &ownerPid);
                CFNumberRef numRef = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowNumber);
                if (!numRef) continue;
                int widInt = 0;
                CFNumberGetValue(numRef, kCFNumberIntType, &widInt);
                if (widInt == 0) continue;

                if (ownerPid == myPid) {
                    if (nSelf < SD_MAX_MIRROR_WINDOWS) {
                        selfWids[nSelf] = (CGWindowID)widInt;
                        selfZ[nSelf] = (int)i;
                        nSelf++;
                    }
                    continue;
                }
                if (nw >= SD_MAX_TRACKED_WINDOWS) continue;

                int layer = 0;
                CFNumberRef layerRef = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowLayer);
                if (layerRef) CFNumberGetValue(layerRef, kCFNumberIntType, &layer);
                if (layer < 0 || layer >= 20) continue;

                CFDictionaryRef boundsDict = (CFDictionaryRef)CFDictionaryGetValue(d, kCGWindowBounds);
                CGRect r = CGRectZero;
                if (!boundsDict || !CGRectMakeWithDictionaryRepresentation(boundsDict, &r)) continue;
                if (r.size.width < 40 || r.size.height < 40) continue;

                double alpha = 1.0;
                CFNumberRef alphaRef = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowAlpha);
                if (alphaRef) CFNumberGetValue(alphaRef, kCFNumberDoubleType, &alpha);
                if (alpha < 0.05) continue;

                NSString *ownerName = (__bridge NSString *)CFDictionaryGetValue(d, kCGWindowOwnerName);
                if (sdMirrorIsExcludedOwner(ownerName)) continue;

                int sharingState = 0;
                CFNumberRef shRef = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowSharingState);
                if (shRef) CFNumberGetValue(shRef, kCFNumberIntType, &sharingState);

                if (!sdMirrorIsWindowCaptureProtected((CGWindowID)widInt, sharingState)) {
                    continue;
                }

                wins[nw].wid = (CGWindowID)widInt;
                wins[nw].ownerPid = (pid_t)ownerPid;
                snprintf(wins[nw].ownerName, sizeof(wins[nw].ownerName), "%s",
                         ownerName ? ownerName.UTF8String : "App");
                wins[nw].frame = r;
                wins[nw].layer = layer;
                wins[nw].zIndex = (int)i;
                nw++;
            }
            CFRelease(list);

            pthread_mutex_lock(&gTrackRectLock);
            gTrackedProtectedCount = nw;
            for (int i = 0; i < nw; i++) {
                gTrackedProtectedRects[i] = wins[i].frame;
            }
            pthread_mutex_unlock(&gTrackRectLock);

            if (!atomic_load(&gMirrorEnabled) || !atomic_load(&gPrerequisitesReady) || !acquiredApplySlot) {
                if (acquiredApplySlot) atomic_store(&gApplyInFlight, 0);
                usleep(150000);
                continue;
            }

            pruneMotionTracks(wins, nw);

            BOOL anyMoving = NO;
            uint64_t lastDrag = atomic_load(&gLastChromeDragUsec);
            BOOL dragSuppressed = (atomic_load(&gActiveChromeDrag) != 0) ||
                                  (lastDrag != 0 && now >= lastDrag && (now - lastDrag) < 80000ULL);

            NSMutableArray *items = [NSMutableArray arrayWithCapacity:(NSUInteger)nw];
            for (int i = 0; i < nw; i++) {
                BOOL isNew = NO;
                SDMotionTrack *mt = findOrAddMotionTrack(wins[i].wid, wins[i].frame, &isNew);
                BOOL moving = dragSuppressed;
                if (mt) {
                    if (!isNew && !rectRoughlyEqual(mt->lastFrame, wins[i].frame)) {
                        mt->lastFrame = wins[i].frame;
                        mt->lastMoveUsec = now;
                        moving = YES;
                    } else if (mt->lastMoveUsec != 0 && now >= mt->lastMoveUsec &&
                               (now - mt->lastMoveUsec) < 80000ULL) {
                        moving = YES;
                    }
                }
                if (moving) anyMoving = YES;

                CGWindowID mwid = lookupMirrorWid(wins[i].wid);
                int mZ = -1;
                if (mwid != 0) {
                    for (int s = 0; s < nSelf; s++) {
                        if (selfWids[s] == mwid) { mZ = selfZ[s]; break; }
                    }
                }
                BOOL needsReorder = (mwid == 0) || (mZ != wins[i].zIndex + 1);

                CGImageRef img = NULL;
                if (!moving) {
                    atomic_fetch_add(&gCaptureCalls, 1);
                    img = sdSLSCaptureWindow(wins[i].wid, wins[i].frame);
                    if (!img) {
                        unsigned long long fails = atomic_fetch_add(&gCaptureFails, 1) + 1;
                        if (!slsNullLogged || (fails % 300) == 0) {
                            sdLog("SLS capture returned NULL wid=%u owner=%s fails=%llu (screenRec=%d)",
                                  (unsigned)wins[i].wid, wins[i].ownerName,
                                  fails, CGPreflightScreenCaptureAccess() ? 1 : 0);
                            slsNullLogged = 1;
                        }
                        continue;
                    }
                    slsNullLogged = 0;
                    atomic_fetch_add(&gCapturedFrames, 1);
                }

                NSDictionary *it = @{
                    @"wid": @(wins[i].wid),
                    @"frame": [NSValue valueWithRect:NSRectFromCGRect(wins[i].frame)],
                    @"layer": @(wins[i].layer),
                    @"moving": @(moving),
                    @"needsReorder": @(needsReorder),
                    @"img": [NSValue valueWithPointer:img],
                };
                [items addObject:it];
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                applySnapshotOnMain(items);
                atomic_store(&gApplyInFlight, 0);
            });

            time_t nowSec = time(NULL);
            if (nowSec != lastLogTime) {
                lastLogTime = nowSec;
                unsigned long long curFrames = atomic_load(&gCapturedFrames);
                if (curFrames != lastLoggedFrames) {
                    lastLoggedFrames = curFrames;
                    sdLog("global mirror status: wins=%d mirrors=%d frames=%llu fails=%llu",
                          nw, atomic_load(&gMirrorWindows), curFrames, atomic_load(&gCaptureFails));
                }
            }

            BOOL protectedIsFront = NO;
            pid_t fp = atomic_load(&gFrontmostPid);
            for (int i = 0; i < nw; i++) {
                if (wins[i].ownerPid == fp) { protectedIsFront = YES; break; }
            }
            useconds_t sleepUs = anyMoving ? 20000 : (nw > 0 ? (protectedIsFront ? 33000 : 200000) : 330000);
            usleep(sleepUs);
        }
    }
    return NULL;
}

void sdMirrorStartCaptureThread(void) {
    pthread_t th;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    (void)pthread_create(&th, &attr, captureThread, NULL);
    pthread_attr_destroy(&attr);
}
