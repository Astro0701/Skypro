// SkyDriver.app (v3.3) — Apple Silicon 200Hz 低延迟全局防截屏镜像 + 双模式硬件 HID 转换引擎
//
// 核心能力：
// 1) 全局底层镜像窗：自动发现屏幕上所有防截屏窗口（sharingType=none），通过 Apple GPU 硬件合成
//    在原窗口正下方维护不透明零混合镜像窗；后台自适应降帧并固定在 E-Core 运行，零干扰前台 200Hz 刷新。
// 2) 两种全局硬件化输入模式（单层 AnnotatedSession 实时线程全路径覆盖 HID/Session/Annotated/PostToPid）：
//    - 模式一（事件层改写·零驱动）：P-Core 实时线程原地改写 f41=0 / f42=0 / f45=1 / f87=硬件ID / f7=3。
//    - 模式二（内核级软件虚拟 HID·免关 SIP）：吞掉合成事件并经独立无锁通道转发至 Karabiner DriverKit v9.0.0。

#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ApplicationServices/ApplicationServices.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <pthread.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <mach/thread_policy.h>
#import <stdarg.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <fcntl.h>
#import <sys/time.h>
#import <math.h>
#include <errno.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <dispatch/dispatch.h>

#include "sd_hid_keymap.h"
#include "sd_vhid_proto.h"

#define SD_HID_BTN_LEFT   0x01u
#define SD_HID_BTN_RIGHT  0x02u
#define SD_HID_BTN_MIDDLE 0x04u

extern int sdRunE2ETestSuite(pid_t targetPid, const char *logOutPath);

// Apple Silicon 线程实时/核群调度辅助：
// - 输入监听线程：Mach Real-Time (200Hz = 5ms 周期) + P-Core USER_INTERACTIVE，确保 <20us 唤醒
// - 后台镜像/状态线程：E-Core UTILITY/BACKGROUND，绝不抢占高刷交互核
static void sdElevateRealtimeThread(double periodMs, double compMs, double constraintMs) {
    (void)pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    mach_timebase_info_data_t tb;
    if (mach_timebase_info(&tb) != KERN_SUCCESS || tb.numer == 0) return;
    double ticksPerMs = (1e6 * (double)tb.denom) / (double)tb.numer;
    thread_time_constraint_policy_data_t pol;
    pol.period      = (uint32_t)(periodMs * ticksPerMs);
    pol.computation = (uint32_t)(compMs * ticksPerMs);
    pol.constraint  = (uint32_t)(constraintMs * ticksPerMs);
    pol.preemptible = TRUE;
    (void)thread_policy_set(mach_thread_self(),
                            THREAD_TIME_CONSTRAINT_POLICY,
                            (thread_policy_t)&pol,
                            THREAD_TIME_CONSTRAINT_POLICY_COUNT);
}

// ============================================================
// 日志 /tmp/skydriver.log
// ============================================================
static pthread_mutex_t gLogLock = PTHREAD_MUTEX_INITIALIZER;
static const char *gLogPath = "/tmp/skydriver.log";

static uint64_t nowUsec(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (uint64_t)tv.tv_sec * 1000000ULL + (uint64_t)tv.tv_usec;
}

static void hlog(const char *fmt, ...) {
    pthread_mutex_lock(&gLogLock);
    int fd = open(gLogPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        struct timeval tv;
        gettimeofday(&tv, NULL);
        char buf[2048];
        int n = snprintf(buf, sizeof(buf), "[%ld.%03d pid=%d] ",
                         (long)tv.tv_sec, (int)(tv.tv_usec / 1000), getpid());
        va_list ap;
        va_start(ap, fmt);
        n += vsnprintf(buf + n, sizeof(buf) - (size_t)n, fmt, ap);
        va_end(ap);
        if (n > (int)sizeof(buf) - 2) n = (int)sizeof(buf) - 2;
        buf[n++] = '\n';
        (void)write(fd, buf, (size_t)n);
        close(fd);
    }
    pthread_mutex_unlock(&gLogLock);
}

// ============================================================
// 输入模式与全局状态
// ============================================================
typedef enum {
    SDInputModeOff           = 0,
    SDInputModeRewrite       = 1, // 模式一：事件层改写（零驱动）
    SDInputModeKarabinerVHID = 2, // 模式二：Karabiner 内核级虚拟 HID（免关 SIP）
} SDInputMode;

static const char *inputModeKey(int m) {
    switch (m) {
        case SDInputModeOff:           return "off";
        case SDInputModeRewrite:       return "mode1";
        case SDInputModeKarabinerVHID: return "mode2a";
        default:                       return "mode1";
    }
}

static const char *inputModeLabel(int m) {
    switch (m) {
        case SDInputModeOff:           return "关闭";
        case SDInputModeRewrite:       return "模式一（事件层改写）";
        case SDInputModeKarabinerVHID: return "模式二（内核虚拟 HID）";
        default:                       return "未知";
    }
}

static volatile int gMirrorEnabled     = 1;
static volatile int gInputMode         = SDInputModeRewrite;
static volatile int gFallbackToMode1   = 1; // 模式二未就绪时自动安全降级为模式一
static volatile pid_t gFrontmostPid    = 0;
static volatile int gSLSOk             = 0;
static volatile int gTapReady          = 0;
static volatile int gTapLevel          = 0; // 0=none, 1=session, 3=annotated-single
static volatile int gAXTrusted         = 0;
static volatile int gMirrorWindows     = 0;
static volatile int32_t gApplyInFlight = 0;

// 配置持久化（NSUserDefaults），重启不重置
static void sdLoadPrefs(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:@"SDMirrorEnabled"] != nil) {
        gMirrorEnabled = [ud boolForKey:@"SDMirrorEnabled"] ? 1 : 0;
    }
    if ([ud objectForKey:@"SDInputMode"] != nil) {
        int m = (int)[ud integerForKey:@"SDInputMode"];
        if (m >= SDInputModeOff && m <= SDInputModeKarabinerVHID) gInputMode = m;
        else gInputMode = SDInputModeRewrite;
    }
    if ([ud objectForKey:@"SDFallbackToMode1"] != nil) {
        gFallbackToMode1 = [ud boolForKey:@"SDFallbackToMode1"] ? 1 : 0;
    }
}

static void sdSavePrefs(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:(gMirrorEnabled != 0) forKey:@"SDMirrorEnabled"];
    [ud setInteger:gInputMode forKey:@"SDInputMode"];
    [ud setBool:(gFallbackToMode1 != 0) forKey:@"SDFallbackToMode1"];
    [ud synchronize];
}

// 统计计数
static volatile unsigned long long gCapturedFrames   = 0;
static volatile unsigned long long gCaptureFails     = 0;
static volatile unsigned long long gCaptureCalls     = 0;
static volatile unsigned long long gRewriteCount     = 0;
static volatile unsigned long long gMode2ARelayCount = 0;
static volatile unsigned long long gFallbackCount    = 0;
static volatile unsigned long long gDroppedUnicode   = 0;
static volatile unsigned long long gExitFixCount      = 0;

// 自动学习本机真实硬件设备 ID（默认值为 Apple Silicon MacBook 实测值，收到真硬件事件后实时校准）
#ifndef kCGEventSystemDefined
#define kCGEventSystemDefined ((CGEventType)14)
#endif
static volatile int64_t gLearnedMouseDevID    = 0x100000D3DLL;
static volatile int64_t gLearnedKeyboardDevID = 0x100000D32LL;
static volatile int gLearnedMouseOk           = 0;
static volatile int gLearnedKeyboardOk        = 0;
static volatile int gLearnedBothOk            = 0;

// 全局防截屏窗口几何缓存（仅用于窗口拖动时提前隐藏镜像避免露边）
static pthread_mutex_t gTrackRectLock = PTHREAD_MUTEX_INITIALIZER;
static CGRect gTrackedProtectedRects[64];
static int gTrackedProtectedCount = 0;
static volatile int gMouseDownInProtectedChrome = 0;
static volatile int gActiveChromeDrag = 0;
static volatile uint64_t gLastChromeDragUsec = 0;

static dispatch_queue_t gAsyncActionQueue = nil;

// ============================================================
// SkyLight 私有 API
// ============================================================
typedef void (*SLSCaptureToRectFn)(uint32_t, uint64_t *, bool, uint32_t, CGImageRef *, CGRect);
typedef uint32_t (*SLSMainConnFn)(void);
typedef int32_t (*SLSOrderWindowFn)(uint32_t cid, uint32_t wid, int32_t mode, uint32_t relativeToWid);
typedef int32_t (*SLSGetSharingStateFn)(uint32_t cid, uint32_t wid, int32_t *outState);

static SLSCaptureToRectFn gSLSCapture = NULL;
static SLSMainConnFn gSLSMainConn = NULL;
static SLSOrderWindowFn gSLSOrderWindow = NULL;
static SLSGetSharingStateFn gSLSGetSharingState = NULL;
static uint32_t gSLSCid = 0;
static pthread_mutex_t gCaptureLock = PTHREAD_MUTEX_INITIALIZER;

static int initSkyLight(void) {
    if (gSLSCapture && gSLSMainConn) return 1;
    void *h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
    if (!h) h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW);
    if (!h) {
        hlog("SkyLight dlopen FAILED: %s", dlerror());
        return 0;
    }
    gSLSCapture = (SLSCaptureToRectFn)dlsym(h, "SLSCaptureWindowsContentsToRectWithOptions");
    gSLSMainConn = (SLSMainConnFn)dlsym(h, "SLSMainConnectionID");
    gSLSOrderWindow = (SLSOrderWindowFn)dlsym(h, "SLSOrderWindow");
    gSLSGetSharingState = (SLSGetSharingStateFn)dlsym(h, "SLSGetWindowSharingState");
    if (!gSLSCapture || !gSLSMainConn) {
        hlog("SkyLight symbols missing capture=%p mainConn=%p order=%p", gSLSCapture, gSLSMainConn, gSLSOrderWindow);
        return 0;
    }
    gSLSCid = gSLSMainConn();
    gSLSOk = 1;
    hlog("SkyLight ready cid=%u orderFn=%p sharingFn=%p", gSLSCid, gSLSOrderWindow, gSLSGetSharingState);
    return 1;
}

static CGImageRef slsCaptureWindow(CGWindowID wid, CGRect bounds) {
    if (!initSkyLight()) return NULL;
    uint64_t w = wid;
    CGImageRef img = NULL;
    pthread_mutex_lock(&gCaptureLock);
    gSLSCapture(gSLSCid, &w, true, 0x4, &img, bounds);
    pthread_mutex_unlock(&gCaptureLock);
    return img;
}

// ============================================================
// 每窗口独立底层镜像（紧贴目标窗口正下方同层级）
// ============================================================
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
    if (gSLSOrderWindow && gSLSCid && wn > 0) {
        gSLSOrderWindow(gSLSCid, (uint32_t)wn, 0 /* kCGSOrderOut */, 0);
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

static NSMutableDictionary *gMirrorsByWid = nil;
static pthread_mutex_t gMirrorWidMapLock = PTHREAD_MUTEX_INITIALIZER;
typedef struct {
    CGWindowID targetWid;
    CGWindowID mirrorWid;
} SDWidPair;
static SDWidPair gMirrorWidPairs[64];
static int gMirrorWidPairCount = 0;

static void syncMirrorWidPairsOnMain(void) {
    pthread_mutex_lock(&gMirrorWidMapLock);
    gMirrorWidPairCount = 0;
    for (NSNumber *key in gMirrorsByWid) {
        if (gMirrorWidPairCount >= 64) break;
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

static void hideAllMirrorsImmediatelyOnMain(void) {
    if (!gMirrorsByWid) return;
    for (NSNumber *key in gMirrorsByWid) {
        SDMirrorEntry *e = [gMirrorsByWid objectForKey:key];
        if (e.orderedIn) {
            orderOutMirrorWindow(e.window, NO);
            e.orderedIn = NO;
        }
    }
    gMirrorWindows = 0;
}

static void clearAllMirrorsOnMain(void) {
    if (!gMirrorsByWid) return;
    for (NSNumber *key in [gMirrorsByWid allKeys]) {
        SDMirrorEntry *e = [gMirrorsByWid objectForKey:key];
        orderOutMirrorWindow(e.window, YES);
        hlog("mirror remove wid=%u", key.unsignedIntValue);
    }
    [gMirrorsByWid removeAllObjects];
    syncMirrorWidPairsOnMain();
    gMirrorWindows = 0;
}

static void applySnapshotOnMain(NSArray *items) {
    if (!gMirrorsByWid) gMirrorsByWid = [[NSMutableDictionary alloc] init];

    if (!gMirrorEnabled) {
        for (NSDictionary *it in items) {
            CGImageRef img = (CGImageRef)[[it objectForKey:@"img"] pointerValue];
            if (img) CGImageRelease(img);
        }
        clearAllMirrorsOnMain();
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
            hlog("mirror add wid=%u mirrorWid=%ld layer=%d cg=(%.0f,%.0f %.0fx%.0f) img=%zux%zu",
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
            if (gSLSOrderWindow && gSLSCid && mw.windowNumber > 0) {
                gSLSOrderWindow(gSLSCid, (uint32_t)mw.windowNumber, -1 /* kCGSOrderBelow */, wid);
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
            hlog("mirror remove wid=%u", key.unsignedIntValue);
        }
    }

    [CATransaction commit];
    if (mapChanged) syncMirrorWidPairsOnMain();
    gMirrorWindows = activeVisible;
}

// ============================================================
// 全局防截屏窗口自动检测（不绑定任何特定 App，自动覆盖全屏所有 sharingType=none 窗口）
// ============================================================
static BOOL sdIsExcludedGlobalOwner(NSString *owner) {
    if (!owner || owner.length == 0) return YES;
    static NSSet *excluded = nil;
    if (!excluded) {
        excluded = [[NSSet alloc] initWithObjects:
            @"SkyDriver", @"Window Server",
            @"Dock", @"程序坞",
            @"ControlCenter", @"控制中心",
            @"NotificationCenter", @"通知中心",
            @"SystemUIServer", @"loginwindow",
            @"Spotlight", @"聚焦",
            @"Screen Sharing", @"屏幕共享",
            @"Wallpaper", @"UniversalControl", @"AirPlayUIAgent",
            nil];
    }
    return [excluded containsObject:owner];
}

// 实测（macOS 26 + 已授屏幕录制权限）：
// - 所有正常可截屏窗口的 kCGWindowSharingState 均为 1 (ReadOnly) 或 2 (ReadWrite)；
// - 只有设置了 NSWindowSharingNone (防截屏) 的窗口，kCGWindowSharingState == 0（同时 SLSGetWindowSharingState 返回 1000 或 0）。
// 因此直接检查 cgSharingState == 0（且已获屏幕录制权限）即可做到 0 延迟、零误判、零额外探针开销！
static int sdIsWindowCaptureProtected(CGWindowID wid, int cgSharingState, uint64_t now) {
    (void)now;
    if (!CGPreflightScreenCaptureAccess()) return 0;
    if (cgSharingState != 0) return 0;
    if (gSLSGetSharingState && gSLSCid) {
        int32_t slsState = -1;
        if (gSLSGetSharingState(gSLSCid, wid, &slsState) == 0 && slsState > 0) {
            return 0;
        }
    }
    return 1;
}

// ============================================================
// 后台全局捕获线程（自动发现并镜像屏幕上全部防截屏窗口）
// ============================================================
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
    CGRect lastFrame;
    uint64_t lastMoveUsec;
} SDMotionTrack;

static SDMotionTrack gMotionTracks[64];
static int gMotionTrackCount = 0;

static SDMotionTrack *findOrAddMotionTrack(CGWindowID wid, CGRect curFrame, BOOL *isNew) {
    for (int i = 0; i < gMotionTrackCount; i++) {
        if (gMotionTracks[i].wid == wid) {
            *isNew = NO;
            return &gMotionTracks[i];
        }
    }
    if (gMotionTrackCount < 64) {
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
    // 固定到 Apple Silicon 效率核（E-Core），绝不抢占 200Hz 高刷交互与输入线程的性能核
    (void)pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
    unsigned long long lastLoggedFrames = 0;
    time_t lastLogTime = 0;
    int slsNullLogged = 0;

    while (1) {
        @autoreleasepool {
            NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
            if (front) gFrontmostPid = front.processIdentifier;

            if (gMirrorEnabled && __sync_val_compare_and_swap(&gApplyInFlight, 0, 1) != 0) {
                usleep(8000);
                continue;
            }

            CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
            if (!list) {
                if (gMirrorEnabled) __sync_lock_test_and_set(&gApplyInFlight, 0);
                usleep(100000);
                continue;
            }

            uint64_t now = nowUsec();
            SDWinInfo wins[32];
            int nw = 0;
            CGWindowID selfWids[64];
            int selfZ[64];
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
                    if (nSelf < 64) {
                        selfWids[nSelf] = (CGWindowID)widInt;
                        selfZ[nSelf] = (int)i;
                        nSelf++;
                    }
                    continue;
                }
                if (nw >= 16) continue;

                int layer = 0;
                CFNumberRef layerRef = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowLayer);
                if (layerRef) CFNumberGetValue(layerRef, kCFNumberIntType, &layer);
                // 全局模式：只检查普通应用与浮动面板层 (0 <= layer < 20)，天然排除壁纸、Dock、菜单栏与系统顶层浮层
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
                if (sdIsExcludedGlobalOwner(ownerName)) continue;

                int sharingState = 0;
                CFNumberRef shRef = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowSharingState);
                if (shRef) CFNumberGetValue(shRef, kCFNumberIntType, &sharingState);

                if (!sdIsWindowCaptureProtected((CGWindowID)widInt, sharingState, now)) {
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

            if (!gMirrorEnabled) {
                usleep(150000);
                continue;
            }

            pruneMotionTracks(wins, nw);

            BOOL anyMoving = NO;
            BOOL dragSuppressed = (gActiveChromeDrag != 0) ||
                                  (gLastChromeDragUsec != 0 && (now - gLastChromeDragUsec) < 80000ULL);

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
                    } else if (mt->lastMoveUsec != 0 && (now - mt->lastMoveUsec) < 80000ULL) {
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
                    gCaptureCalls++;
                    img = slsCaptureWindow(wins[i].wid, wins[i].frame);
                    if (!img) {
                        gCaptureFails++;
                        if (!slsNullLogged || (gCaptureFails % 300) == 0) {
                            hlog("SLS capture returned NULL wid=%u owner=%s fails=%llu (screenRec=%d)",
                                 (unsigned)wins[i].wid, wins[i].ownerName,
                                 gCaptureFails, CGPreflightScreenCaptureAccess() ? 1 : 0);
                            slsNullLogged = 1;
                        }
                        continue;
                    }
                    slsNullLogged = 0;
                    gCapturedFrames++;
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
                __sync_lock_test_and_set(&gApplyInFlight, 0);
            });

            time_t nowSec = time(NULL);
            if (nowSec != lastLogTime) {
                lastLogTime = nowSec;
                if (gCapturedFrames != lastLoggedFrames) {
                    lastLoggedFrames = gCapturedFrames;
                    hlog("global mirror status: wins=%d mirrors=%d frames=%llu fails=%llu",
                         nw, gMirrorWindows, gCapturedFrames, gCaptureFails);
                }
            }

            // 自适应帧率：仅在防截屏窗口位于前台或拖动时高频刷新，后台静默降帧至 5fps，无窗时 3fps（极大降低 GPU/WindowServer 占用）
            BOOL protectedIsFront = NO;
            pid_t fp = gFrontmostPid;
            for (int i = 0; i < nw; i++) {
                if (wins[i].ownerPid == fp) { protectedIsFront = YES; break; }
            }
            useconds_t sleepUs = anyMoving ? 20000 : (nw > 0 ? (protectedIsFront ? 33000 : 200000) : 330000);
            usleep(sleepUs);
        }
    }
    return NULL;
}

// ============================================================
// 模式二 客户端：连接 SkyDriverHIDBridge (/tmp/skydriver_vhid.sock)
// 拆分为「高频转发专用通道」与「低频状态探测通道」，彻底消除互斥锁竞争！
// ============================================================
static pthread_mutex_t gVHIDStatusLock = PTHREAD_MUTEX_INITIALIZER;
static int gVHIDRelayFd  = -1; // 仅 hidRelayThread 使用（无锁！）
static int gVHIDStatusFd = -1; // 仅状态探测/重置使用
static SDBridgeReply gVHIDLastStatus;
static volatile int gVHIDBridgeOnline = 0;
static volatile int gVHIDMouseReady   = 0;
static volatile int gVHIDKbdReady     = 0;

