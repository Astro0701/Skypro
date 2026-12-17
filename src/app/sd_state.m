// sd_state.m — Global atomic state, UUID-randomized private logging, preferences, and RT scheduling

#import "sd_state.h"

#import <mach/mach.h>
#import <mach/mach_time.h>
#import <mach/thread_policy.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

static pthread_mutex_t gLogLock   = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t gPrefsLock = PTHREAD_MUTEX_INITIALIZER;
static char            gLogPathBuf[512];

_Atomic int   gPrerequisitesReady = 0;
_Atomic int   gMirrorEnabled      = 1;
_Atomic int   gInputMode          = SDInputModeKarabinerVHID;
_Atomic pid_t gFrontmostPid       = 0;
_Atomic int   gSLSOk              = 0;
_Atomic int   gTapReady           = 0;
_Atomic int   gTapLevel           = 0;
_Atomic int   gAXTrusted          = 0;
_Atomic int   gMirrorWindows      = 0;

_Atomic unsigned long long gCapturedFrames       = 0;
_Atomic unsigned long long gCaptureFails         = 0;
_Atomic unsigned long long gCaptureCalls         = 0;
_Atomic unsigned long long gMode2ARelayCount     = 0;
_Atomic unsigned long long gDroppedUnicode       = 0;
_Atomic unsigned long long gPassthroughNormCount = 0;
_Atomic unsigned long long gExitFixCount         = 0;

_Atomic int64_t gLearnedMouseDevID    = 0x100000D3DLL;
_Atomic int64_t gLearnedKeyboardDevID = 0x100000D32LL;
_Atomic int     gLearnedMouseOk       = 0;
_Atomic int     gLearnedKeyboardOk    = 0;
_Atomic int     gLearnedBothOk        = 0;

_Atomic int      gMouseDownInProtectedChrome = 0;
_Atomic int      gActiveChromeDrag           = 0;
_Atomic uint64_t gLastChromeDragUsec         = 0;
_Atomic uint64_t gLastInputActivityUsec      = 0;

dispatch_queue_t gAsyncActionQueue = nil;

const char *sdInputModeKey(int mode) {
    switch (mode) {
        case SDInputModeOff:           return "off";
        case SDInputModeKarabinerVHID: return "vhid";
        default:                       return "vhid";
    }
}

const char *sdInputModeLabel(int mode) {
    switch (mode) {
        case SDInputModeOff:           return "关闭";
        case SDInputModeKarabinerVHID: return "内核虚拟 HID";
        default:                       return "未知";
    }
}

uint64_t sdNowUsec(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000ULL;
}

const char *sdLogFilePath(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @autoreleasepool {
            NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
            NSString *dirUUID  = [ud stringForKey:@"SDLogDirUUID"];
            NSString *fileUUID = [ud stringForKey:@"SDLogFileUUID"];
            if (!dirUUID || dirUUID.length < 16 || [dirUUID containsString:@"/"]) {
                dirUUID = [[[NSUUID UUID] UUIDString] lowercaseString];
                [ud setObject:dirUUID forKey:@"SDLogDirUUID"];
            }
            if (!fileUUID || fileUUID.length < 16 || [fileUUID containsString:@"/"]) {
                fileUUID = [[[NSUUID UUID] UUIDString] lowercaseString];
                [ud setObject:fileUUID forKey:@"SDLogFileUUID"];
            }
            [ud synchronize];

            const char *home = getenv("HOME");
            if (home && home[0]) {
                char dir[512];
                snprintf(dir, sizeof(dir), "%s/Library/Logs", home);
                (void)mkdir(dir, 0700);
                snprintf(dir, sizeof(dir), "%s/Library/Logs/%s", home, dirUUID.UTF8String);
                (void)mkdir(dir, 0700);
                snprintf(gLogPathBuf, sizeof(gLogPathBuf), "%s/%s.log", dir, fileUUID.UTF8String);
            } else {
                NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"%@.log", fileUUID]];
                snprintf(gLogPathBuf, sizeof(gLogPathBuf), "%s", tmp.UTF8String);
            }
        }
    });
    return gLogPathBuf;
}

void sdLog(const char *fmt, ...) {
    char buf[2048];
    struct timeval tv;
    gettimeofday(&tv, NULL);
    int prefixLen = snprintf(buf, sizeof(buf) - 2, "[%ld.%03d pid=%d] ",
                             (long)tv.tv_sec, (int)(tv.tv_usec / 1000), (int)getpid());
    if (prefixLen < 0) return;

    size_t pos = (size_t)prefixLen;
    if (pos >= sizeof(buf) - 2) {
        pos = sizeof(buf) - 2;
    } else {
        va_list ap;
        va_start(ap, fmt);
        int msgLen = vsnprintf(buf + pos, sizeof(buf) - 1 - pos, fmt, ap);
        va_end(ap);
        if (msgLen < 0) return;
        if ((size_t)msgLen >= sizeof(buf) - 1 - pos) {
            pos = sizeof(buf) - 2;
        } else {
            pos += (size_t)msgLen;
        }
    }
    buf[pos++] = '\n';

    const char *path = sdLogFilePath();
    pthread_mutex_lock(&gLogLock);
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd >= 0) {
        (void)write(fd, buf, pos);
        close(fd);
    }
    pthread_mutex_unlock(&gLogLock);
}

void sdElevateRealtimeThread(double periodMs, double compMs, double constraintMs) {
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

void sdLoadPrefs(void) {
    pthread_mutex_lock(&gPrefsLock);
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:@"SDMirrorEnabled"] != nil) {
        atomic_store(&gMirrorEnabled, [ud boolForKey:@"SDMirrorEnabled"] ? 1 : 0);
    }
    if ([ud objectForKey:@"SDInputMode"] != nil) {
        int m = (int)[ud integerForKey:@"SDInputMode"];
        atomic_store(&gInputMode, (m == SDInputModeOff) ? SDInputModeOff : SDInputModeKarabinerVHID);
    }
    pthread_mutex_unlock(&gPrefsLock);
}

void sdSavePrefs(void) {
    pthread_mutex_lock(&gPrefsLock);
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:(atomic_load(&gMirrorEnabled) != 0) forKey:@"SDMirrorEnabled"];
    [ud setInteger:atomic_load(&gInputMode) forKey:@"SDInputMode"];
    [ud synchronize];
    pthread_mutex_unlock(&gPrefsLock);
}
