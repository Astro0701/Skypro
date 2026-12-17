// main.m — SkyPro.app entry point

#import "sd_app_delegate.h"

#include <dispatch/dispatch.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>

extern int sdRunE2ETestSuite(pid_t targetPid, const char *logOutPath);

int main(int argc, const char *argv[]) {
    if (argc >= 3 && strcmp(argv[1], "--e2e-test") == 0) {
        const char *outPath = (argc >= 4) ? argv[3] : NULL;
        return sdRunE2ETestSuite((pid_t)atoi(argv[2]), outPath);
    }

    @autoreleasepool {
        // Handle SIGTERM/SIGINT cleanly on main queue so virtual HID buttons/keys are released on exit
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
        [delegate release];
    }
    return 0;
}