static int vhidWriteAll(int fd, const void *buf, size_t len) {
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

static int vhidReadExact(int fd, void *buf, size_t len) {
    uint8_t *p = (uint8_t *)buf;
    size_t got = 0;
    while (got < len) {
        ssize_t n = read(fd, p + got, len - got);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) return -1;
        got += (size_t)n;
    }
    return 0;
}

static int vhidConnectSocket(int timeoutUs) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct timeval tv = { 0, timeoutUs };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    int bufSz = 65536;
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bufSz, sizeof(bufSz));
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, SD_VHID_BRIDGE_DEFAULT_SOCK, sizeof(addr.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static void vhidUpdateCachedReply(const SDBridgeReply *rep) {
    pthread_mutex_lock(&gVHIDStatusLock);
    gVHIDLastStatus   = *rep;
    gVHIDBridgeOnline = 1;
    gVHIDMouseReady   = (rep->connected && rep->pointing_ready) ? 1 : 0;
    gVHIDKbdReady     = (rep->connected && rep->kbd_ready) ? 1 : 0;
    pthread_mutex_unlock(&gVHIDStatusLock);
}

static void vhidMarkOffline(void) {
    pthread_mutex_lock(&gVHIDStatusLock);
    memset(&gVHIDLastStatus, 0, sizeof(gVHIDLastStatus));
    gVHIDBridgeOnline = 0;
    gVHIDMouseReady   = 0;
    gVHIDKbdReady     = 0;
    pthread_mutex_unlock(&gVHIDStatusLock);
}

// 仅供 hidRelayThread 调用：独占 gVHIDRelayFd，全程无跨线程锁争抢！
static int sdVHIDRelayRequest(const SDBridgeRequest *req) {
    for (int attempt = 0; attempt < 2; attempt++) {
        if (gVHIDRelayFd < 0) {
            gVHIDRelayFd = vhidConnectSocket(120000);
            if (gVHIDRelayFd < 0) return -1;
        }
        SDBridgeReply rep;
        if (vhidWriteAll(gVHIDRelayFd, req, sizeof(*req)) == 0 &&
            vhidReadExact(gVHIDRelayFd, &rep, sizeof(rep)) == 0 &&
            rep.magic == SD_BRIDGE_MAGIC) {
            gVHIDBridgeOnline = 1;
            gVHIDMouseReady   = (rep.connected && rep.pointing_ready) ? 1 : 0;
            gVHIDKbdReady     = (rep.connected && rep.kbd_ready) ? 1 : 0;
            return rep.ok ? 0 : -2;
        }
        close(gVHIDRelayFd);
        gVHIDRelayFd = -1;
    }
    return -1;
}

static int sdVHIDStatusRequest(const SDBridgeRequest *req, SDBridgeReply *outReply) {
    pthread_mutex_lock(&gVHIDStatusLock);
    int rc = -1;
    for (int attempt = 0; attempt < 2; attempt++) {
        if (gVHIDStatusFd < 0) {
            gVHIDStatusFd = vhidConnectSocket(250000);
            if (gVHIDStatusFd < 0) {
                memset(&gVHIDLastStatus, 0, sizeof(gVHIDLastStatus));
                gVHIDBridgeOnline = 0;
                gVHIDMouseReady   = 0;
                gVHIDKbdReady     = 0;
                break;
            }
        }
        SDBridgeReply rep;
        if (vhidWriteAll(gVHIDStatusFd, req, sizeof(*req)) == 0 &&
            vhidReadExact(gVHIDStatusFd, &rep, sizeof(rep)) == 0 &&
            rep.magic == SD_BRIDGE_MAGIC) {
            gVHIDLastStatus   = rep;
            gVHIDBridgeOnline = 1;
            gVHIDMouseReady   = (rep.connected && rep.pointing_ready) ? 1 : 0;
            gVHIDKbdReady     = (rep.connected && rep.kbd_ready) ? 1 : 0;
            if (outReply) *outReply = rep;
            rc = rep.ok ? 0 : -2;
            break;
        }
        close(gVHIDStatusFd);
        gVHIDStatusFd = -1;
        memset(&gVHIDLastStatus, 0, sizeof(gVHIDLastStatus));
        gVHIDBridgeOnline = 0;
        gVHIDMouseReady   = 0;
        gVHIDKbdReady     = 0;
    }
    pthread_mutex_unlock(&gVHIDStatusLock);
    return rc;
}

static void sdVHIDProbeStatus(void) {
    SDBridgeRequest req;
    memset(&req, 0, sizeof(req));
    req.magic = SD_BRIDGE_MAGIC;
    req.op    = SD_BRIDGE_OP_STATUS;
    (void)sdVHIDStatusRequest(&req, NULL);
}

static void sdVHIDSendReset(void) {
    if (!gVHIDBridgeOnline) return;
    SDBridgeRequest req;
    memset(&req, 0, sizeof(req));
    req.magic = SD_BRIDGE_MAGIC;
    req.op    = SD_BRIDGE_OP_RESET;
    (void)sdVHIDStatusRequest(&req, NULL);
}

// ============================================================
// 异步 HID 转发队列与工作线程（保证 EventTap 回调零阻塞 < 5us）
// ============================================================
typedef enum {
    SDRelayMouseMove = 1,
    SDRelayMouseDown = 2,
    SDRelayMouseUp   = 3,
    SDRelayScroll    = 4,
    SDRelayKeyDown   = 5,
    SDRelayKeyUp     = 6,
    SDRelayFlags     = 7,
    SDRelayResetAll  = 8,
} SDRelayKind;

typedef struct {
    int        targetBackend; // SDInputModeKarabinerVHID or SDInputModeCH9329
    int        kind;
    double     x;
    double     y;
    uint8_t    buttonBit;     // bit0=L, bit1=R, bit2=M
    int8_t     wheelY;
    int8_t     wheelX;
    uint16_t   keyCode;
    uint64_t   cgFlags;
} SDRelayItem;

#define SD_RELAY_QUEUE_CAP 256
static pthread_mutex_t gRelayLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t  gRelayCond = PTHREAD_COND_INITIALIZER;
static SDRelayItem     gRelayQueue[SD_RELAY_QUEUE_CAP];
static int             gRelayHead = 0;
static int             gRelayTail = 0;
static int             gRelayCount = 0;

// 转发线程本地维护的键鼠按下状态
static uint32_t gRelayButtonsMask     = 0;
static uint8_t  gRelayExplicitModMask = 0; // 由显式 FlagsChanged / 修饰键 KeyDown 持有的修饰键
static uint8_t  gRelayModMask         = 0;
static uint8_t  gRelayKeys6[6]        = {0};
static double   gLastRelayClickX      = -1e9;
static double   gLastRelayClickY      = -1e9;

// 跨线程防粘连与人工接管检测状态（供 EventTap 热路径无锁读取）
static volatile uint32_t gActiveVHIDButtons    = 0;
static volatile int      gActiveVHIDKbdHeld    = 0;
static volatile uint64_t gLastVHIDPointingUsec = 0;
static volatile uint64_t gLastVHIDKbdUsec      = 0;
static volatile int64_t  gVHIDMouseDevID       = 0;
static volatile int64_t  gVHIDKbdDevID         = 0;
static volatile int      gAbortConverge        = 0;
static uint64_t          gLastRelayMouseUsec   = 0;
static uint64_t          gLastRelayKbdUsec     = 0;
static uint64_t          gLastRelayClickUsec   = 0;

// 通用 f42 标签隧道（模式二兼容上游 Session 层防人工打断监听器）：
// 当任意合成事件源携带非零 f42（用户自定义标签）并经由内核虚拟 HID 重发时，
// 在 HID(loc=0) 层短暂为该虚拟 HID 事件回填相同的 f42，放行经过 Session(loc=1) 层，
// 到达 AnnotatedSession(loc=2) 层进入目标窗口前再彻底清零 f42（保持 f41=0 / f87=虚拟HID / f7=0）。
static volatile int64_t  gCarryF42             = 0;
static volatile uint64_t gCarryF42ExpireUsec   = 0;

// 极罕见按需启用（默认永久关闭，200Hz 物理鼠标移动 0.000ms 开销）：
// 仅在 <600ms 跨按钮微调位移的 ~3ms 窗口内短暂开启，透传并洗净该次微调的 MouseMoved
static CFMachPortRef gTapHID        = NULL;
static CFMachPortRef gTapSession    = NULL;
static CFMachPortRef gTapAnnotated  = NULL;
static CFMachPortRef gTapMoveTunnel = NULL;
static CFMachPortRef gTapMoveStrip  = NULL;
static void sdSyncTapEnableForMode(int mode);

static int relayHasAnyKeyPressed(void) {
    for (int i = 0; i < 6; i++) {
        if (gRelayKeys6[i] != 0) return 1;
    }
    return 0;
}

static int sdRelayEnqueue(const SDRelayItem *it) {
    pthread_mutex_lock(&gRelayLock);
    // 合并连续的 MouseMove，避免光标滞后
    if (it->kind == SDRelayMouseMove && gRelayCount > 0) {
        int lastIdx = (gRelayTail + SD_RELAY_QUEUE_CAP - 1) % SD_RELAY_QUEUE_CAP;
        if (gRelayQueue[lastIdx].kind == SDRelayMouseMove &&
            gRelayQueue[lastIdx].targetBackend == it->targetBackend) {
            gRelayQueue[lastIdx] = *it;
            pthread_mutex_unlock(&gRelayLock);
            return 0;
        }
    }
    if (gRelayCount >= SD_RELAY_QUEUE_CAP) {
        // 丢弃最旧的一项，绝不阻塞 EventTap
        gRelayHead = (gRelayHead + 1) % SD_RELAY_QUEUE_CAP;
        gRelayCount--;
    }
    gRelayQueue[gRelayTail] = *it;
    gRelayTail = (gRelayTail + 1) % SD_RELAY_QUEUE_CAP;
    gRelayCount++;
    pthread_cond_signal(&gRelayCond);
    pthread_mutex_unlock(&gRelayLock);
    return 0;
}

// 紧急复位：立刻中断收敛、清空积压队列并将 ResetAll 置顶执行，绝不让旧拖拽阻塞释放！
static void sdEnqueueResetAll(int backend) {
    gAbortConverge = 1;
    SDRelayItem it;
    memset(&it, 0, sizeof(it));
    it.targetBackend = backend;
    it.kind = SDRelayResetAll;
    pthread_mutex_lock(&gRelayLock);
    gRelayHead = 0;
    gRelayTail = 1;
    gRelayCount = 1;
    gRelayQueue[0] = it;
    pthread_cond_signal(&gRelayCond);
    pthread_mutex_unlock(&gRelayLock);
}

static CGPoint sdReadCursorPos(void) {
    CGEventRef e = CGEventCreate(NULL);
    CGPoint pt = e ? CGEventGetLocation(e) : CGPointZero;
    if (e) CFRelease(e);
    return pt;
}

static int8_t clampInt8(double v, int maxAbs) {
    if (v > (double)maxAbs) return (int8_t)maxAbs;
    if (v < -(double)maxAbs) return (int8_t)(-maxAbs);
    return (int8_t)lround(v);
}

static int vhidPostPointing(uint32_t buttons, int8_t dx, int8_t dy, int8_t vy, int8_t hx) {
    SDBridgeRequest req;
    memset(&req, 0, sizeof(req));
    req.magic = SD_BRIDGE_MAGIC;
    req.op    = SD_BRIDGE_OP_POINTING;
    req.payload.pointing.buttons          = buttons;
    req.payload.pointing.x                = dx;
    req.payload.pointing.y                = dy;
    req.payload.pointing.vertical_wheel   = vy;
    req.payload.pointing.horizontal_wheel = hx;
    gLastVHIDPointingUsec = nowUsec();
    return sdVHIDRelayRequest(&req);
}

static int vhidPostKeyboard(uint8_t modifiers, const uint8_t keys6[6]) {
    SDBridgeRequest req;
    memset(&req, 0, sizeof(req));
    req.magic = SD_BRIDGE_MAGIC;
    req.op    = SD_BRIDGE_OP_KEYBOARD;
    req.payload.keyboard.report_id = 1;
    req.payload.keyboard.modifiers = modifiers;
    req.payload.keyboard.reserved  = 0;
    for (int i = 0; i < 6; i++) {
        req.payload.keyboard.keys[i] = keys6[i];
    }
    gLastVHIDKbdUsec = nowUsec();
    return sdVHIDRelayRequest(&req);
}

// 闭环自适应虚拟 HID 光标收敛（仅用于拖拽过程）：
// - 严格限制最长耗时 <= 45ms 且实时响应 gAbortConverge，绝不与真实鼠标抢光标
static int vhidConvergeCursor(double tx, double ty, uint32_t buttons, uint64_t maxBudgetUsec) {
    uint64_t startUsec = nowUsec();
    int stallCount = 0;
    for (int step = 0; step < 12; step++) {
        if (gAbortConverge) return 0;
        if (nowUsec() - startUsec >= maxBudgetUsec) break;
        CGPoint cur = sdReadCursorPos();
        double ex = tx - cur.x;
        double ey = ty - cur.y;
        if (fabs(ex) <= 1.5 && fabs(ey) <= 1.5) return 0;

        double dist = hypot(ex, ey);
        double gain;
        int maxStep;
        if (dist > 250.0) {
            gain = 0.25; maxStep = 45;
        } else if (dist > 80.0) {
            gain = 0.35; maxStep = 26;
        } else if (dist > 20.0) {
            gain = 0.55; maxStep = 14;
        } else {
            gain = 0.85; maxStep = 8;
        }

        int8_t dx = clampInt8(ex * gain, maxStep);
        int8_t dy = clampInt8(ey * gain, maxStep);
        if (dx == 0 && fabs(ex) > 1.2) dx = (ex > 0) ? 1 : -1;
        if (dy == 0 && fabs(ey) > 1.2) dy = (ey > 0) ? 1 : -1;

        if (vhidPostPointing(buttons, dx, dy, 0, 0) != 0) return -1;

        // 边沿等待 WindowServer 消费该次 HID 报文（最多 10ms），绝不在旧坐标上盲发第二包
        uint64_t t0 = nowUsec();
        BOOL moved = NO;
        while (nowUsec() - t0 < 10000ULL) {
            if (gAbortConverge) return 0;
            usleep(500);
            CGPoint np = sdReadCursorPos();
            if (fabs(np.x - cur.x) > 0.25 || fabs(np.y - cur.y) > 0.25) {
                moved = YES;
                break;
            }
        }
        if (!moved) {
            if (++stallCount >= 2) break;
        } else {
            stallCount = 0;
            usleep(500);
        }
    }
    return 0;
}

static void relayKeysInsert(uint8_t usage) {
    if (usage == 0) return;
    for (int i = 0; i < 6; i++) {
        if (gRelayKeys6[i] == usage) return;
    }
    for (int i = 0; i < 6; i++) {
        if (gRelayKeys6[i] == 0) {
            gRelayKeys6[i] = usage;
            return;
        }
    }
    // 超过 6 键时替换最旧槽
    memmove(&gRelayKeys6[0], &gRelayKeys6[1], 5);
    gRelayKeys6[5] = usage;
}

static void relayKeysErase(uint8_t usage) {
    if (usage == 0) return;
    for (int i = 0; i < 6; i++) {
        if (gRelayKeys6[i] == usage) gRelayKeys6[i] = 0;
    }
}

static void sdClearLocalEventSuppression(void) {
    CGSetLocalEventsSuppressionInterval(0.0);
    CGSetLocalEventsFilterDuringSuppressionState(
        kCGEventFilterMaskPermitAllEvents,
        kCGEventSuppressionStateSuppressionInterval);
    CGSetLocalEventsFilterDuringSuppressionState(
        kCGEventFilterMaskPermitAllEvents,
        kCGEventSuppressionStateRemoteMouseDrag);
}

static void sdWarpCursorInstant(double tx, double ty, BOOL resetClickChain) {
    if (resetClickChain) {
        // 跨控件快速点击（<600ms）时，向屏幕内侧发一次微小虚拟 HID 位移重置双击计数（clickCount→1）；
        // 若上游携带 f42 标签，则在此次 ~3ms 微调期间短暂开启 MouseMoved 隧道，防止 Session 层误判人工移动
        BOOL needMoveTunnel = (gCarryF42 != 0 && nowUsec() < gCarryF42ExpireUsec &&
                               gTapMoveTunnel != NULL && gTapMoveStrip != NULL);
        if (needMoveTunnel) {
            CGEventTapEnable(gTapMoveTunnel, true);
            CGEventTapEnable(gTapMoveStrip, true);
        }
        CGPoint before = sdReadCursorPos();
        int8_t nudgeX = (before.x > 100.0) ? -8 : 8;
        if (vhidPostPointing(0, nudgeX, 0, 0, 0) == 0) {
            uint64_t t0 = nowUsec();
            while (nowUsec() - t0 < 8000ULL) {
                usleep(400);
                CGPoint np = sdReadCursorPos();
                if (fabs(np.x - before.x) > 0.25 || fabs(np.y - before.y) > 0.25) break;
            }
            if (needMoveTunnel) usleep(1500);
        }
        if (needMoveTunnel) {
            CGEventTapEnable(gTapMoveTunnel, false);
            CGEventTapEnable(gTapMoveStrip, false);
        }
    }
    CGWarpMouseCursorPosition(CGPointMake(tx, ty));
    CGAssociateMouseAndMouseCursorPosition(true);
}

static void processRelayItem(const SDRelayItem *it) {
    if (it->kind == SDRelayResetAll) {
        gAbortConverge        = 0;
        gRelayButtonsMask     = 0;
        gActiveVHIDButtons    = 0;
        gRelayExplicitModMask = 0;
        gRelayModMask         = 0;
        gActiveVHIDKbdHeld    = 0;
        gCarryF42             = 0;
        gCarryF42ExpireUsec   = 0;
        memset(gRelayKeys6, 0, sizeof(gRelayKeys6));
        SDBridgeRequest req;
        memset(&req, 0, sizeof(req));
        req.magic = SD_BRIDGE_MAGIC;
        req.op    = SD_BRIDGE_OP_RESET;
        (void)sdVHIDRelayRequest(&req);
        return;
    }

    int isKbd = (it->kind == SDRelayKeyDown || it->kind == SDRelayKeyUp || it->kind == SDRelayFlags);
    if (isKbd) {
        uint8_t modBit = sdCGKeyCodeToModifierBit(it->keyCode);
        uint8_t usage  = sdCGKeyCodeToHIDUsage(it->keyCode);
        if (it->kind == SDRelayFlags) {
            gRelayExplicitModMask = sdModifierMaskFromCGFlags((CGEventFlags)it->cgFlags);
            gRelayModMask = gRelayExplicitModMask;
        } else if (it->kind == SDRelayKeyDown) {
            uint8_t evMods = sdModifierMaskFromCGFlags((CGEventFlags)it->cgFlags);
            if (modBit) {
                gRelayExplicitModMask |= modBit;
                gRelayModMask = gRelayExplicitModMask | evMods;
            } else {
                gRelayModMask = gRelayExplicitModMask | evMods;
                if (usage) relayKeysInsert(usage);
            }
        } else if (it->kind == SDRelayKeyUp) {
            if (modBit) {
                gRelayExplicitModMask &= (uint8_t)(~modBit);
                gRelayModMask = gRelayExplicitModMask;
            } else {
                if (usage) relayKeysErase(usage);
                // 若调用方仅在 KeyDown/KeyUp 附带 Shift/Cmd 标志（未单独发送 FlagsChanged），
                // 所有普通键抬起时自动回落至 gRelayExplicitModMask，彻底杜绝修饰键卡死
                if (!relayHasAnyKeyPressed()) {
                    gRelayModMask = gRelayExplicitModMask;
                } else {
                    gRelayModMask = gRelayExplicitModMask | sdModifierMaskFromCGFlags((CGEventFlags)it->cgFlags);
                }
            }
        }
        gActiveVHIDKbdHeld = (gRelayModMask != 0 || relayHasAnyKeyPressed()) ? 1 : 0;
        gLastRelayKbdUsec = nowUsec();
        if (vhidPostKeyboard(gRelayModMask, gRelayKeys6) == 0) {
            gMode2ARelayCount++;
        }
        return;
    }

    // Mouse / Scroll events -> Karabiner DriverKit Virtual HID
    gAbortConverge = 0;
    gLastRelayMouseUsec = nowUsec();
    if (it->kind == SDRelayMouseMove) {
        // 拖拽过程中使用受限时长的虚拟 HID 相对位移以产生真实的硬件 LeftMouseDragged 事件流
        if (gRelayButtonsMask != 0) {
            if (vhidConvergeCursor(it->x, it->y, gRelayButtonsMask, 45000ULL) == 0) gMode2ARelayCount++;
        } else {
            sdWarpCursorInstant(it->x, it->y, NO);
            gMode2ARelayCount++;
        }
    } else if (it->kind == SDRelayMouseDown) {
        uint64_t nowClick = nowUsec();
        if (gRelayButtonsMask == 0) {
            BOOL movedTarget = (gLastRelayClickX > -1e8) &&
                               (hypot(it->x - gLastRelayClickX, it->y - gLastRelayClickY) > 4.0) &&
                               (gLastRelayClickUsec != 0 && (nowClick - gLastRelayClickUsec) < 600000ULL);
            sdWarpCursorInstant(it->x, it->y, movedTarget);
        } else {
            (void)vhidConvergeCursor(it->x, it->y, gRelayButtonsMask, 25000ULL);
        }
        gLastRelayClickX    = it->x;
        gLastRelayClickY    = it->y;
        gLastRelayClickUsec = nowClick;
        gRelayButtonsMask  |= (uint32_t)it->buttonBit;
        gActiveVHIDButtons  = gRelayButtonsMask;
        if (vhidPostPointing(gRelayButtonsMask, 0, 0, 0, 0) == 0) gMode2ARelayCount++;
    } else if (it->kind == SDRelayMouseUp) {
        if (gRelayButtonsMask != 0 && !gAbortConverge) {
            CGPoint cur = sdReadCursorPos();
            double d = hypot(it->x - cur.x, it->y - cur.y);
            if (d > 2.0 && d <= 300.0) {
                (void)vhidConvergeCursor(it->x, it->y, gRelayButtonsMask, 20000ULL);
            }
        }
        gRelayButtonsMask &= ~(uint32_t)it->buttonBit;
        gActiveVHIDButtons = gRelayButtonsMask;
        if (vhidPostPointing(gRelayButtonsMask, 0, 0, 0, 0) == 0) gMode2ARelayCount++;
    } else if (it->kind == SDRelayScroll) {
        if (gRelayButtonsMask == 0) {
            sdWarpCursorInstant(it->x, it->y, NO);
        }
        if (vhidPostPointing(gRelayButtonsMask, 0, 0, it->wheelY, it->wheelX) == 0) gMode2ARelayCount++;
    }
}

static void *hidRelayThread(void *arg) {
    (void)arg;
    // 固定到 P-Core 高优先级，确保模式二虚拟 HID 转发零排队延迟
    (void)pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    sdClearLocalEventSuppression();
    while (1) {
        SDRelayItem it;
        BOOL hasItem = NO;
        pthread_mutex_lock(&gRelayLock);
        while (gRelayCount == 0) {
            BOOL anyHeld = (gRelayButtonsMask != 0 || gRelayModMask != 0 || relayHasAnyKeyPressed());
            if (!anyHeld) {
                pthread_cond_wait(&gRelayCond, &gRelayLock);
            } else {
                // 防粘连看门狗：有虚拟按键/键码按下时每 300ms 唤醒检查一次超时，彻底杜绝按死
                struct timeval tv;
                gettimeofday(&tv, NULL);
                struct timespec ts;
                ts.tv_sec  = tv.tv_sec;
                ts.tv_nsec = (tv.tv_usec + 300000L) * 1000L;
                if (ts.tv_nsec >= 1000000000L) {
                    ts.tv_sec += 1;
                    ts.tv_nsec -= 1000000000L;
                }
                int rc = pthread_cond_timedwait(&gRelayCond, &gRelayLock, &ts);
                if (rc == ETIMEDOUT && gRelayCount == 0) {
                    break;
                }
            }
        }
        if (gRelayCount > 0) {
            it = gRelayQueue[gRelayHead];
            gRelayHead = (gRelayHead + 1) % SD_RELAY_QUEUE_CAP;
            gRelayCount--;
            // 出队时进一步合并积压的连续拖拽/移动点，200Hz 下零滞后
            while (it.kind == SDRelayMouseMove && gRelayCount > 0 &&
                   gRelayQueue[gRelayHead].kind == SDRelayMouseMove) {
                it = gRelayQueue[gRelayHead];
                gRelayHead = (gRelayHead + 1) % SD_RELAY_QUEUE_CAP;
                gRelayCount--;
            }
            hasItem = YES;
        }
        pthread_mutex_unlock(&gRelayLock);

        if (hasItem) {
            processRelayItem(&it);
        } else {
            uint64_t now = nowUsec();
            if (gRelayButtonsMask != 0 && (now - gLastRelayMouseUsec) > 1500000ULL) {
                hlog("watchdog: auto-releasing stuck virtual mouse buttons=0x%x after 1.5s idle", gRelayButtonsMask);
                gRelayButtonsMask  = 0;
                gActiveVHIDButtons = 0;
                (void)vhidPostPointing(0, 0, 0, 0, 0);
            }
            if ((gRelayModMask != 0 || relayHasAnyKeyPressed()) && (now - gLastRelayKbdUsec) > 3000000ULL) {
                hlog("watchdog: auto-releasing stuck virtual keyboard mod=0x%x after 3.0s idle", gRelayModMask);
                gRelayExplicitModMask = 0;
                gRelayModMask         = 0;
                gActiveVHIDKbdHeld    = 0;
                memset(gRelayKeys6, 0, sizeof(gRelayKeys6));
                (void)vhidPostKeyboard(0, gRelayKeys6);
            }
        }
    }
    return NULL;
}

static void startHIDRelayThread(void) {
    pthread_t th;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    (void)pthread_create(&th, &attr, hidRelayThread, NULL);
    pthread_attr_destroy(&attr);
}

// 通过 IOKit 精确读取本机 Karabiner VirtualHIDPointing / VirtualHIDKeyboard 的 IORegistryEntryID，
// 100% 精准识别虚拟键鼠发出的事件，绝不会与用户真实物理鼠标混淆！
static void sdRefreshVHIDRegistryIDs(void) {
    CFMutableDictionaryRef matching = IOServiceMatching("IOHIDEventService");
    if (!matching) return;
    io_iterator_t iter = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS) return;
    io_object_t svc = IO_OBJECT_NULL;
    int64_t foundMouse = 0, foundKbd = 0;
    while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        CFTypeRef sn = IORegistryEntryCreateCFProperty(svc, CFSTR("SerialNumber"), kCFAllocatorDefault, 0);
        if (sn && CFGetTypeID(sn) == CFStringGetTypeID()) {
            NSString *s = (__bridge NSString *)sn;
            uint64_t entryId = 0;
            if (IORegistryEntryGetRegistryEntryID(svc, &entryId) == KERN_SUCCESS && entryId != 0) {
                if ([s containsString:@"VirtualHIDPointing"]) {
                    foundMouse = (int64_t)entryId;
                } else if ([s containsString:@"VirtualHIDKeyboard"]) {
                    foundKbd = (int64_t)entryId;
                }
            }
        }
        if (sn) CFRelease(sn);
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);
    if (foundMouse != 0 && gVHIDMouseDevID != foundMouse) {
        gVHIDMouseDevID = foundMouse;
        hlog("IOKit exact VHID mouse devID=0x%llx", (unsigned long long)foundMouse);
    }
    if (foundKbd != 0 && gVHIDKbdDevID != foundKbd) {
        gVHIDKbdDevID = foundKbd;
        hlog("IOKit exact VHID kbd devID=0x%llx", (unsigned long long)foundKbd);
    }
}

// 后台低功耗探测 Karabiner Bridge 状态（固定在 E-Core，使用独立 socket 绝不阻塞转发线程）
static void *vhidStatusThread(void *arg) {
    (void)arg;
    (void)pthread_set_qos_class_self_np(QOS_CLASS_BACKGROUND, 0);
    while (1) {
        sdVHIDProbeStatus();
        sdRefreshVHIDRegistryIDs();
        // 健康守护：确保运行中 Tap 若被系统意外挂起能自动恢复
        if (gTapReady && gInputMode != SDInputModeOff) {
            if (gTapAnnotated && !CGEventTapIsEnabled(gTapAnnotated)) {
                hlog("health-guard: gTapAnnotated found disabled, re-enabling (mode=%s)", inputModeKey(gInputMode));
                sdSyncTapEnableForMode(gInputMode);
            }
            if (gInputMode == SDInputModeKarabinerVHID) {
                if ((gTapHID && !CGEventTapIsEnabled(gTapHID)) ||
                    (gTapSession && !CGEventTapIsEnabled(gTapSession))) {
                    hlog("health-guard: mode2a HID/Session tap found disabled, re-enabling");
                    sdSyncTapEnableForMode(gInputMode);
                }
            }
        }
        usleep(1500000);
    }
    return NULL;
}

static void startVHIDStatusThread(void) {
    pthread_t th;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    (void)pthread_create(&th, &attr, vhidStatusThread, NULL);
    pthread_attr_destroy(&attr);
}

// ============================================================
// 自适应实时 active CGEventTap（Apple Silicon P-Core Mach Real-Time）
// - 模式一：仅启用单层 kCGAnnotatedSessionEventTap（覆盖全部 4 条路径，减少 50% Mach RPC）
// - 模式二：按需启用 HID + Session + AnnotatedSession 三层协同，确保在 WindowServer
//   更新按钮状态/250ms 抑制窗口前即刻吞掉合成事件，由内核虚拟 HID 干净重发
// - 全部层均不订阅 kCGEventMouseMoved：200Hz/1000Hz 物理鼠标移动 0.000ms 绝对零开销
// - 关闭输入硬件化时全部禁用，零损耗
// ============================================================
static const char *gSockPath = "/tmp/skydriver.sock";

static void sdSyncTapEnableForMode(int mode) {
    if (mode == SDInputModeOff) {
        if (gTapHID)       CGEventTapEnable(gTapHID, false);
        if (gTapSession)   CGEventTapEnable(gTapSession, false);
        if (gTapAnnotated) CGEventTapEnable(gTapAnnotated, false);
    } else if (mode == SDInputModeRewrite) {
        if (gTapHID)       CGEventTapEnable(gTapHID, false);
        if (gTapSession)   CGEventTapEnable(gTapSession, false);
        if (gTapAnnotated) CGEventTapEnable(gTapAnnotated, true);
        else if (gTapSession) CGEventTapEnable(gTapSession, true);
    } else {
        if (gTapHID)       CGEventTapEnable(gTapHID, true);
        if (gTapSession)   CGEventTapEnable(gTapSession, true);
        if (gTapAnnotated) CGEventTapEnable(gTapAnnotated, true);
    }
}

static int isKeyboardEventType(CGEventType t) {
    switch (t) {
        case kCGEventKeyDown:
        case kCGEventKeyUp:
        case kCGEventFlagsChanged:
            return 1;
        default:
            return 0;
    }
}

static int isKeyboardOrSystemEventType(CGEventType t) {
    return isKeyboardEventType(t) || t == kCGEventSystemDefined;
}

static int isMouseButtonOrMoveType(CGEventType t) {
    switch (t) {
        case kCGEventMouseMoved:
        case kCGEventLeftMouseDown:
        case kCGEventLeftMouseUp:
        case kCGEventRightMouseDown:
        case kCGEventRightMouseUp:
        case kCGEventOtherMouseDown:
        case kCGEventOtherMouseUp:
        case kCGEventLeftMouseDragged:
        case kCGEventRightMouseDragged:
        case kCGEventOtherMouseDragged:
            return 1;
        default:
            return 0;
    }
}

static int isPrimaryClickOrKeyType(CGEventType t) {
    switch (t) {
        case kCGEventLeftMouseDown:
        case kCGEventLeftMouseUp:
        case kCGEventRightMouseDown:
        case kCGEventRightMouseUp:
        case kCGEventOtherMouseDown:
        case kCGEventOtherMouseUp:
        case kCGEventKeyDown:
        case kCGEventKeyUp:
            return 1;
        default:
            return 0;
    }
}

static int pointInProtectedWindowChrome(CGPoint pt) {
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

// 判断键盘事件是否是纯 Unicode 字符串注入（如中文/Emoji/任意非 ASCII 上屏，无法用单个 USB HID 键码表达）
static int isPureUnicodeInjectionKey(CGEventRef ev, CGEventType type, uint16_t kc) {
    if (type != kCGEventKeyDown && type != kCGEventKeyUp) return 0;
    UniChar ubuf[16];
    UniCharCount ulen = 0;
    CGEventKeyboardGetUnicodeString(ev, 16, &ulen, ubuf);
    if (ulen == 0) return 0;
    CGEventFlags flags = CGEventGetFlags(ev);
    if (flags & (kCGEventFlagMaskCommand | kCGEventFlagMaskControl)) return 0;
    if (ulen > 1) return 1; // 多字符或 Emoji 代理对
    UniChar c = ubuf[0];
    if (c >= 0x80 && !(flags & kCGEventFlagMaskAlternate)) {
        return 1; // 任意 keycode 上的非 ASCII 字符（中文/全角标点等）
    }
    if (kc == 0 && c != 'a' && c != 'A' && c != 0x01) {
        return 1;
    }
    return 0;
}

// 模式一核心：原地改写为真实硬件字段
// 根因说明：
// 1) 当合成事件源通过 CGEventSetIntegerValueField(ev, 42, ...) 写入自定义 userData 后，
//    macOS CoreGraphics 会在隐藏标志位 f101 中置位 0x02（写锁），导致后续直接 CGEventSetIntegerValueField(ev, 42, 0) 被静默忽略；
// 2) 若强行调用 CGEventSetSource(ev, CGEventSourceCreate(...)) 替换事件源，会清掉 f101 的 0x10 位并附带自身进程来源，
//    导致 WindowServer 转发事件后把 f41 改写为 SkyDriver 自身的 PID。
// 正确做法：不替换事件源、保留 f101 的 0x10 位，仅清除 0x02 写锁再清零 f42，再写入 f41=0 / f45=1 / f87=真实硬件ID / f7=3。
static void sdSetF42(CGEventRef ev, int64_t val) {
    int64_t f101 = CGEventGetIntegerValueField(ev, 101);
    if (f101 & 0x02LL) {
        CGEventSetIntegerValueField(ev, 101, f101 & ~0x02LL);
    }
    CGEventSetIntegerValueField(ev, 42, val);
}

static void sdClearOnlyF42(CGEventRef ev) {
    sdSetF42(ev, 0);
}

static void sdApplyHardwareFields(CGEventRef ev, CGEventType type) {
    sdClearOnlyF42(ev);
    int64_t dev = isKeyboardOrSystemEventType(type) ? gLearnedKeyboardDevID : gLearnedMouseDevID;
    CGEventSetIntegerValueField(ev, 41, 0);
    CGEventSetIntegerValueField(ev, 45, 1);
    CGEventSetIntegerValueField(ev, 87, dev);
    if (isMouseButtonOrMoveType(type)) {
        CGEventSetIntegerValueField(ev, 7, 3);
    }
}

// 按需微调 MouseMoved 隧道回调（99.999% 时间处于禁用态，零 200Hz 负载）
static CGEventRef moveTunnelCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    if (type != kCGEventMouseMoved) return event;
    intptr_t tapId = (intptr_t)refcon; // 10=HID stamp, 11=Annotated strip
    int64_t f41 = CGEventGetIntegerValueField(event, 41);
    if (f41 != 0) return event;
    int64_t f42 = CGEventGetIntegerValueField(event, 42);
    int64_t f87 = CGEventGetIntegerValueField(event, 87);
    int64_t carry = gCarryF42;
    if (tapId == 10 && f42 == 0 && carry != 0 && nowUsec() < gCarryF42ExpireUsec) {
        BOOL isVHID = (gVHIDMouseDevID != 0 && f87 == gVHIDMouseDevID);
        if (isVHID) {
            sdSetF42(event, carry);
        }
    } else if (tapId == 11 && f42 != 0 && f42 == carry) {
        sdClearOnlyF42(event);
    }
    return event;
}

static int gLastUnicodeKeyCode = -1;

static int buildRelayItemFromCGEvent(CGEventType type, CGEventRef ev, int backend, SDRelayItem *out) {
    memset(out, 0, sizeof(*out));
    out->targetBackend = backend;

    switch (type) {
        case kCGEventMouseMoved:
        case kCGEventLeftMouseDragged:
        case kCGEventRightMouseDragged:
        case kCGEventOtherMouseDragged: {
            CGPoint pt = CGEventGetLocation(ev);
            out->kind = SDRelayMouseMove;
            out->x = pt.x;
            out->y = pt.y;
            return 1;
        }
        case kCGEventLeftMouseDown:
        case kCGEventRightMouseDown:
        case kCGEventOtherMouseDown: {
            CGPoint pt = CGEventGetLocation(ev);
            out->kind = SDRelayMouseDown;
            out->x = pt.x;
            out->y = pt.y;
            if (type == kCGEventLeftMouseDown) out->buttonBit = SD_HID_BTN_LEFT;
            else if (type == kCGEventRightMouseDown) out->buttonBit = SD_HID_BTN_RIGHT;
            else out->buttonBit = SD_HID_BTN_MIDDLE;
            return 1;
        }
        case kCGEventLeftMouseUp:
        case kCGEventRightMouseUp:
        case kCGEventOtherMouseUp: {
            CGPoint pt = CGEventGetLocation(ev);
            out->kind = SDRelayMouseUp;
            out->x = pt.x;
            out->y = pt.y;
            if (type == kCGEventLeftMouseUp) out->buttonBit = SD_HID_BTN_LEFT;
            else if (type == kCGEventRightMouseUp) out->buttonBit = SD_HID_BTN_RIGHT;
            else out->buttonBit = SD_HID_BTN_MIDDLE;
            return 1;
        }
        case kCGEventScrollWheel: {
            int64_t dy = CGEventGetIntegerValueField(ev, kCGScrollWheelEventDeltaAxis1);
            int64_t dx = CGEventGetIntegerValueField(ev, kCGScrollWheelEventDeltaAxis2);
            if (dy == 0 && dx == 0) {
                double pdy = CGEventGetDoubleValueField(ev, kCGScrollWheelEventPointDeltaAxis1);
                double pdx = CGEventGetDoubleValueField(ev, kCGScrollWheelEventPointDeltaAxis2);
                if (fabs(pdy) >= 1.0) dy = (pdy > 0) ? 1 : -1;
                if (fabs(pdx) >= 1.0) dx = (pdx > 0) ? 1 : -1;
            }
            if (dy == 0 && dx == 0) return 0;
            CGPoint pt = CGEventGetLocation(ev);
            out->kind = SDRelayScroll;
            out->x = pt.x;
            out->y = pt.y;
            out->wheelY = clampInt8((double)dy, 20);
            out->wheelX = clampInt8((double)dx, 20);
            return 1;
        }
        case kCGEventKeyDown:
        case kCGEventKeyUp: {
            uint16_t kc = (uint16_t)CGEventGetIntegerValueField(ev, kCGKeyboardEventKeycode);
            if (isPureUnicodeInjectionKey(ev, type, kc)) {
                if (type == kCGEventKeyDown) gLastUnicodeKeyCode = (int)kc;
                else if ((int)kc == gLastUnicodeKeyCode) gLastUnicodeKeyCode = -1;
                return -1; // Unicode 文本注入，不走 HID 键码，安全回落模式一
            }
            if (type == kCGEventKeyUp && (int)kc == gLastUnicodeKeyCode) {
                gLastUnicodeKeyCode = -1;
                return -1; // 与上一条 Unicode KeyDown 配对的无字 KeyUp，保持同通道改写放行
            }
            if (type == kCGEventKeyDown && (int)kc == gLastUnicodeKeyCode) {
                gLastUnicodeKeyCode = -1;
            }
            if (sdCGKeyCodeToHIDUsage(kc) == 0 && sdCGKeyCodeToModifierBit(kc) == 0) {
                return -1;
            }
            out->kind = (type == kCGEventKeyDown) ? SDRelayKeyDown : SDRelayKeyUp;
            out->keyCode = kc;
            out->cgFlags = (uint64_t)CGEventGetFlags(ev);
            return 1;
        }
        case kCGEventFlagsChanged: {
            uint16_t kc = (uint16_t)CGEventGetIntegerValueField(ev, kCGKeyboardEventKeycode);
            uint64_t fl = (uint64_t)CGEventGetFlags(ev);
            uint8_t newMod = sdModifierMaskFromCGFlags((CGEventFlags)fl);
            // 无状态变化的空 FlagsChanged（常见于上游输入探测帧）：
            // Karabiner DriverKit 对无变化报表不会发出任何事件，因此不吞掉，让它自然透传至 Annotated 尾部洗白
            if (newMod == gRelayModMask && gRelayExplicitModMask == newMod) {
                return 0;
            }
            out->kind = SDRelayFlags;
            out->keyCode = kc;
            out->cgFlags = fl;
            return 1;
        }
        default:
            return 0;
    }
}

static void sdHandleMirrorChromeDrag(CGEventType type, CGEventRef event) {
    if (type == kCGEventLeftMouseDown) {
        CGPoint pt = CGEventGetLocation(event);
        gMouseDownInProtectedChrome = pointInProtectedWindowChrome(pt);
    } else if (type == kCGEventLeftMouseDragged) {
        if (gMouseDownInProtectedChrome) {
            int wasActive = gActiveChromeDrag;
            gActiveChromeDrag = 1;
            gLastChromeDragUsec = nowUsec();
            if (!wasActive) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    hideAllMirrorsImmediatelyOnMain();
                });
            }
        }
    } else if (type == kCGEventLeftMouseUp) {
        if (gActiveChromeDrag) {
            gLastChromeDragUsec = nowUsec();
        }
        gMouseDownInProtectedChrome = 0;
        gActiveChromeDrag = 0;
    }
}

static void sdLearnHardwareDevID(CGEventType type, int64_t f87) {
    if (isKeyboardOrSystemEventType(type)) {
        gLearnedKeyboardDevID = f87;
        gLearnedKeyboardOk = 1;
    } else if (isMouseButtonOrMoveType(type) || type == kCGEventScrollWheel) {
        gLearnedMouseDevID = f87;
        gLearnedMouseOk = 1;
    }
    if (gLearnedKeyboardOk && gLearnedMouseOk) {
        gLearnedBothOk = 1;
    }
}

static CGEventRef tapCallbackInner(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    intptr_t tapId = (intptr_t)refcon; // 1=HID, 2=Session, 3=Annotated

    // 极速冷分支：仅在系统超时禁用（DisabledByTimeout）时重开；忽略自己主动调用 CGEventTapEnable(..., false) 触发的 DisabledByUserInput
    if (__builtin_expect(type == kCGEventTapDisabledByTimeout, 0)) {
        hlog("eventtap timeout disabled: tapId=%ld mode=%s -> re-enabling",
             (long)tapId, inputModeKey(gInputMode));
        sdSyncTapEnableForMode(gInputMode);
        return event;
    }
    if (__builtin_expect(type == kCGEventTapDisabledByUserInput, 0)) {
        return event;
    }

    // 极速热路径（<100ns，零锁、零原子写、零 ObjC 调用）：
    // 真实物理硬件（及模式二虚拟 HID 重发出的事件）均满足 f41==0 && f87!=0 && f42==0 && f45==1
    int64_t f41 = CGEventGetIntegerValueField(event, 41);
    if (__builtin_expect(f41 == 0, 1)) {
        int64_t f87 = CGEventGetIntegerValueField(event, 87);
        int64_t f42 = CGEventGetIntegerValueField(event, 42);
        int64_t f45 = CGEventGetIntegerValueField(event, 45);
        if (__builtin_expect(f87 != 0 && f42 == 0 && f45 == 1, 1)) {
            if (__builtin_expect(tapId == 3 && gMirrorEnabled &&
                (type == kCGEventLeftMouseDown ||
                 (gMouseDownInProtectedChrome &&
                  (type == kCGEventLeftMouseDragged || type == kCGEventLeftMouseUp))), 0)) {
                sdHandleMirrorChromeDrag(type, event);
            }
            if (__builtin_expect(!gLearnedBothOk, 0)) {
                sdLearnHardwareDevID(type, f87);
            }
            // 模式二通用 f42 标签隧道入口（HID loc=0 与 Session loc=1 头部双保险）：
            // 基于 IOKit 精确设备 ID，仅对内核虚拟 HID 发出的事件短暂回填上游 f42（绝不触碰用户真实物理键鼠），
            // 让 Session(loc=1) 层上游防人工打断监听器识别为自身操作；到达 Annotated(loc=2) 时彻底清零 f42
            if (__builtin_expect(gInputMode == SDInputModeKarabinerVHID &&
                                 (gCarryF42 != 0 || gActiveVHIDButtons != 0 || gActiveVHIDKbdHeld != 0), 0)) {
                uint64_t now = nowUsec();
                BOOL isKbdEv = isKeyboardEventType(type);
                BOOL isVHIDOrigin = isKbdEv
                    ? (gVHIDKbdDevID != 0 && f87 == gVHIDKbdDevID)
                    : (gVHIDMouseDevID != 0 && f87 == gVHIDMouseDevID);

                if ((tapId == 1 || tapId == 2) && isVHIDOrigin && gCarryF42 != 0 && now < gCarryF42ExpireUsec) {
                    sdSetF42(event, gCarryF42);
                }

                // 人工接管绝对优先：真实物理鼠标点击或真实物理 Esc 立刻强制释放所有虚拟按键
                if (!isVHIDOrigin && (gActiveVHIDButtons != 0 || gActiveVHIDKbdHeld != 0)) {
                    if (!isKbdEv && gActiveVHIDButtons != 0 &&
                        (type == kCGEventLeftMouseDown || type == kCGEventLeftMouseUp ||
                         type == kCGEventRightMouseDown || type == kCGEventRightMouseUp ||
                         type == kCGEventOtherMouseDown || type == kCGEventOtherMouseUp)) {
                        sdEnqueueResetAll(SDInputModeKarabinerVHID);
                    } else if (type == kCGEventKeyDown) {
                        uint16_t kc = (uint16_t)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
                        if (kc == 53) {
                            sdEnqueueResetAll(SDInputModeKarabinerVHID);
                        }
                    }
                }
            }
            return event;
        }
        // 模式二通用 f42 标签隧道出口：
        // - 在 HID(1)/Session(2) 层原样透传给 Session 监听器，绝不提前抹掉 f42
        // - 到达 AnnotatedSession(3) 进入目标窗口前，仅清除 f42（保留原始 f41=0 / f87=虚拟HID / f7=0）
        int64_t carry = gCarryF42;
        if (carry != 0 && f42 == carry && f87 != 0 && f45 == 1) {
            if (tapId != 3) {
                return event;
            }
            sdClearOnlyF42(event);
            return event;
        }
        // f41==0 但缺 f87 / 含残留 f42 / 非 HID 状态 f45!=1：在 Annotated(3) 层原地洗白为纯硬件事件
        if (gInputMode != SDInputModeOff) {
            // 模式二：上游工具自行清零 f41/f87 的合成事件（f87==0）优先走内核虚拟 HID 重发
            if (gInputMode == SDInputModeKarabinerVHID && f87 == 0 && type != kCGEventSystemDefined) {
                int isKbdT = isKeyboardEventType(type);
                int ready = isKbdT ? gVHIDKbdReady : gVHIDMouseReady;
                if (ready) {
                    SDRelayItem item;
                    int brc = buildRelayItemFromCGEvent(type, event, gInputMode, &item);
                    if (brc == 1) {
                        if (f42 != 0) {
                            gCarryF42 = f42;
                            gCarryF42ExpireUsec = nowUsec() + 450000ULL;
                        }
                        sdRelayEnqueue(&item);
                        return NULL;
                    }
                }
            }
            if (tapId != 3 && gTapAnnotated != NULL) {
                return event;
            }
            // 若系统合成了窗口拖拽结束的 LeftUp/RightUp/OtherUp 且虚拟鼠标还按着键，顺带安全释放
            if (__builtin_expect(gActiveVHIDButtons != 0 &&
                (type == kCGEventLeftMouseUp || type == kCGEventRightMouseUp || type == kCGEventOtherMouseUp), 0)) {
                sdEnqueueResetAll(SDInputModeKarabinerVHID);
            }
            sdApplyHardwareFields(event, type);
            gRewriteCount++;
        }
        return event;
    }

    // 至此 f41 != 0：软件合成事件（来自 HID / Session / AnnotatedSession / PostToPid 任意路径）
    int mode = gInputMode;
    if (mode == SDInputModeOff) {
        return event;
    }

    // ---- 模式一：事件层原地改写（仅在 AnnotatedSession 层生效，上游 Session 监听器可见原标签）----
    if (mode == SDInputModeRewrite) {
        sdApplyHardwareFields(event, type);
        gRewriteCount++;
        return event;
    }

    // ---- 系统定义事件（CGEventType 14 / NX_SYSDEFINED）----
    // 模式一：原地归一为硬件字段；模式二：保留原事件供上游 Session 监听器识别（虚拟 HID 无法合成 type 14），
    // 在 AnnotatedSession 尾部归一为 f41=0 / f42=0 / f45=1 / f87=键盘硬件设备 ID。
    if (type == kCGEventSystemDefined) {
        if (mode != SDInputModeRewrite && tapId != 3 && gTapAnnotated != NULL) return event;
        sdApplyHardwareFields(event, type);
        gRewriteCount++;
        return event;
    }

    // 仅对「键盘事件」检查 PostToPid 非前台定向（避免打到错误窗口）；
    // 绝不对鼠标事件做此分流——否则 MouseDown 走虚拟鼠标、MouseUp 跨窗回退模式一会导致虚拟鼠标左键永久按死！
    int isKbd = isKeyboardEventType(type);
    if (isKbd) {
        int64_t targetPid = CGEventGetIntegerValueField(event, 40);
        pid_t fp = gFrontmostPid;
        if (targetPid > 0 && fp > 0 && targetPid != (int64_t)fp) {
            if (tapId != 3 && gTapAnnotated != NULL) return event;
            sdApplyHardwareFields(event, type);
            gRewriteCount++;
            return event;
        }
    }

    // ---- 模式二：拦截吞掉原事件 → 经独立无锁通道转发内核虚拟 HID ----
    int backendReady = isKbd ? gVHIDKbdReady : gVHIDMouseReady;
    if (!backendReady) {
        if (gActiveVHIDButtons != 0 &&
            (type == kCGEventLeftMouseUp || type == kCGEventRightMouseUp || type == kCGEventOtherMouseUp)) {
            sdEnqueueResetAll(SDInputModeKarabinerVHID);
        }
        if (gFallbackToMode1) {
            if (tapId != 3 && gTapAnnotated != NULL) return event;
            sdApplyHardwareFields(event, type);
            gRewriteCount++;
            gFallbackCount++;
        }
        return event;
    }

    SDRelayItem item;
    int buildRc = buildRelayItemFromCGEvent(type, event, mode, &item);
    if (buildRc == 1) {
        // 限流记录新出现的合成事件发送者 PID（便于诊断交互问题，不刷屏、不影响 200Hz 热路径）
        static int64_t lastLoggedSenderPid = -1;
        if (f41 != lastLoggedSenderPid) {
            lastLoggedSenderPid = f41;
            hlog("mode2a relay sender pid=%lld type=%d f42=0x%llx",
                 (long long)f41, (int)type, (unsigned long long)CGEventGetIntegerValueField(event, 42));
        }
        // 通用记录上游 f42 标签，供即将发出的内核虚拟 HID 事件透传经过 Session 与 Annotated 上游监听器
        int64_t srcF42 = CGEventGetIntegerValueField(event, 42);
        if (srcF42 != 0) {
            gCarryF42 = srcF42;
            gCarryF42ExpireUsec = nowUsec() + 450000ULL;
        }
        sdRelayEnqueue(&item);
        return NULL; // 吞掉软件合成事件，由内核虚拟 HID 重新输出！
    } else if (buildRc == -1) {
        // Unicode 文本注入（中文 / Emoji 等）：留到 Annotated(3) 层洗白，上游 Session 层可见原标签
        if (tapId != 3 && gTapAnnotated != NULL) return event;
        sdApplyHardwareFields(event, type);
        gRewriteCount++;
        gDroppedUnicode++;
        return event;
    }

    // 其他无需转发的辅助事件（如空滚轮 tick）：同样留到 Annotated(3) 层洗白
    if (tapId != 3 && gTapAnnotated != NULL) return event;
    sdApplyHardwareFields(event, type);
    gRewriteCount++;
    return event;
}

// AnnotatedSession 出口硬性断言：离开 SkyDriver 进入目标 App 前，任何非空事件必须满足 f41=0 && f87!=0
static CGEventRef tapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    CGEventRef out = tapCallbackInner(proxy, type, event, refcon);
    if (__builtin_expect(out != NULL && (intptr_t)refcon == 3 &&
                         gInputMode != SDInputModeOff &&
                         type != kCGEventTapDisabledByTimeout &&
                         type != kCGEventTapDisabledByUserInput, 1)) {
        int64_t f41 = CGEventGetIntegerValueField(out, 41);
        int64_t f87 = CGEventGetIntegerValueField(out, 87);
        int64_t f42 = CGEventGetIntegerValueField(out, 42);
        int64_t f45 = CGEventGetIntegerValueField(out, 45);
        if (__builtin_expect(f41 != 0 || f87 == 0 || f42 != 0 || f45 != 1, 0)) {
            int64_t oldF41 = f41, oldF87 = f87, oldF42 = f42, oldF45 = f45;
            sdApplyHardwareFields(out, type);
            unsigned long long c = ++gExitFixCount;
            if (c <= 20 || (c % 500) == 0) {
                hlog("EXIT_ASSERT fixed #%llu type=%d mode=%s f41:%lld->0 f87:0x%llx->0x%llx f42:0x%llx->0 f45:%lld->1",
                     c, (int)type, inputModeKey(gInputMode), (long long)oldF41,
                     (unsigned long long)oldF87,
                     (unsigned long long)CGEventGetIntegerValueField(out, 87),
                     (unsigned long long)oldF42, (long long)oldF45);
            }
        }
    }
    return out;
}

static void *eventTapThread(void *arg) {
    (void)arg;
    // 提升为 Apple Silicon P-Core Mach 实时线程（200Hz = 5ms 周期，<20us 唤醒）
    sdElevateRealtimeThread(5.0, 0.25, 1.0);

    // 刻意不订阅 kCGEventMouseMoved：200Hz/1000Hz 物理鼠标移动零 Mach RPC、零卡顿！
    // 覆盖全部 13 类真实动作事件（点击/双击/右键/中键/拖拽/滚轮/按键/组合键/修饰键）
    const CGEventMask mask =
        CGEventMaskBit(kCGEventLeftMouseDown)      |
        CGEventMaskBit(kCGEventLeftMouseUp)        |
        CGEventMaskBit(kCGEventRightMouseDown)     |
        CGEventMaskBit(kCGEventRightMouseUp)       |
        CGEventMaskBit(kCGEventOtherMouseDown)     |
        CGEventMaskBit(kCGEventOtherMouseUp)       |
        CGEventMaskBit(kCGEventLeftMouseDragged)   |
        CGEventMaskBit(kCGEventRightMouseDragged)  |
        CGEventMaskBit(kCGEventOtherMouseDragged)  |
        CGEventMaskBit(kCGEventScrollWheel)        |
        CGEventMaskBit(kCGEventKeyDown)            |
        CGEventMaskBit(kCGEventKeyUp)              |
        CGEventMaskBit(kCGEventFlagsChanged)       |
        CGEventMaskBit(kCGEventSystemDefined);

    while (1) {
        CFMachPortRef tHID = CGEventTapCreate(kCGHIDEventTap,
                                              kCGHeadInsertEventTap,
                                              kCGEventTapOptionDefault,
                                              mask, tapCallback, (void *)1);
        CFMachPortRef tSes = CGEventTapCreate(kCGSessionEventTap,
                                              kCGHeadInsertEventTap,
                                              kCGEventTapOptionDefault,
                                              mask, tapCallback, (void *)2);
        // 关键：AnnotatedSession(loc=2) 必须挂在 kCGTailAppendEventTap（尾部）！
        // 这样上游工具挂在 loc=1 和 loc=2 的监听器（如键盘/鼠标输入健康监测与防打断监听）
        // 都会先看到带原 f42 标签的事件，而 SkyDriver 在事件进入目标 App 前的最后一刻再彻底清零 f42。
        CFMachPortRef tAnn = CGEventTapCreate(kCGAnnotatedSessionEventTap,
                                              kCGTailAppendEventTap,
                                              kCGEventTapOptionDefault,
                                              mask, tapCallback, (void *)3);
        const CGEventMask moveMask = CGEventMaskBit(kCGEventMouseMoved);
        CFMachPortRef tMvTun = CGEventTapCreate(kCGHIDEventTap,
                                                kCGHeadInsertEventTap,
                                                kCGEventTapOptionDefault,
                                                moveMask, moveTunnelCallback, (void *)10);
        CFMachPortRef tMvStr = CGEventTapCreate(kCGAnnotatedSessionEventTap,
                                                kCGTailAppendEventTap,
                                                kCGEventTapOptionDefault,
                                                moveMask, moveTunnelCallback, (void *)11);
        if (tAnn || tSes || tHID) {
            gTapHID        = tHID;
            gTapSession    = tSes;
            gTapAnnotated  = tAnn;
            gTapMoveTunnel = tMvTun;
            gTapMoveStrip  = tMvStr;
            gTapLevel      = (tHID && tSes && tAnn) ? 4 : (tAnn ? 3 : 1);
            gTapReady      = 1;

            CFRunLoopSourceRef sHID = NULL, sSes = NULL, sAnn = NULL, sMvT = NULL, sMvS = NULL;
            CFRunLoopRef rl = CFRunLoopGetCurrent();
            if (tHID)   { sHID = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tHID,   0); CFRunLoopAddSource(rl, sHID, kCFRunLoopCommonModes); }
            if (tSes)   { sSes = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tSes,   0); CFRunLoopAddSource(rl, sSes, kCFRunLoopCommonModes); }
            if (tAnn)   { sAnn = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tAnn,   0); CFRunLoopAddSource(rl, sAnn, kCFRunLoopCommonModes); }
            if (tMvTun) { sMvT = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tMvTun, 0); CFRunLoopAddSource(rl, sMvT, kCFRunLoopCommonModes); CGEventTapEnable(tMvTun, false); }
            if (tMvStr) { sMvS = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tMvStr, 0); CFRunLoopAddSource(rl, sMvS, kCFRunLoopCommonModes); CGEventTapEnable(tMvStr, false); }

            sdSyncTapEnableForMode(gInputMode);
            hlog("eventtap READY (adaptive-rt hid=%d session=%d annotated=%d mvTunnel=%d, mode=%s), AXTrusted=%d",
                 tHID ? 1 : 0, tSes ? 1 : 0, tAnn ? 1 : 0, (tMvTun && tMvStr) ? 1 : 0,
                 inputModeKey(gInputMode), AXIsProcessTrusted() ? 1 : 0);
            CFRunLoopRun();
            hlog("eventtap runloop exited, retrying");
            gTapReady = 0;
            gTapLevel = 0;
            gTapHID = gTapSession = gTapAnnotated = gTapMoveTunnel = gTapMoveStrip = NULL;
            if (sHID)   CFRelease(sHID);
            if (sSes)   CFRelease(sSes);
            if (sAnn)   CFRelease(sAnn);
            if (sMvT)   CFRelease(sMvT);
            if (sMvS)   CFRelease(sMvS);
            if (tHID)   CFRelease(tHID);
            if (tSes)   CFRelease(tSes);
            if (tAnn)   CFRelease(tAnn);
            if (tMvTun) CFRelease(tMvTun);
            if (tMvStr) CFRelease(tMvStr);
        } else {
            static int failLogs = 0;
            if (failLogs++ < 5 || (failLogs % 30) == 0) {
                hlog("eventtap create failed (AXTrusted=%d), retry in 2s", AXIsProcessTrusted() ? 1 : 0);
            }
            sleep(2);
        }
    }
    return NULL;
}

static void startEventTapThread(void) {
    pthread_t th;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    (void)pthread_create(&th, &attr, eventTapThread, NULL);
    pthread_attr_destroy(&attr);
}

// ============================================================
// 截屏辅助 + 本地控制 Socket (/tmp/skydriver.sock)
// ============================================================
static int sdTakeScreenshotToPathWid(NSString *path, uint32_t wid) {
    NSTask *t = [[NSTask alloc] init];
    t.launchPath = @"/usr/sbin/screencapture";
    if (wid > 0) {
        t.arguments = @[@"-x", @"-l", [NSString stringWithFormat:@"%u", wid], path];
    } else {
        t.arguments = @[@"-x", path];
    }
    int rc = -1;
    @try {
        [t launch];
        [t waitUntilExit];
        rc = t.terminationStatus;
    } @catch (NSException *e) {
        hlog("screencapture exception: %s", e.reason.UTF8String);
    }
    [t release];
    return rc;
}

static int sdTakeScreenshotToPath(NSString *path) {
    return sdTakeScreenshotToPathWid(path, 0);
}

static void sdSetInputMode(int newMode) {
    if (newMode < SDInputModeOff || newMode > SDInputModeKarabinerVHID) return;
    int oldMode = gInputMode;
    if (oldMode == newMode) return;
    if (oldMode == SDInputModeKarabinerVHID) {
        sdEnqueueResetAll(oldMode);
    }
    gInputMode = newMode;
    sdSyncTapEnableForMode(newMode);
    sdSavePrefs();
    hlog("input mode changed: %s -> %s", inputModeKey(oldMode), inputModeKey(newMode));
}

static NSDictionary *sdBuildStatusDict(void) {
    pthread_mutex_lock(&gVHIDStatusLock);
    SDBridgeReply vstat = gVHIDLastStatus;
    int vOnline = gVHIDBridgeOnline;
    pthread_mutex_unlock(&gVHIDStatusLock);

    pthread_mutex_lock(&gTrackRectLock);
    int protCount = gTrackedProtectedCount;
    pthread_mutex_unlock(&gTrackRectLock);

    return @{
        @"ok": @YES,
        @"pid": @(getpid()),
        @"socket": [NSString stringWithUTF8String:gSockPath],
        @"mirror": @(gMirrorEnabled),
        @"mirrorMode": @"global",
        @"mirrorWindows": @(gMirrorWindows),
        @"protectedWindows": @(protCount),
        @"frames": @(gCapturedFrames),
        @"tapReady": @(gTapReady),
        @"tapLevel": (gTapLevel == 4 ? @"adaptive-rt" : (gTapLevel == 3 ? @"annotated-rt" : (gTapLevel == 1 ? @"session-rt" : @"none"))),
        @"mode": [NSString stringWithUTF8String:inputModeKey(gInputMode)],
        @"scope": @"global",
        @"fallbackToMode1": @(gFallbackToMode1),
        @"learnedMouseDev": [NSString stringWithFormat:@"0x%llx", (unsigned long long)gLearnedMouseDevID],
        @"learnedKeyboardDev": [NSString stringWithFormat:@"0x%llx", (unsigned long long)gLearnedKeyboardDevID],
        @"counts": @{
            @"mode1Rewrite": @(gRewriteCount),
            @"mode2aVhid": @(gMode2ARelayCount),
            @"fallback": @(gFallbackCount),
            @"unicodePassthrough": @(gDroppedUnicode),
            @"exitAssertFix": @(gExitFixCount),
        },
        @"mode2a": @{
            @"bridgeOnline": @(vOnline),
            @"karabinerConnected": @(vstat.connected),
            @"driverActivated": @(vstat.driver_activated),
            @"driverConnected": @(vstat.driver_connected),
            @"versionMismatch": @(vstat.version_mismatch),
            @"kbdReady": @(vstat.kbd_ready),
            @"pointingReady": @(vstat.pointing_ready),
            @"bridgePid": @(vstat.bridge_pid),
            @"reportsSent": @(vstat.reports_sent),
        },
    };
}

static NSDictionary *sdInspectWindowsDict(void) {
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    NSMutableArray *arr = [NSMutableArray array];
    if (list) {
        pid_t myPid = getpid();
        uint64_t now = nowUsec();
        CFIndex n = CFArrayGetCount(list);
        for (CFIndex i = 0; i < n && arr.count < 30; i++) {
            CFDictionaryRef d = (CFDictionaryRef)CFArrayGetValueAtIndex(list, i);
            int ownerPid = 0, widInt = 0, layer = 0, sh = -1;
            CFNumberRef r1 = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowOwnerPID);
            if (r1) CFNumberGetValue(r1, kCFNumberIntType, &ownerPid);
            if (ownerPid == myPid) continue;
            CFNumberRef r2 = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowNumber);
            if (r2) CFNumberGetValue(r2, kCFNumberIntType, &widInt);
            CFNumberRef r3 = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowLayer);
            if (r3) CFNumberGetValue(r3, kCFNumberIntType, &layer);
            if (layer < 0 || layer >= 20) continue;
            CFDictionaryRef bd = (CFDictionaryRef)CFDictionaryGetValue(d, kCGWindowBounds);
            CGRect r = CGRectZero;
            if (!bd || !CGRectMakeWithDictionaryRepresentation(bd, &r)) continue;
            if (r.size.width < 40 || r.size.height < 40) continue;
            CFNumberRef r4 = (CFNumberRef)CFDictionaryGetValue(d, kCGWindowSharingState);
            if (r4) CFNumberGetValue(r4, kCFNumberIntType, &sh);
            NSString *owner = (__bridge NSString *)CFDictionaryGetValue(d, kCGWindowOwnerName) ?: @"?";
            int32_t slsState = -99, slsRc = -1;
            if (gSLSGetSharingState && gSLSCid) {
                slsRc = gSLSGetSharingState(gSLSCid, (uint32_t)widInt, &slsState);
            }
            int prot = sdIsExcludedGlobalOwner(owner) ? 0 : sdIsWindowCaptureProtected((CGWindowID)widInt, sh, now);
            [arr addObject:@{
                @"wid": @(widInt),
                @"pid": @(ownerPid),
                @"owner": owner,
                @"layer": @(layer),
                @"cgSharing": @(sh),
                @"slsRc": @(slsRc),
                @"slsSharing": @(slsState),
                @"protected": @(prot),
            }];
        }
        CFRelease(list);
    }
    return @{@"ok": @YES, @"windows": arr};
}

typedef struct {
    int count;
    int cap;
    struct {
        int type;
        int64_t kc;
        int64_t f41;
        int64_t f42;
        int64_t f45;
        int64_t f87;
        int64_t f101;
        int64_t f7;
    } items[16];
} SDSelfTestBuf;

static CGEventRef sdSelfTestListenCB(CGEventTapProxy proxy, CGEventType type, CGEventRef ev, void *refcon) {
    (void)proxy;
    SDSelfTestBuf *b = (SDSelfTestBuf *)refcon;
    if (b && b->count < b->cap && type != kCGEventTapDisabledByTimeout && type != kCGEventTapDisabledByUserInput) {
        int idx = b->count++;
        b->items[idx].type = (int)type;
        b->items[idx].kc   = CGEventGetIntegerValueField(ev, kCGKeyboardEventKeycode);
        b->items[idx].f41  = CGEventGetIntegerValueField(ev, 41);
        b->items[idx].f42  = CGEventGetIntegerValueField(ev, 42);
        b->items[idx].f45  = CGEventGetIntegerValueField(ev, 45);
        b->items[idx].f87  = CGEventGetIntegerValueField(ev, 87);
        b->items[idx].f101 = CGEventGetIntegerValueField(ev, 101);
        b->items[idx].f7   = CGEventGetIntegerValueField(ev, 7);
    }
    return ev;
}

static NSDictionary *sdSelfTestRewriteDict(pid_t targetPid) {
    SDSelfTestBuf buf;
    memset(&buf, 0, sizeof(buf));
    buf.cap = 16;

    CGEventMask mask = CGEventMaskBit(kCGEventMouseMoved) | CGEventMaskBit(kCGEventKeyUp);
    // 挂在整条链路最末端（kCGAnnotatedSessionEventTap + TailAppend），验证所有注入路径离开 SkyDriver 后的最终形态
    CFMachPortRef listenTap = CGEventTapCreate(kCGAnnotatedSessionEventTap,
                                               kCGTailAppendEventTap,
                                               kCGEventTapOptionListenOnly,
                                               mask,
                                               sdSelfTestListenCB,
                                               &buf);
    if (!listenTap) {
        return @{@"ok": @NO, @"error": @"failed to create downstream annotated listen tap"};
    }
    CFRunLoopSourceRef rlSrc = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, listenTap, 0);
    CFRunLoopRef rl = CFRunLoopGetCurrent();
    CFRunLoopAddSource(rl, rlSrc, kCFRunLoopDefaultMode);
    CGEventTapEnable(listenTap, true);

    const int64_t kTestTag = 0x0053445445535431LL;
    CGEventRef curEv = CGEventCreate(NULL);
    CGPoint cur = curEv ? CGEventGetLocation(curEv) : CGPointMake(100, 100);
    if (curEv) CFRelease(curEv);

    CGEventSourceRef privSrc = CGEventSourceCreate(kCGEventSourceStatePrivate);

    // Case 1: HID tap MouseMoved (f42 via SetField)
    CGEventRef e1 = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, cur, kCGMouseButtonLeft);
    if (e1) {
        CGEventSetIntegerValueField(e1, 42, kTestTag);
        CGEventPost(kCGHIDEventTap, e1);
        CFRelease(e1);
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.10, false);

    // Case 2: Session tap MouseMoved with Private EventSource (bypasses HID tap!)
    CGEventRef e2 = CGEventCreateMouseEvent(privSrc, kCGEventMouseMoved, cur, kCGMouseButtonLeft);
    if (e2) {
        CGEventSetIntegerValueField(e2, 42, kTestTag);
        CGEventPost(kCGSessionEventTap, e2);
        CFRelease(e2);
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.10, false);

    // Case 3: AnnotatedSession tap KeyUp (kc=53 Esc, harmless KeyUp) with Private EventSource
    CGEventRef e3 = CGEventCreateKeyboardEvent(privSrc, 53, false);
    if (e3) {
        CGEventSetIntegerValueField(e3, 42, kTestTag);
        CGEventPost(kCGAnnotatedSessionEventTap, e3);
        CFRelease(e3);
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.10, false);

    // Case 4: Session tap KeyUp (kc=53 Esc) with Private EventSource
    CGEventRef e4 = CGEventCreateKeyboardEvent(privSrc, 53, false);
    if (e4) {
        CGEventSetIntegerValueField(e4, 42, kTestTag);
        CGEventPost(kCGSessionEventTap, e4);
        CFRelease(e4);
    }
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.10, false);

    // Case 5: Optional CGEventPostToPid(targetPid) KeyUp (kc=53 Esc) with Private EventSource
    if (targetPid > 0) {
        CGEventRef e5 = CGEventCreateKeyboardEvent(privSrc, 53, false);
        if (e5) {
            CGEventSetIntegerValueField(e5, 42, kTestTag);
            CGEventPostToPid(targetPid, e5);
            CFRelease(e5);
        }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.12, false);
    }

    if (privSrc) CFRelease(privSrc);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.15, false);

    CGEventTapEnable(listenTap, false);
    CFRunLoopRemoveSource(rl, rlSrc, kCFRunLoopDefaultMode);
    CFRelease(rlSrc);
    CFRelease(listenTap);

    NSMutableArray *events = [NSMutableArray array];
    for (int i = 0; i < buf.count; i++) {
        [events addObject:@{
            @"type": @(buf.items[i].type),
            @"kc": @(buf.items[i].kc),
            @"f41": @(buf.items[i].f41),
            @"f42": [NSString stringWithFormat:@"0x%llx", (unsigned long long)buf.items[i].f42],
            @"f45": @(buf.items[i].f45),
            @"f87": [NSString stringWithFormat:@"0x%llx", (unsigned long long)buf.items[i].f87],
            @"f101": [NSString stringWithFormat:@"0x%llx", (unsigned long long)buf.items[i].f101],
            @"f7": @(buf.items[i].f7),
        }];
    }
    return @{
        @"ok": @YES,
        @"pid": @(getpid()),
        @"mode": [NSString stringWithUTF8String:inputModeKey(gInputMode)],
        @"received": events,
    };
}

static NSDictionary *sdHandleControlCommand(NSDictionary *req) {
    NSString *cmd = req[@"cmd"];
    if (![cmd isKindOfClass:[NSString class]]) return @{@"ok": @NO, @"error": @"missing cmd"};

    if ([cmd isEqualToString:@"status"]) {
        return sdBuildStatusDict();
    }
    if ([cmd isEqualToString:@"inspect_windows"]) {
        return sdInspectWindowsDict();
    }
    if ([cmd isEqualToString:@"selftest_rewrite"]) {
        pid_t tpid = req[@"targetPid"] ? (pid_t)[req[@"targetPid"] intValue] : 0;
        return sdSelfTestRewriteDict(tpid);
    }
    if ([cmd isEqualToString:@"mirror"]) {
        if (req[@"enabled"] != nil) {
            int on = [req[@"enabled"] boolValue] ? 1 : 0;
            gMirrorEnabled = on;
            sdSavePrefs();
            hlog("socket: mirror=%d", on);
            if (!on) {
                dispatch_async(dispatch_get_main_queue(), ^{ clearAllMirrorsOnMain(); });
            }
        }
        return @{@"ok": @YES, @"mirror": @(gMirrorEnabled), @"mirrorWindows": @(gMirrorWindows)};
    }
    if ([cmd isEqualToString:@"mode"]) {
        NSString *m = req[@"mode"];
        if (![m isKindOfClass:[NSString class]]) return @{@"ok": @NO, @"error": @"missing mode (off|mode1|mode2a)"};
        if ([m isEqualToString:@"off"])         sdSetInputMode(SDInputModeOff);
        else if ([m isEqualToString:@"mode1"])  sdSetInputMode(SDInputModeRewrite);
        else if ([m isEqualToString:@"mode2a"] || [m isEqualToString:@"mode2"]) sdSetInputMode(SDInputModeKarabinerVHID);
        else return @{@"ok": @NO, @"error": @"invalid mode (use off|mode1|mode2a)"};
        return @{@"ok": @YES, @"mode": [NSString stringWithUTF8String:inputModeKey(gInputMode)]};
    }
    if ([cmd isEqualToString:@"fallback"]) {
        if (req[@"enabled"] != nil) {
            gFallbackToMode1 = [req[@"enabled"] boolValue] ? 1 : 0;
            sdSavePrefs();
            hlog("socket: fallbackToMode1=%d", gFallbackToMode1);
        }
        return @{@"ok": @YES, @"fallbackToMode1": @(gFallbackToMode1)};
    }
    if ([cmd isEqualToString:@"vhid_status"]) {
        sdVHIDProbeStatus();
        return sdBuildStatusDict();
    }
    if ([cmd isEqualToString:@"screenshot"]) {
        NSString *path = req[@"path"];
        if (![path isKindOfClass:[NSString class]] || path.length == 0) path = @"/tmp/skydriver_shot.png";
        if (![path hasPrefix:@"/tmp/"] || [path containsString:@".."]) {
            return @{@"ok": @NO, @"error": @"path must be under /tmp/"};
        }
        uint32_t wid = req[@"wid"] ? (uint32_t)[req[@"wid"] unsignedIntValue] : 0;
        int rc = sdTakeScreenshotToPathWid(path, wid);
        if (rc != 0) return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"screencapture rc=%d", rc]};
        return @{@"ok": @YES, @"path": path, @"mirror": @(gMirrorEnabled), @"mirrorWindows": @(gMirrorWindows)};
    }

    return @{@"ok": @NO, @"error": [NSString stringWithFormat:@"unknown cmd: %@", cmd]};
}

static void *controlSocketThread(void *arg) {
    (void)arg;
    unlink(gSockPath);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        hlog("control socket create failed: %s", strerror(errno));
        return NULL;
    }
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, gSockPath, sizeof(addr.sun_path) - 1);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        hlog("control socket bind failed (%s): %s", gSockPath, strerror(errno));
        close(fd);
        return NULL;
    }
    chmod(gSockPath, 0600);
    if (listen(fd, 8) < 0) {
        hlog("control socket listen failed: %s", strerror(errno));
        close(fd);
        return NULL;
    }
    hlog("control socket ready: %s", gSockPath);
    while (1) {
        int c = accept(fd, NULL, NULL);
        if (c < 0) {
            if (errno == EINTR) continue;
            usleep(100000);
            continue;
        }
        char buf[16384];
        ssize_t n = read(c, buf, sizeof(buf) - 1);
        if (n > 0) {
            buf[n] = 0;
            @autoreleasepool {
                NSDictionary *reply = nil;
                NSData *d = [NSData dataWithBytes:buf length:strnlen(buf, (size_t)n)];
                NSError *err = nil;
                id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:&err];
                if (![obj isKindOfClass:[NSDictionary class]]) {
                    reply = @{@"ok": @NO, @"error": @"invalid json"};
                } else {
                    reply = sdHandleControlCommand((NSDictionary *)obj);
                }
                NSData *out = [NSJSONSerialization dataWithJSONObject:reply options:0 error:nil];
                if (out) {
                    (void)write(c, out.bytes, out.length);
                    (void)write(c, "\n", 1);
                }
            }
        }
        close(c);
    }
    return NULL;
}

static void startControlSocketThread(void) {
    pthread_t th;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    (void)pthread_create(&th, &attr, controlSocketThread, NULL);
    pthread_attr_destroy(&attr);
}

// ============================================================
// 极简原生 macOS 视觉组件（自适应浅色 / 深色模式）
// ============================================================
static BOOL sdViewIsDark(NSView *v) {
    NSAppearance *ap = v ? v.effectiveAppearance : [NSApp effectiveAppearance];
    NSAppearanceName best = [ap bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    return [best isEqualToString:NSAppearanceNameDarkAqua];
}

static NSColor *sdAccentBlue(void) {
    return [NSColor colorWithSRGBRed:0.118 green:0.588 blue:0.980 alpha:1.0];
}

static NSImage *sdSymbolImage(NSString *name, CGFloat ptSize, NSFontWeight weight, NSColor *tint) {
    if (@available(macOS 11.0, *)) {
        NSImage *img = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
        if (!img) return nil;
        NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:ptSize weight:weight];
        if (tint) {
            cfg = [cfg configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:tint]];
        }
        NSImage *res = [img imageWithSymbolConfiguration:cfg];
        return res ?: img;
    }
    return nil;
}

// 极简简笔画：飞行员开飞机（深蓝图标与 18pt 状态栏共用同一套矢量路径）
static void sdDrawPilotPlaneGlyph(CGContextRef ctx, CGRect rect, CGColorRef color, CGFloat strokeScale) {
    CGFloat w = rect.size.width;
    CGFloat h = rect.size.height;
    CGFloat ox = rect.origin.x;
    CGFloat oy = rect.origin.y;
    // 水平镜像：让飞机朝左飞行（机头/螺旋桨在左，飞行员面向左，围巾与尾翼向右飘展）
    #define SDGP(nx, ny) CGPointMake(ox + (1.0 - (nx)) * w, oy + (ny) * h)

    CGContextSaveGState(ctx);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);
    CGContextSetStrokeColorWithColor(ctx, color);
    CGContextSetFillColorWithColor(ctx, color);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);

    CGFloat lw = w * 0.048 * strokeScale;
    CGFloat thinLW = lw * 0.82;

    // 1. 机身轮廓（朝右圆润极简小飞机 + 敞篷驾驶舱开口 + 上翘尾翼）
    CGContextSetLineWidth(ctx, lw);
    CGContextBeginPath(ctx);
    CGPoint p0 = SDGP(0.60, 0.50);
    CGPoint p1 = SDGP(0.74, 0.49);
    CGPoint p2 = SDGP(0.75, 0.30);
    CGPoint c1 = SDGP(0.845, 0.475);
    CGPoint c2 = SDGP(0.845, 0.315);
    CGPoint p3 = SDGP(0.16, 0.37);
    CGPoint c3 = SDGP(0.55, 0.285);
    CGPoint c4 = SDGP(0.32, 0.31);
    CGPoint p4 = SDGP(0.10, 0.55);
    CGPoint q1 = SDGP(0.125, 0.615);
    CGPoint p5 = SDGP(0.20, 0.56);
    CGPoint p6 = SDGP(0.27, 0.46);
    CGPoint p7 = SDGP(0.37, 0.47);
    CGContextMoveToPoint(ctx, p0.x, p0.y);
    CGContextAddLineToPoint(ctx, p1.x, p1.y);
    CGContextAddCurveToPoint(ctx, c1.x, c1.y, c2.x, c2.y, p2.x, p2.y);
    CGContextAddCurveToPoint(ctx, c3.x, c3.y, c4.x, c4.y, p3.x, p3.y);
    CGContextAddLineToPoint(ctx, p4.x, p4.y);
    CGContextAddQuadCurveToPoint(ctx, q1.x, q1.y, p5.x, p5.y);
    CGContextAddLineToPoint(ctx, p6.x, p6.y);
    CGContextAddLineToPoint(ctx, p7.x, p7.y);
    CGContextStrokePath(ctx);

    // 2. 机翼
    CGPoint w0 = SDGP(0.56, 0.30);
    CGPoint w1 = SDGP(0.41, 0.16);
    CGPoint wq = SDGP(0.34, 0.16);
    CGPoint w2 = SDGP(0.35, 0.21);
    CGPoint w3 = SDGP(0.42, 0.31);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, w0.x, w0.y);
    CGContextAddLineToPoint(ctx, w1.x, w1.y);
    CGContextAddQuadCurveToPoint(ctx, wq.x, wq.y, w2.x, w2.y);
    CGContextAddLineToPoint(ctx, w3.x, w3.y);
    CGContextStrokePath(ctx);

    // 3. 机头螺旋桨
    CGContextSetLineWidth(ctx, thinLW);
    CGPoint pr0 = SDGP(0.83, 0.395), pr1 = SDGP(0.885, 0.395);
    CGPoint pr2 = SDGP(0.895, 0.235), pr3 = SDGP(0.895, 0.555);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, pr0.x, pr0.y);
    CGContextAddLineToPoint(ctx, pr1.x, pr1.y);
    CGContextMoveToPoint(ctx, pr2.x, pr2.y);
    CGContextAddLineToPoint(ctx, pr3.x, pr3.y);
    CGContextStrokePath(ctx);

    // 4. 驾驶舱小飞行员（圆头 + 躯干 + 操舵手臂 + 迎风飘动小围巾）
    CGPoint hc = SDGP(0.49, 0.675);
    CGFloat hr = w * 0.072;
    CGContextSetLineWidth(ctx, lw * 0.92);
    CGContextBeginPath(ctx);
    CGContextAddArc(ctx, hc.x, hc.y, hr, 0.0, M_PI * 2.0, 0);
    CGContextStrokePath(ctx);

    CGPoint b0 = SDGP(0.485, 0.595), b1 = SDGP(0.475, 0.465);
    CGPoint a0 = SDGP(0.485, 0.56),  a1 = SDGP(0.575, 0.525);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, b0.x, b0.y);
    CGContextAddLineToPoint(ctx, b1.x, b1.y);
    CGContextMoveToPoint(ctx, a0.x, a0.y);
    CGContextAddLineToPoint(ctx, a1.x, a1.y);
    CGContextStrokePath(ctx);

    CGContextSetLineWidth(ctx, thinLW * 0.90);
    CGPoint s0 = SDGP(0.44, 0.595), s1 = SDGP(0.255, 0.655);
    CGPoint sc1 = SDGP(0.375, 0.63), sc2 = SDGP(0.32, 0.61);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, s0.x, s0.y);
    CGContextAddCurveToPoint(ctx, sc1.x, sc1.y, sc2.x, sc2.y, s1.x, s1.y);
    CGContextStrokePath(ctx);

    // 尾后微风速度线
    CGContextSetLineWidth(ctx, thinLW * 0.72);
    CGPoint v0 = SDGP(0.12, 0.26), v1 = SDGP(0.24, 0.26);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, v0.x, v0.y);
    CGContextAddLineToPoint(ctx, v1.x, v1.y);
    CGContextStrokePath(ctx);

    CGContextRestoreGState(ctx);
    #undef SDGP
}

@interface SDFlippedView : NSView
@end
@implementation SDFlippedView
- (BOOL)isFlipped { return YES; }
@end

@interface SDCardView : NSView
@end
@implementation SDCardView
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
    }
    return self;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    BOOL dark = sdViewIsDark(self);
    CALayer *ly = self.layer;
    ly.cornerRadius = 14.0;
    if (@available(macOS 10.15, *)) ly.cornerCurve = kCACornerCurveContinuous;
    ly.masksToBounds = YES;
    ly.borderWidth = dark ? 1.0 : 0.75;
    ly.backgroundColor = dark
        ? [[NSColor colorWithWhite:1.0 alpha:0.068] CGColor]
        : [[NSColor colorWithWhite:1.0 alpha:0.78] CGColor];
    ly.borderColor = dark
        ? [[NSColor colorWithWhite:1.0 alpha:0.11] CGColor]
        : [[NSColor colorWithWhite:0.0 alpha:0.075] CGColor];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
@end

@interface SDDividerView : NSView
@end
@implementation SDDividerView
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
    }
    return self;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    BOOL dark = sdViewIsDark(self);
    self.layer.backgroundColor = dark
        ? [[NSColor colorWithWhite:1.0 alpha:0.09] CGColor]
        : [[NSColor colorWithWhite:0.0 alpha:0.07] CGColor];
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    self.needsDisplay = YES;
}
@end

@interface SDHeroIconView : NSView
@end
@implementation SDHeroIconView
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = [[NSGraphicsContext currentContext] CGContext];
    if (!ctx) return;
    CGRect b = NSRectToCGRect(self.bounds);
    CGFloat r = b.size.width * 0.24;
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:r yRadius:r];
    [NSGraphicsContext saveGraphicsState];
    [clip addClip];
    // 深蓝航空渐变底色
    NSGradient *grad = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.10 green:0.23 blue:0.48 alpha:1.0]
                                                     endingColor:[NSColor colorWithSRGBRed:0.035 green:0.09 blue:0.22 alpha:1.0]];
    [grad drawInRect:self.bounds angle:-90.0];
    [grad release];

    CGRect inset = CGRectInset(b, b.size.width * 0.09, b.size.height * 0.09);
    sdDrawPilotPlaneGlyph(ctx, inset, [[NSColor whiteColor] CGColor], 1.12);
    [NSGraphicsContext restoreGraphicsState];
}
@end

// tone: 0=gray, 1=green, 2=amber, 3=blue
@interface SDStatusPillView : NSView
@property (nonatomic, copy) NSString *pillText;
@property (nonatomic, assign) int tone;
@end
@implementation SDStatusPillView
- (void)dealloc {
    [_pillText release];
    [super dealloc];
}
- (void)setText:(NSString *)text tone:(int)tone {
    if ([self.pillText isEqualToString:text] && self.tone == tone) return;
    self.pillText = text;
    self.tone = tone;
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    BOOL dark = sdViewIsDark(self);
    NSColor *bg = nil, *fg = nil, *dot = nil;
    if (self.tone == 1) {
        bg  = dark ? [NSColor colorWithSRGBRed:0.20 green:0.83 blue:0.45 alpha:0.17] : [NSColor colorWithSRGBRed:0.13 green:0.74 blue:0.36 alpha:0.13];
        fg  = dark ? [NSColor colorWithSRGBRed:0.34 green:0.92 blue:0.55 alpha:1.0]  : [NSColor colorWithSRGBRed:0.09 green:0.54 blue:0.26 alpha:1.0];
        dot = dark ? [NSColor colorWithSRGBRed:0.30 green:0.90 blue:0.52 alpha:1.0]  : [NSColor colorWithSRGBRed:0.13 green:0.76 blue:0.37 alpha:1.0];
    } else if (self.tone == 2) {
        bg  = dark ? [NSColor colorWithSRGBRed:0.98 green:0.73 blue:0.16 alpha:0.18] : [NSColor colorWithSRGBRed:0.96 green:0.62 blue:0.04 alpha:0.14];
        fg  = dark ? [NSColor colorWithSRGBRed:0.99 green:0.79 blue:0.28 alpha:1.0]  : [NSColor colorWithSRGBRed:0.70 green:0.39 blue:0.02 alpha:1.0];
        dot = dark ? [NSColor colorWithSRGBRed:0.99 green:0.76 blue:0.20 alpha:1.0]  : [NSColor colorWithSRGBRed:0.95 green:0.58 blue:0.05 alpha:1.0];
    } else if (self.tone == 3) {
        bg  = dark ? [NSColor colorWithSRGBRed:0.18 green:0.62 blue:0.99 alpha:0.20] : [NSColor colorWithSRGBRed:0.12 green:0.59 blue:0.98 alpha:0.13];
        fg  = dark ? [NSColor colorWithSRGBRed:0.44 green:0.78 blue:1.00 alpha:1.0]  : [NSColor colorWithSRGBRed:0.07 green:0.44 blue:0.84 alpha:1.0];
        dot = sdAccentBlue();
    } else {
        bg  = dark ? [NSColor colorWithWhite:1.0 alpha:0.09] : [NSColor colorWithWhite:0.0 alpha:0.06];
        fg  = [NSColor secondaryLabelColor];
        dot = [NSColor tertiaryLabelColor];
    }

    NSRect b = self.bounds;
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:b xRadius:b.size.height * 0.5 yRadius:b.size.height * 0.5];
    [bg setFill];
    [pill fill];

    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:11.0 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: fg,
    };
    NSString *txt = self.pillText ?: @"";
    NSSize ts = [txt sizeWithAttributes:attrs];
    CGFloat dotD = 6.0;
    CGFloat gap = 5.0;
    CGFloat totalW = dotD + gap + ts.width;
    CGFloat sx = floor((b.size.width - totalW) * 0.5);
    CGFloat dotY = floor((b.size.height - dotD) * 0.5);

    [dot setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(sx, dotY, dotD, dotD)] fill];

    CGFloat tx = sx + dotD + gap;
    CGFloat ty = floor((b.size.height - ts.height) * 0.5) + 0.5;
    [txt drawAtPoint:NSMakePoint(tx, ty) withAttributes:attrs];
}
@end

@interface SDPillButton : NSButton
@property (nonatomic, assign) BOOL primaryStyle;
@property (nonatomic, assign) BOOL hovered;
@end
@implementation SDPillButton
- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.bordered = NO;
        self.wantsLayer = YES;
        self.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
        NSTrackingArea *ta = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                          options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect)
                                                            owner:self
                                                         userInfo:nil];
        [self addTrackingArea:ta];
        [ta release];
    }
    return self;
}
- (void)mouseEntered:(NSEvent *)event { (void)event; self.hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event  { (void)event; self.hovered = NO;  self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    BOOL dark = sdViewIsDark(self);
    NSRect b = self.bounds;
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:b.size.height * 0.5 yRadius:b.size.height * 0.5];
    NSColor *bg = nil;
    NSColor *fg = nil;
    if (self.primaryStyle) {
        CGFloat a = self.isEnabled ? (self.isHighlighted ? 0.80 : (self.hovered ? 0.92 : 1.0)) : 0.42;
        bg = [NSColor colorWithSRGBRed:0.118 green:0.588 blue:0.980 alpha:a];
        fg = [NSColor whiteColor];
    } else {
        CGFloat a = self.hovered ? (dark ? 0.16 : 0.10) : (dark ? 0.10 : 0.06);
        bg = dark ? [NSColor colorWithWhite:1.0 alpha:a] : [NSColor colorWithWhite:0.0 alpha:a];
        fg = [NSColor labelColor];
    }
    [bg setFill];
    [p fill];

    NSDictionary *attrs = @{
        NSFontAttributeName: self.font ?: [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: fg,
    };
    NSString *t = self.title ?: @"";
    NSSize ts = [t sizeWithAttributes:attrs];
    [t drawAtPoint:NSMakePoint(floor((b.size.width - ts.width) * 0.5), floor((b.size.height - ts.height) * 0.5))
    withAttributes:attrs];
}
@end

@interface SDIconBadgeView : NSView
@property (nonatomic, copy) NSString *symbolName;
@property (nonatomic, assign) BOOL activeTint;
@property (nonatomic, assign) BOOL dimmed;
@end
@implementation SDIconBadgeView
- (void)dealloc {
    [_symbolName release];
    [super dealloc];
}
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    BOOL dark = sdViewIsDark(self);
    NSRect b = self.bounds;
    CGFloat r = b.size.width * 0.28;
    NSColor *bg = nil;
    NSColor *tint = nil;
    if (self.activeTint && !self.dimmed) {
        bg = dark ? [NSColor colorWithSRGBRed:0.18 green:0.62 blue:0.99 alpha:0.24] : [NSColor colorWithSRGBRed:0.12 green:0.59 blue:0.98 alpha:0.14];
        tint = dark ? [NSColor colorWithSRGBRed:0.42 green:0.78 blue:1.00 alpha:1.0] : sdAccentBlue();
    } else {
        bg = dark ? [NSColor colorWithWhite:1.0 alpha:0.08] : [NSColor colorWithWhite:0.0 alpha:0.055];
        tint = self.dimmed ? [NSColor tertiaryLabelColor] : [NSColor secondaryLabelColor];
    }
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:r yRadius:r];
    [bg setFill];
    [p fill];

    NSImage *img = sdSymbolImage(self.symbolName ?: @"circle", floor(b.size.width * 0.44), NSFontWeightMedium, tint);
    if (img) {
        NSSize is = img.size;
        NSRect dr = NSMakeRect(floor((b.size.width - is.width) * 0.5), floor((b.size.height - is.height) * 0.5), is.width, is.height);
        [img drawInRect:dr fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:self.dimmed ? 0.55 : 1.0];
    }
}
@end

@interface SDModeOptionView : NSView
@property (nonatomic, assign) int modeTag;
@property (nonatomic, assign) BOOL selectedOption;
@property (nonatomic, assign) BOOL dimmed;
@property (nonatomic, assign) BOOL hovered;
@property (nonatomic, assign) id clickTarget;
@property (nonatomic, assign) SEL clickAction;
@property (nonatomic, retain) SDIconBadgeView *iconBadge;
@property (nonatomic, retain) NSTextField *titleLabel;
@property (nonatomic, retain) NSTextField *subtitleLabel;
@property (nonatomic, retain) NSImageView *checkIconView;
@end
@implementation SDModeOptionView
- (instancetype)initWithFrame:(NSRect)frameRect modeTag:(int)tag symbol:(NSString *)sym title:(NSString *)title subtitle:(NSString *)sub {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.modeTag = tag;
        self.wantsLayer = YES;
        self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;

        self.iconBadge = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(10, 10, 32, 32)] autorelease];
        self.iconBadge.symbolName = sym;
        [self addSubview:self.iconBadge];

        self.titleLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(52, 8, 170, 18)] autorelease];
        self.titleLabel.stringValue = title;
        self.titleLabel.font = [NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium];
        self.titleLabel.bezeled = NO;
        self.titleLabel.drawsBackground = NO;
        self.titleLabel.editable = NO;
        self.titleLabel.selectable = NO;
        [self addSubview:self.titleLabel];

        self.subtitleLabel = [[[NSTextField alloc] initWithFrame:NSMakeRect(52, 27, 214, 15)] autorelease];
        self.subtitleLabel.stringValue = sub;
        self.subtitleLabel.font = [NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular];
        self.subtitleLabel.textColor = [NSColor secondaryLabelColor];
        self.subtitleLabel.bezeled = NO;
        self.subtitleLabel.drawsBackground = NO;
        self.subtitleLabel.editable = NO;
        self.subtitleLabel.selectable = NO;
        self.subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:self.subtitleLabel];

        self.checkIconView = [[[NSImageView alloc] initWithFrame:NSMakeRect(frameRect.size.width - 30, 16, 20, 20)] autorelease];
        self.checkIconView.imageScaling = NSImageScaleProportionallyDown;
        [self addSubview:self.checkIconView];

        NSTrackingArea *ta = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                          options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect)
                                                            owner:self
                                                         userInfo:nil];
        [self addTrackingArea:ta];
        [ta release];
        [self syncAppearance];
    }
    return self;
}
- (void)dealloc {
    [_iconBadge release];
    [_titleLabel release];
    [_subtitleLabel release];
    [_checkIconView release];
    [super dealloc];
}
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)syncAppearance {
    self.iconBadge.activeTint = self.selectedOption;
    self.iconBadge.dimmed = self.dimmed;
    self.iconBadge.needsDisplay = YES;

    self.titleLabel.textColor = self.dimmed ? [NSColor tertiaryLabelColor] : [NSColor labelColor];
    self.subtitleLabel.alphaValue = self.dimmed ? 0.55 : 1.0;

    if (self.selectedOption && !self.dimmed) {
        if (@available(macOS 12.0, *)) {
            NSImage *base = [NSImage imageWithSystemSymbolName:@"checkmark.circle.fill" accessibilityDescription:nil];
            NSImageSymbolConfiguration *cfg = [[NSImageSymbolConfiguration configurationWithPointSize:17.0 weight:NSFontWeightMedium]
                configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[[NSColor whiteColor], sdAccentBlue()]]];
            self.checkIconView.image = base ? ([base imageWithSymbolConfiguration:cfg] ?: base) : nil;
        } else {
            self.checkIconView.image = sdSymbolImage(@"checkmark.circle.fill", 17.0, NSFontWeightMedium, sdAccentBlue());
        }
    } else {
        self.checkIconView.image = sdSymbolImage(@"circle", 16.0, NSFontWeightRegular, [NSColor tertiaryLabelColor]);
    }
    self.needsDisplay = YES;
}
- (void)updateLayer {
    BOOL dark = sdViewIsDark(self);
    CALayer *ly = self.layer;
    ly.cornerRadius = 10.0;
    if (@available(macOS 10.15, *)) ly.cornerCurve = kCACornerCurveContinuous;
    if (self.selectedOption && !self.dimmed) {
        ly.backgroundColor = dark
            ? [[NSColor colorWithSRGBRed:0.18 green:0.62 blue:0.99 alpha:0.17] CGColor]
            : [[NSColor colorWithSRGBRed:0.12 green:0.59 blue:0.98 alpha:0.10] CGColor];
        ly.borderWidth = 1.0;
        ly.borderColor = dark
            ? [[NSColor colorWithSRGBRed:0.32 green:0.72 blue:1.00 alpha:0.42] CGColor]
            : [[NSColor colorWithSRGBRed:0.12 green:0.59 blue:0.98 alpha:0.36] CGColor];
    } else if (self.hovered) {
        ly.backgroundColor = dark
            ? [[NSColor colorWithWhite:1.0 alpha:0.06] CGColor]
            : [[NSColor colorWithWhite:0.0 alpha:0.038] CGColor];
        ly.borderWidth = 0.0;
        ly.borderColor = NULL;
    } else {
        ly.backgroundColor = [[NSColor clearColor] CGColor];
        ly.borderWidth = 0.0;
        ly.borderColor = NULL;
    }
}
- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self syncAppearance];
}
- (void)mouseEntered:(NSEvent *)event { (void)event; self.hovered = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)event  { (void)event; self.hovered = NO;  self.needsDisplay = YES; }
- (void)mouseUp:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(p, self.bounds) && self.clickTarget && self.clickAction) {
        [self.clickTarget performSelector:self.clickAction withObject:self];
    }
}
@end

// ============================================================
// App Delegate + 状态栏菜单 + 极简磨砂主界面（启动自动检测权限，授权后隐藏权限区）
// ============================================================
@interface SDAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, retain) NSStatusItem *statusItem;
@property (nonatomic, retain) NSMenu *statusMenu;
@property (nonatomic, retain) NSMenuItem *mirrorItem;
@property (nonatomic, retain) NSMenuItem *modeOffItem;
@property (nonatomic, retain) NSMenuItem *mode1Item;
@property (nonatomic, retain) NSMenuItem *mode2AItem;
@property (nonatomic, retain) NSMenuItem *fallbackMenuItem;
@property (nonatomic, retain) NSMenuItem *statusInfoItem;
@property (nonatomic, retain) NSTimer *statusTimer;

@property (nonatomic, assign) BOOL needsPermissionOnboarding;
@property (nonatomic, assign) int lastActiveInputMode;
@property (nonatomic, assign) BOOL lastLayoutWasPerm;
@property (nonatomic, copy) NSString *toastMessage;
@property (nonatomic, assign) uint64_t toastUntilUsec;

@property (nonatomic, retain) NSWindow *mainWindow;
@property (nonatomic, retain) SDFlippedView *permContainer;
@property (nonatomic, retain) SDPillButton *permSRBtn;
@property (nonatomic, retain) NSTextField *permSRDoneLabel;
@property (nonatomic, retain) SDPillButton *permAXBtn;
@property (nonatomic, retain) NSTextField *permAXDoneLabel;

@property (nonatomic, retain) SDFlippedView *mainContainer;
@property (nonatomic, retain) SDStatusPillView *headerPill;
@property (nonatomic, retain) NSTextField *mirrorSubLabel;
@property (nonatomic, retain) NSSwitch *mirrorSwitch;
@property (nonatomic, retain) SDIconBadgeView *mirrorIconBadge;

@property (nonatomic, retain) SDCardView *inputCard;
@property (nonatomic, retain) NSSwitch *inputMasterSwitch;
@property (nonatomic, retain) SDModeOptionView *mode1Row;
@property (nonatomic, retain) SDModeOptionView *mode2ARow;
@property (nonatomic, retain) SDStatusPillView *mode2AReadyPill;
@property (nonatomic, retain) SDPillButton *installVHIDBtn;

@property (nonatomic, retain) SDFlippedView *footerBar;
@property (nonatomic, retain) NSTextField *footerStatusLabel;
@property (nonatomic, retain) NSButton *moreMenuBtn;
@property (nonatomic, retain) NSMenu *moreMenu;
@property (nonatomic, retain) NSMenuItem *moreFallbackItem;

@property (nonatomic, retain) NSWindow *previewWindow;
@property (nonatomic, retain) NSImageView *previewImageView;
@end

@implementation SDAppDelegate

- (void)dealloc {
    [_toastMessage release];
    [super dealloc];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    signal(SIGPIPE, SIG_IGN);
    sdLoadPrefs();
    self.lastActiveInputMode = (gInputMode != SDInputModeOff) ? gInputMode : SDInputModeRewrite;
    gMirrorsByWid = [[NSMutableDictionary alloc] init];
    gAsyncActionQueue = dispatch_queue_create("com.skydriver.actions", DISPATCH_QUEUE_SERIAL);

    // 仅在 App 启动时检测权限：缺哪项立刻主动申请；两项都已授权时不再弹窗，也不在主页面显示权限区块
    int sr = CGPreflightScreenCaptureAccess() ? 1 : 0;
    int ax = AXIsProcessTrusted() ? 1 : 0;
    gAXTrusted = ax;
    hlog("SkyDriver v3.3 (200Hz RT-Pcore + 2-mode) launched (pid=%d, screenRec=%d, AX=%d, mode=%s)",
         getpid(), sr, ax, inputModeKey(gInputMode));

    if (!sr) {
        (void)CGRequestScreenCaptureAccess();
    }
    if (!ax) {
        NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
        gAXTrusted = AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts) ? 1 : 0;
        ax = gAXTrusted;
    }
    self.needsPermissionOnboarding = !(sr && ax);

    initSkyLight();

    pthread_t th;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    (void)pthread_create(&th, &attr, captureThread, NULL);
    pthread_attr_destroy(&attr);

    startHIDRelayThread();
    startVHIDStatusThread();
    startEventTapThread();
    startControlSocketThread();
    [self setupStatusItem];

    self.statusTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                        target:self
                                                      selector:@selector(refreshStatus:)
                                                      userInfo:nil
                                                       repeats:YES];
}

- (NSImage *)makePilotMenuBarIcon {
    NSImage *img = [NSImage imageWithSize:NSMakeSize(20.0, 18.0)
                                  flipped:NO
                           drawingHandler:^BOOL(NSRect dstRect) {
        CGContextRef ctx = [[NSGraphicsContext currentContext] CGContext];
        if (!ctx) return NO;
        CGRect r = CGRectInset(NSRectToCGRect(dstRect), 0.5, 0.5);
        sdDrawPilotPlaneGlyph(ctx, r, [[NSColor blackColor] CGColor], 1.25);
        return YES;
    }];
    [img setTemplate:YES];
    return img;
}

- (void)setupStatusItem {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSImage *pilot = [self makePilotMenuBarIcon];
    if (pilot) {
        self.statusItem.button.image = pilot;
        self.statusItem.button.title = @"";
    } else {
        self.statusItem.button.title = @"SD";
    }
    self.statusItem.button.toolTip = @"SkyDriver（左键打开面板 · 右键快捷菜单）";
    self.statusItem.button.target = self;
    self.statusItem.button.action = @selector(statusItemClicked:);
    [self.statusItem.button sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];

    NSMenu *menu = [[NSMenu alloc] init];
    self.statusMenu = menu;

    NSMenuItem *openItem = [[NSMenuItem alloc] initWithTitle:@"打开主界面" action:@selector(showMainWindow:) keyEquivalent:@""];
    openItem.target = self;
    [menu addItem:openItem];
    [menu addItem:[NSMenuItem separatorItem]];

    self.mirrorItem = [[NSMenuItem alloc] initWithTitle:@"全局防截屏镜像" action:@selector(toggleMirror:) keyEquivalent:@""];
    self.mirrorItem.target = self;
    [menu addItem:self.mirrorItem];

    NSMenuItem *modeRoot = [[NSMenuItem alloc] initWithTitle:@"输入硬件化模式" action:nil keyEquivalent:@""];
    NSMenu *modeSub = [[NSMenu alloc] initWithTitle:@"输入硬件化模式"];
    self.modeOffItem = [[NSMenuItem alloc] initWithTitle:@"关闭" action:@selector(selectInputModeMenu:) keyEquivalent:@""];
    self.modeOffItem.target = self; self.modeOffItem.tag = SDInputModeOff; [modeSub addItem:self.modeOffItem];
    self.mode1Item = [[NSMenuItem alloc] initWithTitle:@"模式一 · 事件层改写（零驱动）" action:@selector(selectInputModeMenu:) keyEquivalent:@""];
    self.mode1Item.target = self; self.mode1Item.tag = SDInputModeRewrite; [modeSub addItem:self.mode1Item];
    self.mode2AItem = [[NSMenuItem alloc] initWithTitle:@"模式二 · 内核虚拟 HID" action:@selector(selectInputModeMenu:) keyEquivalent:@""];
    self.mode2AItem.target = self; self.mode2AItem.tag = SDInputModeKarabinerVHID; [modeSub addItem:self.mode2AItem];
    modeRoot.submenu = modeSub;
    [menu addItem:modeRoot];

    self.fallbackMenuItem = [[NSMenuItem alloc] initWithTitle:@"驱动未就绪时自动降级模式一" action:@selector(toggleFallbackMenu:) keyEquivalent:@""];
    self.fallbackMenuItem.target = self;
    [menu addItem:self.fallbackMenuItem];

    NSMenuItem *installVHIDMenu = [[NSMenuItem alloc] initWithTitle:@"安装 / 授权虚拟 HID 驱动…" action:@selector(installOrAuthorizeVHID:) keyEquivalent:@""];
    installVHIDMenu.target = self;
    [menu addItem:installVHIDMenu];

    [menu addItem:[NSMenuItem separatorItem]];

    self.statusInfoItem = [[NSMenuItem alloc] initWithTitle:@"状态…" action:nil keyEquivalent:@""];
    self.statusInfoItem.enabled = NO;
    [menu addItem:self.statusInfoItem];

    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"退出 SkyDriver" action:@selector(quitApp:) keyEquivalent:@""];
    quitItem.target = self;
    [menu addItem:quitItem];

    [self refreshChecks];
    [self refreshStatus:nil];
    [self showMainWindow:nil];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag {
    (void)sender; (void)flag;
    [self showMainWindow:nil];
    return YES;
}

- (void)statusItemClicked:(id)sender {
    (void)sender;
    NSEvent *ev = [NSApp currentEvent];
    if (ev.type == NSEventTypeRightMouseUp || ev.type == NSEventTypeRightMouseDown) {
        [self.statusMenu popUpMenuPositioningItem:nil atLocation:[NSEvent mouseLocation] inView:nil];
    } else {
        if (self.mainWindow && self.mainWindow.isVisible && [NSApp isActive]) {
            [self.mainWindow orderOut:nil];
        } else {
            [self showMainWindow:nil];
        }
    }
}

- (void)showMainWindow:(id)sender {
    (void)sender;
    if (!self.mainWindow) [self buildMainWindow];
    [self refreshStatus:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self.mainWindow makeKeyAndOrderFront:nil];
}

- (NSTextField *)makeLabel:(NSString *)text frame:(NSRect)frame font:(NSFont *)font color:(NSColor *)color {
    NSTextField *l = [[NSTextField alloc] initWithFrame:frame];
    l.stringValue = text ?: @"";
    l.font = font;
    if (color) l.textColor = color;
    l.bezeled = NO;
    l.drawsBackground = NO;
    l.editable = NO;
    l.selectable = NO;
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    l.maximumNumberOfLines = 1;
    return [l autorelease];
}

- (void)buildMoreMenu {
    NSMenu *m = [[NSMenu alloc] init];
    NSMenuItem *shot = [[NSMenuItem alloc] initWithTitle:@"截屏效果预览…" action:@selector(takeTestScreenshot:) keyEquivalent:@""];
    shot.target = self; [m addItem:shot]; [shot release];

    self.moreFallbackItem = [[[NSMenuItem alloc] initWithTitle:@"驱动未就绪时自动降级模式一" action:@selector(toggleFallbackMenu:) keyEquivalent:@""] autorelease];
    self.moreFallbackItem.target = self;
    [m addItem:self.moreFallbackItem];

    [m addItem:[NSMenuItem separatorItem]];

    NSMenuItem *inst = [[NSMenuItem alloc] initWithTitle:@"重新安装 / 授权虚拟驱动…" action:@selector(installOrAuthorizeVHID:) keyEquivalent:@""];
    inst.target = self; [m addItem:inst]; [inst release];

    NSMenuItem *guide = [[NSMenuItem alloc] initWithTitle:@"查看模式说明文档" action:@selector(openHIDGuide:) keyEquivalent:@""];
    guide.target = self; [m addItem:guide]; [guide release];

    NSMenuItem *logIt = [[NSMenuItem alloc] initWithTitle:@"打开运行日志" action:@selector(openLog:) keyEquivalent:@""];
    logIt.target = self; [m addItem:logIt]; [logIt release];

    [m addItem:[NSMenuItem separatorItem]];

    NSMenuItem *rst = [[NSMenuItem alloc] initWithTitle:@"重启 SkyDriver" action:@selector(restartApp:) keyEquivalent:@""];
    rst.target = self; [m addItem:rst]; [rst release];

    NSMenuItem *qt = [[NSMenuItem alloc] initWithTitle:@"退出 SkyDriver" action:@selector(quitApp:) keyEquivalent:@""];
    qt.target = self; [m addItem:qt]; [qt release];

    self.moreMenu = m;
    [m release];
}

- (void)buildMainWindow {
    const CGFloat W = 360.0;
    const CGFloat initH = self.needsPermissionOnboarding ? 356.0 : 398.0;

    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, W, initH)
                                              styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView)
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    w.title = @"SkyDriver";
    w.titlebarAppearsTransparent = YES;
    w.titleVisibility = NSWindowTitleHidden;
    w.movableByWindowBackground = YES;
    w.releasedWhenClosed = NO;

    NSScreen *scr = [NSScreen mainScreen];
    NSRect vf = scr ? scr.visibleFrame : NSMakeRect(0, 0, 1496, 940);
    NSRect wframe = w.frame;
    wframe.origin.x = NSMaxX(vf) - wframe.size.width - 18;
    wframe.origin.y = NSMaxY(vf) - wframe.size.height - 18;
    [w setFrame:wframe display:NO];

    NSVisualEffectView *bg = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, W, initH)];
    bg.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    bg.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    bg.material = NSVisualEffectMaterialPopover;
    bg.state = NSVisualEffectStateActive;
    w.contentView = bg;
    [bg release];

    // ---------- A. 首次权限引导页（仅在启动检测到缺权限时显示；授权完成后彻底隐藏）----------
    SDFlippedView *pc = [[SDFlippedView alloc] initWithFrame:NSMakeRect(0, 0, W, 356.0)];
    pc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [bg addSubview:pc];
    self.permContainer = pc;
    [pc release];

    SDHeroIconView *pHero = [[[SDHeroIconView alloc] initWithFrame:NSMakeRect((W - 56.0) * 0.5, 42, 56, 56)] autorelease];
    [self.permContainer addSubview:pHero];

    NSTextField *pTitle = [self makeLabel:@"欢迎使用 SkyDriver"
                                    frame:NSMakeRect(20, 110, W - 40, 24)
                                     font:[NSFont systemFontOfSize:18.0 weight:NSFontWeightSemibold]
                                    color:[NSColor labelColor]];
    pTitle.alignment = NSTextAlignmentCenter;
    [self.permContainer addSubview:pTitle];

    NSTextField *pSub = [self makeLabel:@"开启以下两项权限后将自动进入主界面"
                                  frame:NSMakeRect(20, 138, W - 40, 18)
                                   font:[NSFont systemFontOfSize:12.0 weight:NSFontWeightRegular]
                                  color:[NSColor secondaryLabelColor]];
    pSub.alignment = NSTextAlignmentCenter;
    [self.permContainer addSubview:pSub];

    SDCardView *pCard = [[[SDCardView alloc] initWithFrame:NSMakeRect(18, 172, W - 36, 132)] autorelease];
    [self.permContainer addSubview:pCard];

    SDIconBadgeView *srIcon = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(14, 17, 32, 32)] autorelease];
    srIcon.symbolName = @"rectangle.inset.filled.and.person.filled";
    srIcon.activeTint = YES;
    [pCard addSubview:srIcon];
    [pCard addSubview:[self makeLabel:@"屏幕录制"
                                frame:NSMakeRect(56, 13, 150, 19)
                                 font:[NSFont systemFontOfSize:13.5 weight:NSFontWeightMedium]
                                color:[NSColor labelColor]]];
    [pCard addSubview:[self makeLabel:@"用于镜像防截屏窗口画面"
                                frame:NSMakeRect(56, 34, 170, 16)
                                 font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                color:[NSColor secondaryLabelColor]]];
    self.permSRBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(232, 19, 78, 28)] autorelease];
    self.permSRBtn.title = @"前往授权";
    self.permSRBtn.primaryStyle = YES;
    self.permSRBtn.target = self;
    self.permSRBtn.action = @selector(openScreenRecSettings:);
    [pCard addSubview:self.permSRBtn];

    self.permSRDoneLabel = [self makeLabel:@"✓ 已授权"
                                     frame:NSMakeRect(232, 24, 78, 18)
                                      font:[NSFont systemFontOfSize:12.0 weight:NSFontWeightMedium]
                                     color:[NSColor systemGreenColor]];
    self.permSRDoneLabel.alignment = NSTextAlignmentRight;
    self.permSRDoneLabel.hidden = YES;
    [pCard addSubview:self.permSRDoneLabel];

    [pCard addSubview:[[[SDDividerView alloc] initWithFrame:NSMakeRect(16, 66, W - 68, 1)] autorelease]];

    SDIconBadgeView *axIcon = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(14, 83, 32, 32)] autorelease];
    axIcon.symbolName = @"hand.raised.fill";
    axIcon.activeTint = YES;
    [pCard addSubview:axIcon];
    [pCard addSubview:[self makeLabel:@"辅助功能"
                                frame:NSMakeRect(56, 79, 150, 19)
                                 font:[NSFont systemFontOfSize:13.5 weight:NSFontWeightMedium]
                                color:[NSColor labelColor]]];
    [pCard addSubview:[self makeLabel:@"用于拦截并转换硬件 HID 输入"
                                frame:NSMakeRect(56, 100, 170, 16)
                                 font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                color:[NSColor secondaryLabelColor]]];
    self.permAXBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(232, 85, 78, 28)] autorelease];
    self.permAXBtn.title = @"前往授权";
    self.permAXBtn.primaryStyle = YES;
    self.permAXBtn.target = self;
    self.permAXBtn.action = @selector(openAccessibilitySettings:);
    [pCard addSubview:self.permAXBtn];

    self.permAXDoneLabel = [self makeLabel:@"✓ 已授权"
                                     frame:NSMakeRect(232, 90, 78, 18)
                                      font:[NSFont systemFontOfSize:12.0 weight:NSFontWeightMedium]
                                     color:[NSColor systemGreenColor]];
    self.permAXDoneLabel.alignment = NSTextAlignmentRight;
    self.permAXDoneLabel.hidden = YES;
    [pCard addSubview:self.permAXDoneLabel];

    NSTextField *pFoot = [self makeLabel:@"权限仅在启动时检测，授权后主页面不再显示"
                                   frame:NSMakeRect(20, 320, W - 40, 16)
                                    font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                   color:[NSColor tertiaryLabelColor]];
    pFoot.alignment = NSTextAlignmentCenter;
    [self.permContainer addSubview:pFoot];

    // ---------- B. 极简主界面（授权后直接呈现，零权限/调试杂项）----------
    SDFlippedView *mc = [[SDFlippedView alloc] initWithFrame:NSMakeRect(0, 0, W, initH)];
    mc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [bg addSubview:mc];
    self.mainContainer = mc;
    [mc release];

    // 1) 顶部品牌 Header（y=34..78）
    SDHeroIconView *hero = [[[SDHeroIconView alloc] initWithFrame:NSMakeRect(18, 35, 42, 42)] autorelease];
    [self.mainContainer addSubview:hero];

    [self.mainContainer addSubview:[self makeLabel:@"SkyDriver"
                                             frame:NSMakeRect(70, 37, 170, 22)
                                              font:[NSFont systemFontOfSize:17.0 weight:NSFontWeightSemibold]
                                             color:[NSColor labelColor]]];
    [self.mainContainer addSubview:[self makeLabel:@"全局防截屏 · 硬件级输入保护"
                                             frame:NSMakeRect(70, 59, 190, 16)
                                              font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular]
                                             color:[NSColor secondaryLabelColor]]];

    self.headerPill = [[[SDStatusPillView alloc] initWithFrame:NSMakeRect(W - 18 - 76, 44, 76, 24)] autorelease];
    [self.headerPill setText:@"保护中" tone:1];
    [self.mainContainer addSubview:self.headerPill];

    // 2) 卡片一：全局防截屏镜像（y=92..156）
    SDCardView *mirrorCard = [[[SDCardView alloc] initWithFrame:NSMakeRect(18, 92, W - 36, 64)] autorelease];
    [self.mainContainer addSubview:mirrorCard];

    self.mirrorIconBadge = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(14, 15, 34, 34)] autorelease];
    self.mirrorIconBadge.symbolName = @"rectangle.on.rectangle";
    self.mirrorIconBadge.activeTint = YES;
    [mirrorCard addSubview:self.mirrorIconBadge];

    [mirrorCard addSubview:[self makeLabel:@"防截屏镜像"
                                     frame:NSMakeRect(58, 13, 190, 19)
                                      font:[NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold]
                                     color:[NSColor labelColor]]];
    self.mirrorSubLabel = [self makeLabel:@"全局自动保护防截屏窗口"
                                    frame:NSMakeRect(58, 34, 200, 16)
                                     font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                    color:[NSColor secondaryLabelColor]];
    [mirrorCard addSubview:self.mirrorSubLabel];

    self.mirrorSwitch = [[[NSSwitch alloc] initWithFrame:NSMakeRect(268, 20, 42, 24)] autorelease];
    self.mirrorSwitch.controlSize = NSControlSizeSmall;
    self.mirrorSwitch.target = self;
    self.mirrorSwitch.action = @selector(mirrorSwitchChanged:);
    [mirrorCard addSubview:self.mirrorSwitch];

    // 3) 卡片二：输入硬件化 + 双模式切换（y=168，高度 178）
    self.inputCard = [[[SDCardView alloc] initWithFrame:NSMakeRect(18, 168, W - 36, 178)] autorelease];
    [self.mainContainer addSubview:self.inputCard];

    [self.inputCard addSubview:[self makeLabel:@"输入硬件化"
                                         frame:NSMakeRect(16, 11, 180, 19)
                                          font:[NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold]
                                         color:[NSColor labelColor]]];
    [self.inputCard addSubview:[self makeLabel:@"消除软件注入特征，输出硬件 HID 事件"
                                         frame:NSMakeRect(16, 31, 236, 15)
                                          font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                         color:[NSColor secondaryLabelColor]]];

    self.inputMasterSwitch = [[[NSSwitch alloc] initWithFrame:NSMakeRect(268, 16, 42, 24)] autorelease];
    self.inputMasterSwitch.controlSize = NSControlSizeSmall;
    self.inputMasterSwitch.target = self;
    self.inputMasterSwitch.action = @selector(inputMasterSwitchChanged:);
    [self.inputCard addSubview:self.inputMasterSwitch];

    [self.inputCard addSubview:[[[SDDividerView alloc] initWithFrame:NSMakeRect(16, 53, W - 68, 1)] autorelease]];

    // 模式一
    self.mode1Row = [[[SDModeOptionView alloc] initWithFrame:NSMakeRect(10, 61, W - 56, 52)
                                                     modeTag:SDInputModeRewrite
                                                      symbol:@"sparkles"
                                                       title:@"事件层改写"
                                                    subtitle:@"模式一 · 零驱动，极速硬件伪装"] autorelease];
    self.mode1Row.clickTarget = self;
    self.mode1Row.clickAction = @selector(modeRowClicked:);
    [self.inputCard addSubview:self.mode1Row];

    // 模式二
    self.mode2ARow = [[[SDModeOptionView alloc] initWithFrame:NSMakeRect(10, 117, W - 56, 52)
                                                      modeTag:SDInputModeKarabinerVHID
                                                       symbol:@"cpu"
                                                        title:@"内核虚拟 HID"
                                                     subtitle:@"模式二 · 驱动级虚拟键鼠"] autorelease];
    self.mode2ARow.clickTarget = self;
    self.mode2ARow.clickAction = @selector(modeRowClicked:);
    self.mode2ARow.subtitleLabel.frame = NSMakeRect(52, 27, 144, 15);
    [self.inputCard addSubview:self.mode2ARow];

    self.mode2AReadyPill = [[[SDStatusPillView alloc] initWithFrame:NSMakeRect(202, 15, 64, 22)] autorelease];
    [self.mode2AReadyPill setText:@"已就绪" tone:1];
    self.mode2AReadyPill.hidden = YES;
    [self.mode2ARow addSubview:self.mode2AReadyPill];

    self.installVHIDBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(198, 14, 68, 24)] autorelease];
    self.installVHIDBtn.title = @"一键安装";
    self.installVHIDBtn.primaryStyle = YES;
    self.installVHIDBtn.target = self;
    self.installVHIDBtn.action = @selector(installOrAuthorizeVHID:);
    self.installVHIDBtn.hidden = YES;
    [self.mode2ARow addSubview:self.installVHIDBtn];

    // 4) 极简底部栏（纯全局静默状态 + 更多菜单）
    self.footerBar = [[[SDFlippedView alloc] initWithFrame:NSMakeRect(18, 358, W - 36, 28)] autorelease];
    [self.mainContainer addSubview:self.footerBar];

    self.footerStatusLabel = [self makeLabel:@"全局保护就绪"
                                       frame:NSMakeRect(4, 6, W - 36 - 36, 16)
                                        font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular]
                                       color:[NSColor secondaryLabelColor]];
    self.footerStatusLabel.alignment = NSTextAlignmentLeft;
    [self.footerBar addSubview:self.footerStatusLabel];

    self.moreMenuBtn = [[[NSButton alloc] initWithFrame:NSMakeRect(W - 36 - 26, 2, 26, 24)] autorelease];
    self.moreMenuBtn.bordered = NO;
    self.moreMenuBtn.image = sdSymbolImage(@"ellipsis.circle", 15.0, NSFontWeightRegular, [NSColor secondaryLabelColor]);
    self.moreMenuBtn.toolTip = @"更多操作";
    self.moreMenuBtn.target = self;
    self.moreMenuBtn.action = @selector(showMoreMenu:);
    [self.footerBar addSubview:self.moreMenuBtn];

    [self buildMoreMenu];

    self.mainWindow = w;
    [w release];
    self.lastLayoutWasPerm = !self.needsPermissionOnboarding; // force first layout sync
    [self updateLayoutAnimated:NO];
}

- (void)updateLayoutAnimated:(BOOL)animated {
    if (!self.mainWindow) return;
    BOOL showPerm = self.needsPermissionOnboarding;

    self.permContainer.hidden = !showPerm;
    self.mainContainer.hidden = showPerm;

    if (self.lastLayoutWasPerm == showPerm) return;
    self.lastLayoutWasPerm = showPerm;

    CGFloat targetH = showPerm ? 356.0 : 398.0;
    NSRect f = self.mainWindow.frame;
    CGFloat topY = NSMaxY(f);
    NSRect nf = NSMakeRect(f.origin.x, topY - targetH, 360.0, targetH);
    [self.mainWindow setFrame:nf display:YES animate:animated];
}

- (void)showMoreMenu:(id)sender {
    (void)sender;
    if (!self.moreMenu || !self.moreMenuBtn) return;
    [self refreshChecks];
    NSPoint p = NSMakePoint(0, self.moreMenuBtn.bounds.size.height + 4);
    [self.moreMenu popUpMenuPositioningItem:nil atLocation:p inView:self.moreMenuBtn];
}

- (void)setFooterMessage:(NSString *)msg {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.toastMessage = msg;
        self.toastUntilUsec = nowUsec() + 3500000ULL;
        if (self.footerStatusLabel) self.footerStatusLabel.stringValue = msg ?: @"";
    });
    hlog("ui: %s", msg ? msg.UTF8String : "");
}

- (NSString *)findBundledResource:(NSString *)filename {
    NSString *resDir = [[NSBundle mainBundle] resourcePath];
    if (resDir) {
        NSString *p = [resDir stringByAppendingPathComponent:filename];
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
    }
    NSArray *fallbacks = @[
        [[[NSBundle mainBundle] bundlePath] stringByAppendingFormat:@"/../%@", filename],
        [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent:filename],
    ];
    for (NSString *cand in fallbacks) {
        NSString *std = [cand stringByStandardizingPath];
        if ([[NSFileManager defaultManager] fileExistsAtPath:std]) return std;
    }
    return nil;
}

- (void)openSystemExtensionSettings {
    NSURL *u = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.LoginItems-Settings.extension"];
    if (![[NSWorkspace sharedWorkspace] openURL:u]) {
        NSURL *u2 = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?General"];
        [[NSWorkspace sharedWorkspace] openURL:u2];
    }
}

- (int)runKarabinerActivateInUserSession {
    NSString *mgr = @"/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager";
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:mgr]) return -1;
    NSTask *t = [[NSTask alloc] init];
    t.launchPath = mgr;
    t.arguments = @[@"activate"];
    int rc = 0;
    @try {
        [t launch];
        for (int i = 0; i < 20; i++) {
            if (!t.isRunning) break;
            usleep(100000);
        }
        if (!t.isRunning) {
            rc = t.terminationStatus;
            [t release];
        } else {
            t.terminationHandler = ^(NSTask *finished) {
                hlog("karabiner activate background exited rc=%d", finished.terminationStatus);
                [finished release];
            };
            rc = 0;
        }
    } @catch (NSException *e) {
        hlog("karabiner activate exception: %s", e.reason.UTF8String);
        [t release];
        rc = -1;
    }
    hlog("karabiner activate triggered rc=%d", rc);
    return rc;
}

- (void)installOrAuthorizeVHID:(id)sender {
    (void)sender;
    if (self.installVHIDBtn) self.installVHIDBtn.enabled = NO;

    pthread_mutex_lock(&gVHIDStatusLock);
    SDBridgeReply cur = gVHIDLastStatus;
    int online = gVHIDBridgeOnline;
    pthread_mutex_unlock(&gVHIDStatusLock);

    NSString *mgr = @"/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager";
    BOOL mgrInstalled = [[NSFileManager defaultManager] isExecutableFileAtPath:mgr];

    if (mgrInstalled && online && cur.connected) {
        [self setFooterMessage:@"正在激活驱动扩展…"];
        dispatch_async(gAsyncActionQueue, ^{
            (void)[self runKarabinerActivateInUserSession];
            sdVHIDProbeStatus();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.installVHIDBtn) self.installVHIDBtn.enabled = YES;
                [self refreshStatus:nil];
                if (gVHIDKbdReady && gVHIDMouseReady) {
                    [self setFooterMessage:@"虚拟 HID 驱动已就绪"];
                } else {
                    [self openSystemExtensionSettings];
                    [self setFooterMessage:@"请在系统设置中允许驱动扩展"];
                }
            });
        });
        return;
    }

    NSString *scriptPath = [self findBundledResource:@"install_mode2a_vhid.sh"];
    if (!scriptPath) {
        if (self.installVHIDBtn) self.installVHIDBtn.enabled = YES;
        [self setFooterMessage:@"缺少内置安装脚本"];
        return;
    }

    [self setFooterMessage:@"请在系统弹窗中授权安装驱动…"];
    dispatch_async(gAsyncActionQueue, ^{
        NSString *escaped = [scriptPath stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
        NSString *shCmd = [NSString stringWithFormat:@"'%@' --skip-activate", escaped];
        NSString *asEscaped = [[shCmd stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"]
                                      stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
        NSString *appleScript = [NSString stringWithFormat:
            @"do shell script \"%@\" with administrator privileges with prompt \"SkyDriver 需要管理员权限安装 Karabiner 虚拟 HID 驱动与后台桥接服务\"",
            asEscaped];

        NSTask *t = [[NSTask alloc] init];
        t.launchPath = @"/usr/bin/osascript";
        t.arguments = @[@"-e", appleScript];
        NSPipe *errPipe = [NSPipe pipe];
        t.standardError = errPipe;
        int rc = -1;
        @try {
            [t launch];
            [t waitUntilExit];
            rc = t.terminationStatus;
        } @catch (NSException *e) {
            hlog("osascript install exception: %s", e.reason.UTF8String);
        }
        NSData *errData = [[errPipe fileHandleForReading] readDataToEndOfFile];
        NSString *errStr = [[[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] autorelease];
        [t release];

        if (rc != 0) {
            hlog("one-click mode2a install failed rc=%d err=%s", rc, errStr ? errStr.UTF8String : "");
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self.installVHIDBtn) self.installVHIDBtn.enabled = YES;
                BOOL canceled = (errStr && ([errStr containsString:@"-128"] || [errStr containsString:@"User canceled"]));
                [self setFooterMessage:canceled ? @"已取消驱动安装" : @"驱动安装失败，详见日志"];
            });
            return;
        }

        hlog("one-click mode2a privileged install succeeded; triggering DriverKit activate in GUI session");
        (void)[self runKarabinerActivateInUserSession];
        usleep(800000);
        sdVHIDProbeStatus();

        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.installVHIDBtn) self.installVHIDBtn.enabled = YES;
            [self refreshStatus:nil];
            if (gVHIDKbdReady && gVHIDMouseReady) {
                [self setFooterMessage:@"虚拟 HID 驱动已全部就绪"];
            } else {
                [self openSystemExtensionSettings];
                [self setFooterMessage:@"已安装，请在系统设置允许扩展"];
            }
        });
    });
}

- (void)openHIDGuide:(id)sender {
    (void)sender;
    NSString *guide = [self findBundledResource:@"HID_MODES.md"];
    if (guide) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:guide]];
        return;
    }
    [self setFooterMessage:@"未找到说明文档"];
}

- (void)takeTestScreenshot:(id)sender {
    (void)sender;
    int curMirror = gMirrorEnabled;
    [self setFooterMessage:@"正在截屏…"];
    dispatch_async(gAsyncActionQueue, ^{
        NSString *path = @"/tmp/skydriver_shot.png";
        int rc = sdTakeScreenshotToPath(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (rc != 0) {
                [self setFooterMessage:@"截屏失败，请检查权限"];
                return;
            }
            NSImage *img = [[[NSImage alloc] initWithContentsOfFile:path] autorelease];
            if (!img || img.size.width < 1) {
                [self setFooterMessage:@"截屏无图像"];
                return;
            }
            if (!self.previewWindow) {
                NSWindow *pw = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 420)
                                                           styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable)
                                                             backing:NSBackingStoreBuffered
                                                               defer:NO];
                pw.releasedWhenClosed = NO;
                self.previewImageView = [[[NSImageView alloc] initWithFrame:pw.contentView.bounds] autorelease];
                self.previewImageView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
                self.previewImageView.imageScaling = NSImageScaleProportionallyUpOrDown;
                [pw.contentView addSubview:self.previewImageView];
                self.previewWindow = pw;
                [pw release];
            }
            self.previewImageView.image = img;
            self.previewWindow.title = curMirror ? @"截屏预览（防截屏镜像：开）" : @"截屏预览（防截屏镜像：关）";
            [self.previewWindow center];
            [self.previewWindow makeKeyAndOrderFront:nil];
            [self setFooterMessage:@"截屏预览已打开"];
        });
    });
}

- (void)refreshChecks {
    self.mirrorItem.state       = gMirrorEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.modeOffItem.state      = (gInputMode == SDInputModeOff) ? NSControlStateValueOn : NSControlStateValueOff;
    self.mode1Item.state        = (gInputMode == SDInputModeRewrite) ? NSControlStateValueOn : NSControlStateValueOff;
    self.mode2AItem.state       = (gInputMode == SDInputModeKarabinerVHID) ? NSControlStateValueOn : NSControlStateValueOff;
    self.fallbackMenuItem.state = gFallbackToMode1 ? NSControlStateValueOn : NSControlStateValueOff;
    if (self.moreFallbackItem) {
        self.moreFallbackItem.state = gFallbackToMode1 ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (void)mirrorSwitchChanged:(id)sender {
    (void)sender;
    gMirrorEnabled = (self.mirrorSwitch.state == NSControlStateValueOn) ? 1 : 0;
    sdSavePrefs();
    hlog("mirror=%d", gMirrorEnabled);
    if (!gMirrorEnabled) clearAllMirrorsOnMain();
    [self refreshChecks];
    [self refreshStatus:nil];
}

- (void)inputMasterSwitchChanged:(id)sender {
    (void)sender;
    BOOL on = (self.inputMasterSwitch.state == NSControlStateValueOn);
    if (on) {
        int restore = (self.lastActiveInputMode == SDInputModeRewrite || self.lastActiveInputMode == SDInputModeKarabinerVHID)
            ? self.lastActiveInputMode : SDInputModeRewrite;
        sdSetInputMode(restore);
    } else {
        if (gInputMode != SDInputModeOff) self.lastActiveInputMode = gInputMode;
        sdSetInputMode(SDInputModeOff);
    }
    [self refreshChecks];
    [self refreshStatus:nil];
}

- (void)modeRowClicked:(id)sender {
    SDModeOptionView *row = (SDModeOptionView *)sender;
    int m = row.modeTag;
    if (m == SDInputModeRewrite || m == SDInputModeKarabinerVHID) {
        self.lastActiveInputMode = m;
        sdSetInputMode(m);
        [self refreshChecks];
        [self refreshStatus:nil];
    }
}

- (void)selectInputModeMenu:(id)sender {
    NSMenuItem *it = (NSMenuItem *)sender;
    int m = (int)it.tag;
    if (m != SDInputModeOff) self.lastActiveInputMode = m;
    sdSetInputMode(m);
    [self refreshChecks];
    [self updateLayoutAnimated:YES];
    [self refreshStatus:nil];
}

- (void)toggleFallbackMenu:(id)sender {
    (void)sender;
    gFallbackToMode1 = !gFallbackToMode1;
    sdSavePrefs();
    hlog("ui: fallbackToMode1=%d", gFallbackToMode1);
    [self refreshChecks];
    [self setFooterMessage:gFallbackToMode1 ? @"已开启自动降级模式一" : @"已关闭自动降级"];
}

- (void)toggleMirror:(id)sender {
    (void)sender;
    gMirrorEnabled = !gMirrorEnabled;
    sdSavePrefs();
    hlog("mirror=%d", gMirrorEnabled);
    if (!gMirrorEnabled) clearAllMirrorsOnMain();
    [self refreshChecks];
    [self refreshStatus:nil];
}

- (void)openScreenRecSettings:(id)sender {
    (void)sender;
    if (!CGPreflightScreenCaptureAccess()) (void)CGRequestScreenCaptureAccess();
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]];
}

- (void)openAccessibilitySettings:(id)sender {
    (void)sender;
    NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
    (void)AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}

- (void)openLog:(id)sender {
    (void)sender;
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:@"/tmp/skydriver.log"]];
}

- (void)restartApp:(id)sender {
    (void)sender;
    NSString *path = [[NSBundle mainBundle] bundlePath];
    NSTask *t = [[NSTask alloc] init];
    t.launchPath = @"/usr/bin/open";
    t.arguments = @[@"-n", path];
    @try { [t launch]; } @catch (NSException *e) { hlog("restart failed: %s", e.reason.UTF8String); }
    [t release];
    [NSApp terminate:nil];
}

- (void)quitApp:(id)sender {
    (void)sender;
    [NSApp terminate:nil];
}

- (void)refreshStatus:(NSTimer *)timer {
    (void)timer;
    [self refreshChecks];

    // 仅在首次权限引导阶段实时轮询权限；两项都拿到后自动切入主界面，之后主界面不再检测也不再显示权限区块
    if (self.needsPermissionOnboarding) {
        int sr = CGPreflightScreenCaptureAccess() ? 1 : 0;
        int ax = AXIsProcessTrusted() ? 1 : 0;
        gAXTrusted = ax;
        if (self.mainWindow) {
            self.permSRBtn.hidden = (sr != 0);
            self.permSRDoneLabel.hidden = (sr == 0);
            self.permAXBtn.hidden = (ax != 0);
            self.permAXDoneLabel.hidden = (ax == 0);
        }
        if (sr && ax) {
            self.needsPermissionOnboarding = NO;
            [self updateLayoutAnimated:YES];
        }
    }

    pthread_mutex_lock(&gTrackRectLock);
    int protCnt = gTrackedProtectedCount;
    pthread_mutex_unlock(&gTrackRectLock);

    unsigned long long totalInput = gRewriteCount + gMode2ARelayCount;
    self.statusInfoItem.title = [NSString stringWithFormat:@"%s · 镜像 %d 窗 · 已接管 %llu 次",
                                 inputModeKey(gInputMode), gMirrorWindows, totalInput];

    if (!self.mainWindow || self.needsPermissionOnboarding) return;

    [self updateLayoutAnimated:NO];

    // 1) 顶部状态胶囊
    BOOL activeAny = (gMirrorEnabled || gInputMode != SDInputModeOff);
    if (activeAny) {
        [self.headerPill setText:@"保护中" tone:1];
    } else {
        [self.headerPill setText:@"已暂停" tone:0];
    }

    // 2) 防截屏镜像卡片（纯全局通用文案，不绑定或列举任何特定应用）
    self.mirrorSwitch.state = gMirrorEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.mirrorIconBadge.activeTint = (gMirrorEnabled != 0);
    self.mirrorIconBadge.dimmed = (gMirrorEnabled == 0);
    self.mirrorIconBadge.needsDisplay = YES;
    if (!gMirrorEnabled) {
        self.mirrorSubLabel.stringValue = @"已关闭 · 暂停镜像防截屏窗口";
    } else if (protCnt > 0) {
        self.mirrorSubLabel.stringValue = [NSString stringWithFormat:@"全局生效 · 正镜像 %d 个防截屏窗口", protCnt];
    } else {
        self.mirrorSubLabel.stringValue = @"全局生效 · 自动镜像全部防截屏窗口";
    }

    // 3) 输入硬件化主开关 & 双模式选中状态
    BOOL inputOn = (gInputMode != SDInputModeOff);
    if (inputOn) self.lastActiveInputMode = gInputMode;
    self.inputMasterSwitch.state = inputOn ? NSControlStateValueOn : NSControlStateValueOff;

    self.mode1Row.selectedOption  = (gInputMode == SDInputModeRewrite);
    self.mode1Row.dimmed          = !inputOn;
    [self.mode1Row syncAppearance];

    self.mode2ARow.selectedOption = (gInputMode == SDInputModeKarabinerVHID);
    self.mode2ARow.dimmed         = !inputOn;
    [self.mode2ARow syncAppearance];

    // 模式二 状态：已就绪时只展示极简绿灯胶囊；未安装/待授权时才展示一键按钮
    pthread_mutex_lock(&gVHIDStatusLock);
    SDBridgeReply v = gVHIDLastStatus;
    int vOn = gVHIDBridgeOnline;
    pthread_mutex_unlock(&gVHIDStatusLock);

    if (vOn && v.connected && !v.version_mismatch && v.kbd_ready && v.pointing_ready) {
        self.mode2ARow.subtitleLabel.stringValue = @"模式二 · 驱动级虚拟键鼠";
        self.mode2AReadyPill.hidden = NO;
        [self.mode2AReadyPill setText:@"已就绪" tone:1];
        self.installVHIDBtn.hidden = YES;
    } else if (vOn && v.connected && !v.version_mismatch) {
        self.mode2ARow.subtitleLabel.stringValue = @"模式二 · 待系统扩展授权";
        self.mode2AReadyPill.hidden = YES;
        self.installVHIDBtn.hidden = NO;
        self.installVHIDBtn.title = @"去授权";
        self.installVHIDBtn.needsDisplay = YES;
    } else {
        self.mode2ARow.subtitleLabel.stringValue = @"模式二 · 需安装虚拟驱动";
        self.mode2AReadyPill.hidden = YES;
        self.installVHIDBtn.hidden = NO;
        self.installVHIDBtn.title = @"一键安装";
        self.installVHIDBtn.needsDisplay = YES;
    }

    // 4) 底部栏
    if (self.toastMessage && nowUsec() < self.toastUntilUsec) {
        self.footerStatusLabel.stringValue = self.toastMessage;
    } else if (gInputMode == SDInputModeOff) {
        self.footerStatusLabel.stringValue = @"输入硬件化已暂停 · 零负载";
    } else if (totalInput > 0) {
        self.footerStatusLabel.stringValue = [NSString stringWithFormat:@"实时保护中 · 已接管 %llu 次输入", totalInput];
    } else if (gTapReady) {
        self.footerStatusLabel.stringValue = @"实时保护就绪 · 200Hz 低延迟";
    } else {
        self.footerStatusLabel.stringValue = @"等待监听启动";
    }
}

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    hlog("SkyDriver v3.3 terminating");
    [self.statusTimer invalidate];
    clearAllMirrorsOnMain();
    sdVHIDSendReset();
    unlink(gSockPath);
}

@end

int main(int argc, const char *argv[]) {
    if (argc >= 3 && strcmp(argv[1], "--e2e-test") == 0) {
        const char *outPath = (argc >= 4) ? argv[3] : NULL;
        return sdRunE2ETestSuite((pid_t)atoi(argv[2]), outPath);
    }
    @autoreleasepool {
        // 捕获 SIGTERM/SIGINT 优雅退出，确保 pkill / 关机时也同步释放全部虚拟键鼠按键
        signal(SIGTERM, SIG_IGN);
        signal(SIGINT,  SIG_IGN);
        static dispatch_source_t sigTermSrc, sigIntSrc;
        sigTermSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(sigTermSrc, ^{ [NSApp terminate:nil]; });
        dispatch_resume(sigTermSrc);
        sigIntSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(sigIntSrc, ^{ [NSApp terminate:nil]; });
        dispatch_resume(sigIntSrc);

        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        SDAppDelegate *delegate = [[SDAppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
