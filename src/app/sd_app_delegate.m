// sd_app_delegate.m — SkyPro App Delegate, mandatory 3-gate setup, Kernel VHID controls & one-click uninstall

#import "sd_app_delegate.h"
#import "sd_control_socket.h"
#import "sd_event_tap.h"
#import "sd_hid_relay.h"
#import "sd_mirror.h"
#import "sd_skylight.h"
#import "sd_state.h"
#import "sd_ui_views.h"
#import "sd_vhid_client.h"

#import <ApplicationServices/ApplicationServices.h>
#include <signal.h>
#include <unistd.h>

@interface SDAppDelegate ()
@property (nonatomic, retain) NSStatusItem *statusItem;
@property (nonatomic, retain) NSMenu *statusMenu;
@property (nonatomic, retain) NSMenuItem *mirrorItem;
@property (nonatomic, retain) NSMenuItem *vhidInputItem;
@property (nonatomic, retain) NSMenuItem *statusInfoItem;
@property (nonatomic, retain) NSTimer *statusTimer;

@property (nonatomic, assign) BOOL allReadyCached;
@property (nonatomic, assign) BOOL vhidActionInFlight;
@property (nonatomic, copy) NSString *toastMessage;
@property (nonatomic, assign) uint64_t toastUntilUsec;

@property (nonatomic, retain) NSWindow *mainWindow;
@property (nonatomic, retain) SDFlippedView *mainContainer;
@property (nonatomic, retain) SDStatusPillView *headerPill;

@property (nonatomic, retain) SDIconBadgeView *mirrorIconBadge;
@property (nonatomic, retain) NSTextField *mirrorSubLabel;
@property (nonatomic, retain) NSSwitch *mirrorSwitch;

@property (nonatomic, retain) SDIconBadgeView *vhidIconBadge;
@property (nonatomic, retain) NSTextField *vhidSubLabel;
@property (nonatomic, retain) NSSwitch *vhidSwitch;

@property (nonatomic, retain) NSTextField *srStatusLabel;
@property (nonatomic, retain) SDPillButton *srActionBtn;
@property (nonatomic, retain) NSTextField *axStatusLabel;
@property (nonatomic, retain) SDPillButton *axActionBtn;
@property (nonatomic, retain) NSTextField *drvStatusLabel;
@property (nonatomic, retain) SDPillButton *drvActionBtn;
@property (nonatomic, retain) SDPillButton *drvUninstallBtn;

@property (nonatomic, retain) SDFlippedView *footerBar;
@property (nonatomic, retain) NSTextField *footerStatusLabel;
@property (nonatomic, retain) NSButton *moreMenuBtn;
@property (nonatomic, retain) NSMenu *moreMenu;

@property (nonatomic, retain) NSWindow *previewWindow;
@property (nonatomic, retain) NSImageView *previewImageView;
@end

@implementation SDAppDelegate

- (void)dealloc {
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    [_statusTimer invalidate];
    [_statusTimer release];
    [_statusItem release];
    [_statusMenu release];
    [_mirrorItem release];
    [_vhidInputItem release];
    [_statusInfoItem release];
    [_toastMessage release];
    [_mainWindow release];
    [_mainContainer release];
    [_headerPill release];
    [_mirrorIconBadge release];
    [_mirrorSubLabel release];
    [_mirrorSwitch release];
    [_vhidIconBadge release];
    [_vhidSubLabel release];
    [_vhidSwitch release];
    [_srStatusLabel release];
    [_srActionBtn release];
    [_axStatusLabel release];
    [_axActionBtn release];
    [_drvStatusLabel release];
    [_drvActionBtn release];
    [_drvUninstallBtn release];
    [_footerBar release];
    [_footerStatusLabel release];
    [_moreMenuBtn release];
    [_moreMenu release];
    [_previewWindow release];
    [_previewImageView release];
    [super dealloc];
}

- (void)workspaceDidActivateApp:(NSNotification *)note {
    NSRunningApplication *app = note.userInfo[NSWorkspaceApplicationKey];
    if (app) {
        atomic_store(&gFrontmostPid, app.processIdentifier);
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    (void)note;
    signal(SIGPIPE, SIG_IGN);
    sdLoadPrefs();
    sdMirrorInitMain();
    gAsyncActionQueue = dispatch_queue_create("com.skypro.actions", DISPATCH_QUEUE_SERIAL);

    NSRunningApplication *front = [[NSWorkspace sharedWorkspace] frontmostApplication];
    if (front) atomic_store(&gFrontmostPid, front.processIdentifier);
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
                                                           selector:@selector(workspaceDidActivateApp:)
                                                               name:NSWorkspaceDidActivateApplicationNotification
                                                             object:nil];

    // Immediately check & actively request all required permissions on launch
    int sr = CGPreflightScreenCaptureAccess() ? 1 : 0;
    int ax = AXIsProcessTrusted() ? 1 : 0;
    atomic_store(&gAXTrusted, ax);

    if (!sr) {
        (void)CGRequestScreenCaptureAccess();
    }
    if (!ax) {
        NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
        ax = AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts) ? 1 : 0;
        atomic_store(&gAXTrusted, ax);
    }

    // Synchronously probe Kernel Virtual HID readiness before unlocking the app
    sdVHIDProbeStatus();
    sdVHIDRefreshRegistryIDs();
    int vhidReady = sdVHIDIsReady();

    BOOL allReady = (sr && ax && vhidReady);
    self.allReadyCached = allReady;
    sdSyncPrerequisitesState(allReady);

    sdLog("SkyPro v0.0.1 (Kernel VHID Only + Randomized IPC) launched (pid=%d, screenRec=%d, AX=%d, vhidReady=%d)",
          getpid(), sr, ax, vhidReady);

    // If Karabiner is installed & bridge connected but DriverKit extension not yet approved, prompt activation on launch
    if (!vhidReady) {
        NSString *mgr = @"/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager";
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:mgr]) {
            dispatch_async(gAsyncActionQueue, ^{
                (void)[self runKarabinerManagerArg:@"activate"];
            });
        }
    }

    sdInitSkyLight();
    sdMirrorStartCaptureThread();
    sdRelayStartThread();
    sdVHIDStartStatusThread();
    sdEventTapStartThread();
    sdStartControlSocketThread();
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
        self.statusItem.button.title = @"SP";
    }
    self.statusItem.button.toolTip = @"SkyPro（左键打开面板 · 右键快捷菜单）";
    self.statusItem.button.target = self;
    self.statusItem.button.action = @selector(statusItemClicked:);
    [self.statusItem.button sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];

    NSMenu *menu = [[[NSMenu alloc] init] autorelease];
    menu.autoenablesItems = NO;
    self.statusMenu = menu;

    self.statusInfoItem = [[[NSMenuItem alloc] initWithTitle:@"状态：未就绪" action:nil keyEquivalent:@""] autorelease];
    self.statusInfoItem.enabled = NO;
    [menu addItem:self.statusInfoItem];
    [menu addItem:[NSMenuItem separatorItem]];

    self.mirrorItem = [[[NSMenuItem alloc] initWithTitle:@"防截屏镜像" action:@selector(toggleMirror:) keyEquivalent:@""] autorelease];
    self.mirrorItem.target = self;
    [menu addItem:self.mirrorItem];

    self.vhidInputItem = [[[NSMenuItem alloc] initWithTitle:@"内核虚拟 HID" action:@selector(toggleVHIDInput:) keyEquivalent:@""] autorelease];
    self.vhidInputItem.target = self;
    [menu addItem:self.vhidInputItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *openItem = [[[NSMenuItem alloc] initWithTitle:@"打开 SkyPro 面板" action:@selector(showMainWindow:) keyEquivalent:@""] autorelease];
    openItem.target = self;
    [menu addItem:openItem];

    NSMenuItem *installVHIDMenu = [[[NSMenuItem alloc] initWithTitle:@"安装 / 授权内核驱动…" action:@selector(installOrAuthorizeVHID:) keyEquivalent:@""] autorelease];
    installVHIDMenu.target = self;
    [menu addItem:installVHIDMenu];

    NSMenuItem *uninstallVHIDMenu = [[[NSMenuItem alloc] initWithTitle:@"一键卸载内核驱动…" action:@selector(uninstallVHID:) keyEquivalent:@""] autorelease];
    uninstallVHIDMenu.target = self;
    [menu addItem:uninstallVHIDMenu];

    [menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quitItem = [[[NSMenuItem alloc] initWithTitle:@"退出 SkyPro" action:@selector(quitApp:) keyEquivalent:@""] autorelease];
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
        [self refreshChecks];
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

    NSMenuItem *copySock = [[NSMenuItem alloc] initWithTitle:@"复制当前随机控制 Socket 路径" action:@selector(copyControlSocketPath:) keyEquivalent:@""];
    copySock.target = self; [m addItem:copySock]; [copySock release];

    [m addItem:[NSMenuItem separatorItem]];

    NSMenuItem *inst = [[NSMenuItem alloc] initWithTitle:@"重新安装 / 授权内核驱动…" action:@selector(installOrAuthorizeVHID:) keyEquivalent:@""];
    inst.target = self; [m addItem:inst]; [inst release];

    NSMenuItem *uninst = [[NSMenuItem alloc] initWithTitle:@"一键卸载内核虚拟 HID 驱动…" action:@selector(uninstallVHID:) keyEquivalent:@""];
    uninst.target = self; [m addItem:uninst]; [uninst release];

    [m addItem:[NSMenuItem separatorItem]];

    NSMenuItem *guide = [[NSMenuItem alloc] initWithTitle:@"查看内核 HID 架构文档" action:@selector(openGuide:) keyEquivalent:@""];
    guide.target = self; [m addItem:guide]; [guide release];

    NSMenuItem *logIt = [[NSMenuItem alloc] initWithTitle:@"打开运行日志" action:@selector(openLog:) keyEquivalent:@""];
    logIt.target = self; [m addItem:logIt]; [logIt release];

    [m addItem:[NSMenuItem separatorItem]];

    NSMenuItem *rst = [[NSMenuItem alloc] initWithTitle:@"重启 SkyPro" action:@selector(restartApp:) keyEquivalent:@""];
    rst.target = self; [m addItem:rst]; [rst release];

    NSMenuItem *qt = [[NSMenuItem alloc] initWithTitle:@"退出 SkyPro" action:@selector(quitApp:) keyEquivalent:@""];
    qt.target = self; [m addItem:qt]; [qt release];

    self.moreMenu = m;
    [m release];
}

- (void)buildMainWindow {
    const CGFloat W = 360.0;
    const CGFloat H = 412.0;

    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, W, H)
                                              styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskFullSizeContentView)
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    w.title = @"SkyPro";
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

    NSVisualEffectView *bg = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
    bg.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    bg.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    bg.material = NSVisualEffectMaterialPopover;
    bg.state = NSVisualEffectStateActive;
    w.contentView = bg;
    [bg release];

    SDFlippedView *mc = [[SDFlippedView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
    mc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [bg addSubview:mc];
    self.mainContainer = mc;
    [mc release];

    // Header
    SDHeroIconView *hero = [[[SDHeroIconView alloc] initWithFrame:NSMakeRect(18, 34, 40, 40)] autorelease];
    [self.mainContainer addSubview:hero];

    [self.mainContainer addSubview:[self makeLabel:@"SkyPro"
                                             frame:NSMakeRect(68, 36, 170, 22)
                                              font:[NSFont systemFontOfSize:17.0 weight:NSFontWeightSemibold]
                                             color:[NSColor labelColor]]];
    [self.mainContainer addSubview:[self makeLabel:@"底层镜像 · 内核虚拟 HID"
                                             frame:NSMakeRect(68, 57, 190, 16)
                                              font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                             color:[NSColor secondaryLabelColor]]];

    self.headerPill = [[[SDStatusPillView alloc] initWithFrame:NSMakeRect(W - 18 - 70, 42, 70, 24)] autorelease];
    [self.headerPill setText:@"未就绪" tone:0];
    [self.mainContainer addSubview:self.headerPill];

    // Switch Card 1: Window Mirroring (disabled & gray when not ready)
    SDCardView *mirrorCard = [[[SDCardView alloc] initWithFrame:NSMakeRect(18, 88, W - 36, 60)] autorelease];
    [self.mainContainer addSubview:mirrorCard];

    self.mirrorIconBadge = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(13, 14, 32, 32)] autorelease];
    self.mirrorIconBadge.symbolName = @"rectangle.on.rectangle";
    [mirrorCard addSubview:self.mirrorIconBadge];

    [mirrorCard addSubview:[self makeLabel:@"防截屏镜像"
                                     frame:NSMakeRect(55, 12, 190, 18)
                                      font:[NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold]
                                     color:[NSColor labelColor]]];
    self.mirrorSubLabel = [self makeLabel:@"未就绪"
                                    frame:NSMakeRect(55, 32, 200, 16)
                                     font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                    color:[NSColor secondaryLabelColor]];
    [mirrorCard addSubview:self.mirrorSubLabel];

    self.mirrorSwitch = [[[NSSwitch alloc] initWithFrame:NSMakeRect(268, 18, 42, 24)] autorelease];
    self.mirrorSwitch.controlSize = NSControlSizeSmall;
    self.mirrorSwitch.target = self;
    self.mirrorSwitch.action = @selector(mirrorSwitchChanged:);
    [mirrorCard addSubview:self.mirrorSwitch];

    // Switch Card 2: Kernel Virtual HID (disabled & gray when not ready)
    SDCardView *vhidCard = [[[SDCardView alloc] initWithFrame:NSMakeRect(18, 158, W - 36, 60)] autorelease];
    [self.mainContainer addSubview:vhidCard];

    self.vhidIconBadge = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(13, 14, 32, 32)] autorelease];
    self.vhidIconBadge.symbolName = @"cpu";
    [vhidCard addSubview:self.vhidIconBadge];

    [vhidCard addSubview:[self makeLabel:@"内核虚拟 HID"
                                   frame:NSMakeRect(55, 12, 190, 18)
                                    font:[NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold]
                                   color:[NSColor labelColor]]];
    self.vhidSubLabel = [self makeLabel:@"未就绪"
                                  frame:NSMakeRect(55, 32, 200, 16)
                                   font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                  color:[NSColor secondaryLabelColor]];
    [vhidCard addSubview:self.vhidSubLabel];

    self.vhidSwitch = [[[NSSwitch alloc] initWithFrame:NSMakeRect(268, 18, 42, 24)] autorelease];
    self.vhidSwitch.controlSize = NSControlSizeSmall;
    self.vhidSwitch.target = self;
    self.vhidSwitch.action = @selector(vhidSwitchChanged:);
    [vhidCard addSubview:self.vhidSwitch];

    // Compact 3-Row Prerequisites Card (shows Ready/Not Ready + quick action button)
    SDCardView *envCard = [[[SDCardView alloc] initWithFrame:NSMakeRect(18, 230, W - 36, 134)] autorelease];
    [self.mainContainer addSubview:envCard];

    // Row 1: Screen Recording
    [envCard addSubview:[self makeLabel:@"屏幕录制"
                                  frame:NSMakeRect(14, 13, 80, 18)
                                   font:[NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium]
                                  color:[NSColor labelColor]]];
    self.srStatusLabel = [self makeLabel:@"未就绪"
                                   frame:NSMakeRect(100, 14, 120, 16)
                                    font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium]
                                   color:[NSColor secondaryLabelColor]];
    [envCard addSubview:self.srStatusLabel];

    self.srActionBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(240, 9, 70, 25)] autorelease];
    self.srActionBtn.title = @"去授权";
    self.srActionBtn.primaryStyle = YES;
    self.srActionBtn.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    self.srActionBtn.target = self;
    self.srActionBtn.action = @selector(openScreenRecSettings:);
    [envCard addSubview:self.srActionBtn];

    [envCard addSubview:[[[SDDividerView alloc] initWithFrame:NSMakeRect(14, 44, W - 64, 1)] autorelease]];

    // Row 2: Accessibility
    [envCard addSubview:[self makeLabel:@"辅助功能"
                                  frame:NSMakeRect(14, 57, 80, 18)
                                   font:[NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium]
                                  color:[NSColor labelColor]]];
    self.axStatusLabel = [self makeLabel:@"未就绪"
                                   frame:NSMakeRect(100, 58, 120, 16)
                                    font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium]
                                   color:[NSColor secondaryLabelColor]];
    [envCard addSubview:self.axStatusLabel];

    self.axActionBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(240, 53, 70, 25)] autorelease];
    self.axActionBtn.title = @"去授权";
    self.axActionBtn.primaryStyle = YES;
    self.axActionBtn.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    self.axActionBtn.target = self;
    self.axActionBtn.action = @selector(openAccessibilitySettings:);
    [envCard addSubview:self.axActionBtn];

    [envCard addSubview:[[[SDDividerView alloc] initWithFrame:NSMakeRect(14, 89, W - 64, 1)] autorelease]];

    // Row 3: Kernel Virtual HID Driver
    [envCard addSubview:[self makeLabel:@"内核驱动"
                                  frame:NSMakeRect(14, 102, 80, 18)
                                   font:[NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium]
                                  color:[NSColor labelColor]]];
    self.drvStatusLabel = [self makeLabel:@"未就绪"
                                    frame:NSMakeRect(100, 103, 125, 16)
                                     font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium]
                                    color:[NSColor secondaryLabelColor]];
    [envCard addSubview:self.drvStatusLabel];

    self.drvActionBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(240, 98, 70, 25)] autorelease];
    self.drvActionBtn.title = @"安装";
    self.drvActionBtn.primaryStyle = YES;
    self.drvActionBtn.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    self.drvActionBtn.target = self;
    self.drvActionBtn.action = @selector(installOrAuthorizeVHID:);
    [envCard addSubview:self.drvActionBtn];

    self.drvUninstallBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(240, 98, 70, 25)] autorelease];
    self.drvUninstallBtn.title = @"卸载";
    self.drvUninstallBtn.primaryStyle = NO;
    self.drvUninstallBtn.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    self.drvUninstallBtn.target = self;
    self.drvUninstallBtn.action = @selector(uninstallVHID:);
    self.drvUninstallBtn.hidden = YES;
    [envCard addSubview:self.drvUninstallBtn];

    // Footer bar
    self.footerBar = [[[SDFlippedView alloc] initWithFrame:NSMakeRect(18, 374, W - 36, 28)] autorelease];
    [self.mainContainer addSubview:self.footerBar];

    self.footerStatusLabel = [self makeLabel:@"未就绪"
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
        self.toastUntilUsec = sdNowUsec() + 4000000ULL;
        if (self.footerStatusLabel) self.footerStatusLabel.stringValue = msg ?: @"";
    });
    sdLog("ui: %s", msg ? msg.UTF8String : "");
}

- (NSString *)findBundledResource:(NSString *)filename {
    NSString *resDir = [[NSBundle mainBundle] resourcePath];
    if (resDir) {
        NSString *p = [resDir stringByAppendingPathComponent:filename];
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) return p;
    }
    NSString *bundleParent = [[[NSBundle mainBundle] bundlePath] stringByDeletingLastPathComponent];
    NSString *cwd = [[NSFileManager defaultManager] currentDirectoryPath];
    NSArray *fallbacks = @[
        [bundleParent stringByAppendingPathComponent:filename],
        [bundleParent stringByAppendingPathComponent:[@"scripts/" stringByAppendingString:filename]],
        [bundleParent stringByAppendingPathComponent:[@"docs/" stringByAppendingString:filename]],
        [cwd stringByAppendingPathComponent:filename],
        [cwd stringByAppendingPathComponent:[@"scripts/" stringByAppendingString:filename]],
        [cwd stringByAppendingPathComponent:[@"docs/" stringByAppendingString:filename]],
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

- (int)runKarabinerManagerArg:(NSString *)arg {
    NSString *mgr = @"/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager";
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:mgr]) return -1;

    NSTask *t = [[NSTask alloc] init];
    t.launchPath = mgr;
    t.arguments = @[arg];

    dispatch_semaphore_t doneSem = dispatch_semaphore_create(0);
    __block int termStatus = 0;

    [t retain];
    t.terminationHandler = ^(NSTask *finished) {
        termStatus = finished.terminationStatus;
        sdLog("karabiner manager (%s) exited rc=%d", arg.UTF8String, termStatus);
        dispatch_semaphore_signal(doneSem);
        [finished release];
    };

    int rc = 0;
    @try {
        [t launch];
        long timedOut = dispatch_semaphore_wait(doneSem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)));
        rc = (timedOut == 0) ? termStatus : 0;
    } @catch (NSException *e) {
        sdLog("karabiner manager (%s) exception: %s", arg.UTF8String, e.reason.UTF8String);
        t.terminationHandler = nil;
        [t release];
        rc = -1;
    }
    [t release];
    dispatch_release(doneSem);
    return rc;
}

- (int)runPrivilegedScript:(NSString *)scriptPath args:(NSString *)args prompt:(NSString *)prompt outErr:(NSString **)outErr {
    NSString *escaped = [scriptPath stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
    NSString *shCmd = (args && args.length > 0)
        ? [NSString stringWithFormat:@"'%@' %@", escaped, args]
        : [NSString stringWithFormat:@"'%@'", escaped];
    NSString *asEscaped = [[shCmd stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"]
                                  stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    NSString *appleScript = [NSString stringWithFormat:
        @"do shell script \"%@\" with administrator privileges with prompt \"%@\"",
        asEscaped, prompt];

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
        sdLog("osascript exception: %s", e.reason.UTF8String);
    }
    NSData *errData = [[errPipe fileHandleForReading] readDataToEndOfFile];
    NSString *errStr = [[[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] autorelease];
    [t release];
    if (outErr) *outErr = errStr;
    return rc;
}

- (void)installOrAuthorizeVHID:(id)sender {
    (void)sender;
    if (self.vhidActionInFlight) return;
    self.vhidActionInFlight = YES;
    if (self.drvActionBtn) self.drvActionBtn.enabled = NO;
    if (self.drvUninstallBtn) self.drvUninstallBtn.enabled = NO;

    SDBridgeReply cur;
    int online = 0;
    sdVHIDGetStatusSnapshot(&cur, &online);

    NSString *mgr = @"/Applications/.Karabiner-VirtualHIDDevice-Manager.app/Contents/MacOS/Karabiner-VirtualHIDDevice-Manager";
    BOOL mgrInstalled = [[NSFileManager defaultManager] isExecutableFileAtPath:mgr];

    if (mgrInstalled && online && cur.connected && !cur.version_mismatch) {
        [self setFooterMessage:@"正在激活 DriverKit 内核驱动扩展…"];
        dispatch_async(gAsyncActionQueue, ^{
            (void)[self runKarabinerManagerArg:@"activate"];
            usleep(600000);
            sdVHIDProbeStatus();
            dispatch_async(dispatch_get_main_queue(), ^{
                self.vhidActionInFlight = NO;
                if (self.drvActionBtn) self.drvActionBtn.enabled = YES;
                if (self.drvUninstallBtn) self.drvUninstallBtn.enabled = YES;
                [self refreshStatus:nil];
                if (sdVHIDIsReady()) {
                    [self setFooterMessage:@"内核虚拟 HID 驱动已就绪"];
                } else {
                    [self openSystemExtensionSettings];
                    [self setFooterMessage:@"请在系统设置 → 登录项与扩展 → 驱动程序扩展中允许 Karabiner"];
                }
            });
        });
        return;
    }

    NSString *scriptPath = [self findBundledResource:@"install_vhid.sh"];
    if (!scriptPath) {
        self.vhidActionInFlight = NO;
        if (self.drvActionBtn) self.drvActionBtn.enabled = YES;
        if (self.drvUninstallBtn) self.drvUninstallBtn.enabled = YES;
        [self setFooterMessage:@"缺少内置安装脚本 install_vhid.sh"];
        return;
    }

    [self setFooterMessage:@"请在系统弹窗中授权安装内核虚拟 HID 驱动…"];
    dispatch_async(gAsyncActionQueue, ^{
        NSString *errStr = nil;
        int rc = [self runPrivilegedScript:scriptPath
                                      args:@"--skip-activate"
                                    prompt:@"SkyPro 需要管理员权限安装 Karabiner 内核虚拟 HID 驱动与后台桥接服务"
                                    outErr:&errStr];
        if (rc != 0) {
            sdLog("one-click vhid install failed rc=%d err=%s", rc, errStr ? errStr.UTF8String : "");
            dispatch_async(dispatch_get_main_queue(), ^{
                self.vhidActionInFlight = NO;
                if (self.drvActionBtn) self.drvActionBtn.enabled = YES;
                if (self.drvUninstallBtn) self.drvUninstallBtn.enabled = YES;
                BOOL canceled = (errStr && ([errStr containsString:@"-128"] || [errStr containsString:@"User canceled"]));
                [self setFooterMessage:canceled ? @"已取消驱动安装" : @"驱动安装失败，详见运行日志"];
            });
            return;
        }

        sdLog("one-click vhid privileged install succeeded; activating DriverKit extension in GUI session");
        (void)[self runKarabinerManagerArg:@"activate"];
        usleep(800000);
        sdVHIDProbeStatus();

        dispatch_async(dispatch_get_main_queue(), ^{
            self.vhidActionInFlight = NO;
            if (self.drvActionBtn) self.drvActionBtn.enabled = YES;
            if (self.drvUninstallBtn) self.drvUninstallBtn.enabled = YES;
            [self refreshStatus:nil];
            if (sdVHIDIsReady()) {
                [self setFooterMessage:@"内核虚拟 HID 驱动已全部就绪"];
            } else {
                [self openSystemExtensionSettings];
                [self setFooterMessage:@"安装完成，请在系统设置中允许驱动程序扩展"];
            }
        });
    });
}

- (void)uninstallVHID:(id)sender {
    (void)sender;
    if (self.vhidActionInFlight) return;

    NSAlert *alert = [[[NSAlert alloc] init] autorelease];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"确认一键卸载内核虚拟 HID 驱动？";
    alert.informativeText = @"将完整停用并卸载以下全部组件：\n"
                             "• Karabiner-DriverKit-VirtualHIDDevice 系统扩展\n"
                             "• Karabiner 后台服务与所有随机 UUID LaunchDaemon\n"
                             "• 安装期随机 UUID 目录下的桥接程序与系统日志\n\n"
                             "卸载后 SkyPro 将锁定保护功能，直到重新安装并授权内核驱动。";
    [alert addButtonWithTitle:@"确认卸载"];
    [alert addButtonWithTitle:@"取消"];
    [NSApp activateIgnoringOtherApps:YES];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;

    NSString *scriptPath = [self findBundledResource:@"uninstall_vhid.sh"];
    if (!scriptPath) {
        [self setFooterMessage:@"缺少内置卸载脚本 uninstall_vhid.sh"];
        return;
    }

    self.vhidActionInFlight = YES;
    if (self.drvActionBtn) self.drvActionBtn.enabled = NO;
    if (self.drvUninstallBtn) self.drvUninstallBtn.enabled = NO;
    sdSyncPrerequisitesState(NO);
    sdMirrorClearAllOnMain();
    [self setFooterMessage:@"正在停用并完整卸载内核虚拟 HID 驱动…"];

    dispatch_async(gAsyncActionQueue, ^{
        // Deactivate DriverKit extension cleanly in user GUI session BEFORE removing files
        (void)[self runKarabinerManagerArg:@"deactivate"];
        usleep(600000);

        NSString *errStr = nil;
        int rc = [self runPrivilegedScript:scriptPath
                                      args:@"--skip-deactivate"
                                    prompt:@"SkyPro 需要管理员权限完整卸载 Karabiner 内核虚拟 HID 驱动与后台服务"
                                    outErr:&errStr];
        sdVHIDProbeStatus();

        dispatch_async(dispatch_get_main_queue(), ^{
            self.vhidActionInFlight = NO;
            if (self.drvActionBtn) self.drvActionBtn.enabled = YES;
            if (self.drvUninstallBtn) self.drvUninstallBtn.enabled = YES;
            [self refreshStatus:nil];
            if (rc == 0) {
                [self setFooterMessage:@"内核虚拟 HID 驱动与后台服务已完整卸载"];
            } else {
                sdLog("one-click vhid uninstall failed rc=%d err=%s", rc, errStr ? errStr.UTF8String : "");
                BOOL canceled = (errStr && ([errStr containsString:@"-128"] || [errStr containsString:@"User canceled"]));
                [self setFooterMessage:canceled ? @"已取消卸载" : @"卸载失败，详见运行日志"];
            }
        });
    });
}

- (void)copyControlSocketPath:(id)sender {
    (void)sender;
    const char *p = sdControlSocketPath();
    if (!p || !p[0]) return;
    NSString *s = [NSString stringWithUTF8String:p];
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:s forType:NSPasteboardTypeString];
    [self setFooterMessage:@"已复制本次随机控制 Socket 路径"];
}

- (void)openGuide:(id)sender {
    (void)sender;
    NSString *guide = [self findBundledResource:@"KERNEL_VHID.md"];
    if (guide) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:guide]];
        return;
    }
    [self setFooterMessage:@"未找到说明文档"];
}

- (void)takeTestScreenshot:(id)sender {
    (void)sender;
    int curMirror = atomic_load(&gMirrorEnabled);
    [self setFooterMessage:@"正在截屏…"];
    dispatch_async(gAsyncActionQueue, ^{
        uint8_t rnd[6];
        arc4random_buf(rnd, sizeof(rnd));
        NSString *fname = [NSString stringWithFormat:@"shot-%02x%02x%02x%02x%02x%02x.png",
                           rnd[0], rnd[1], rnd[2], rnd[3], rnd[4], rnd[5]];
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:fname];
        int rc = sdTakeScreenshotToPath(path);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (rc != 0) {
                [self setFooterMessage:@"截屏失败，请检查权限"];
                return;
            }
            NSImage *img = [[[NSImage alloc] initWithContentsOfFile:path] autorelease];
            [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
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
    BOOL ready   = (atomic_load(&gPrerequisitesReady) != 0);
    int mirrorOn = atomic_load(&gMirrorEnabled);
    int vhidOn   = (atomic_load(&gInputMode) == SDInputModeKarabinerVHID);

    self.mirrorItem.enabled    = ready;
    self.vhidInputItem.enabled = ready;
    self.mirrorItem.state      = (ready && mirrorOn) ? NSControlStateValueOn : NSControlStateValueOff;
    self.vhidInputItem.state   = (ready && vhidOn)   ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)mirrorSwitchChanged:(id)sender {
    (void)sender;
    if (!atomic_load(&gPrerequisitesReady)) return;
    int on = (self.mirrorSwitch.state == NSControlStateValueOn) ? 1 : 0;
    atomic_store(&gMirrorEnabled, on);
    sdSavePrefs();
    sdLog("mirror=%d", on);
    if (!on) sdMirrorClearAllOnMain();
    [self refreshChecks];
    [self refreshStatus:nil];
}

- (void)vhidSwitchChanged:(id)sender {
    (void)sender;
    if (!atomic_load(&gPrerequisitesReady)) return;
    BOOL on = (self.vhidSwitch.state == NSControlStateValueOn);
    sdSetInputMode(on ? SDInputModeKarabinerVHID : SDInputModeOff);
    [self refreshChecks];
    [self refreshStatus:nil];
}

- (void)toggleVHIDInput:(id)sender {
    (void)sender;
    if (!atomic_load(&gPrerequisitesReady)) {
        [self showMainWindow:nil];
        return;
    }
    BOOL currentlyOn = (atomic_load(&gInputMode) == SDInputModeKarabinerVHID);
    sdSetInputMode(currentlyOn ? SDInputModeOff : SDInputModeKarabinerVHID);
    [self refreshChecks];
    [self refreshStatus:nil];
}

- (void)toggleMirror:(id)sender {
    (void)sender;
    if (!atomic_load(&gPrerequisitesReady)) {
        [self showMainWindow:nil];
        return;
    }
    int next = atomic_load(&gMirrorEnabled) ? 0 : 1;
    atomic_store(&gMirrorEnabled, next);
    sdSavePrefs();
    sdLog("mirror=%d", next);
    if (!next) sdMirrorClearAllOnMain();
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
    NSString *logPath = [NSString stringWithUTF8String:sdLogFilePath()];
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:logPath]];
}

- (void)restartApp:(id)sender {
    (void)sender;
    NSString *path = [[NSBundle mainBundle] bundlePath];
    NSTask *t = [[NSTask alloc] init];
    t.launchPath = @"/usr/bin/open";
    t.arguments = @[@"-n", path];
    @try { [t launch]; } @catch (NSException *e) { sdLog("restart failed: %s", e.reason.UTF8String); }
    [t release];
    [NSApp terminate:nil];
}

- (void)quitApp:(id)sender {
    (void)sender;
    [NSApp terminate:nil];
}

- (void)refreshStatus:(NSTimer *)timer {
    (void)timer;

    int sr = CGPreflightScreenCaptureAccess() ? 1 : 0;
    int ax = AXIsProcessTrusted() ? 1 : 0;
    atomic_store(&gAXTrusted, ax);

    SDBridgeReply v;
    int vOn = 0;
    sdVHIDGetStatusSnapshot(&v, &vOn);
    int vhidReady = (vOn && v.connected && !v.version_mismatch && v.kbd_ready && v.pointing_ready) ? 1 : 0;

    BOOL allReady = (sr && ax && vhidReady);
    sdSyncPrerequisitesState(allReady);
    if (!allReady && self.allReadyCached) {
        sdMirrorClearAllOnMain();
    }
    self.allReadyCached = allReady;

    [self refreshChecks];

    unsigned long long totalVHID = atomic_load(&gMode2ARelayCount);
    int mirrorWin = atomic_load(&gMirrorWindows);
    self.statusInfoItem.title = allReady ? @"状态：已就绪" : @"状态：未就绪";

    if (!self.mainWindow) return;

    int protCnt  = sdMirrorTrackedProtectedCount();
    int mirrorOn = atomic_load(&gMirrorEnabled);
    BOOL vhidOn  = (atomic_load(&gInputMode) == SDInputModeKarabinerVHID);

    // Header pill: simple Ready / Not Ready
    [self.headerPill setText:(allReady ? @"已就绪" : @"未就绪") tone:(allReady ? 1 : 0)];

    // Feature switches: enabled ONLY when allReady; grayed out & OFF when not ready
    self.mirrorSwitch.enabled = allReady;
    self.mirrorSwitch.state   = (allReady && mirrorOn) ? NSControlStateValueOn : NSControlStateValueOff;
    self.mirrorIconBadge.activeTint = (allReady && mirrorOn);
    self.mirrorIconBadge.dimmed     = !(allReady && mirrorOn);
    self.mirrorIconBadge.needsDisplay = YES;
    if (!allReady) {
        self.mirrorSubLabel.stringValue = @"未就绪 · 暂不可开启";
    } else if (!mirrorOn) {
        self.mirrorSubLabel.stringValue = @"已关闭";
    } else if (protCnt > 0) {
        self.mirrorSubLabel.stringValue = [NSString stringWithFormat:@"已开启 · 正镜像 %d 窗", protCnt];
    } else {
        self.mirrorSubLabel.stringValue = @"已开启";
    }

    self.vhidSwitch.enabled = allReady;
    self.vhidSwitch.state   = (allReady && vhidOn) ? NSControlStateValueOn : NSControlStateValueOff;
    self.vhidIconBadge.activeTint = (allReady && vhidOn);
    self.vhidIconBadge.dimmed     = !(allReady && vhidOn);
    self.vhidIconBadge.needsDisplay = YES;
    if (!allReady) {
        self.vhidSubLabel.stringValue = @"未就绪 · 暂不可开启";
    } else if (!vhidOn) {
        self.vhidSubLabel.stringValue = @"已关闭";
    } else if (totalVHID > 0) {
        self.vhidSubLabel.stringValue = [NSString stringWithFormat:@"已开启 · 已转发 %llu 次", totalVHID];
    } else {
        self.vhidSubLabel.stringValue = @"已开启 · IOHID 原生硬件事件";
    }

    // 3 prerequisite rows: simple Ready / Not Ready + action button
    self.srStatusLabel.stringValue = sr ? @"已就绪" : @"未就绪";
    self.srStatusLabel.textColor   = sr ? [NSColor systemGreenColor] : [NSColor secondaryLabelColor];
    self.srActionBtn.hidden        = (sr != 0);

    self.axStatusLabel.stringValue = ax ? @"已就绪" : @"未就绪";
    self.axStatusLabel.textColor   = ax ? [NSColor systemGreenColor] : [NSColor secondaryLabelColor];
    self.axActionBtn.hidden        = (ax != 0);

    self.drvStatusLabel.stringValue = vhidReady ? @"已就绪" : @"未就绪";
    self.drvStatusLabel.textColor   = vhidReady ? [NSColor systemGreenColor] : [NSColor secondaryLabelColor];
    self.drvActionBtn.hidden        = (vhidReady != 0);
    self.drvUninstallBtn.hidden     = (vhidReady == 0);
    if (!vhidReady) {
        if (vOn && v.connected && !v.version_mismatch) {
            self.drvActionBtn.title = @"去授权";
        } else if (vOn && v.connected && v.version_mismatch) {
            self.drvActionBtn.title = @"重装";
        } else {
            self.drvActionBtn.title = @"安装";
        }
        self.drvActionBtn.needsDisplay = YES;
    }

    if (self.toastMessage && sdNowUsec() < self.toastUntilUsec) {
        self.footerStatusLabel.stringValue = self.toastMessage;
    } else if (!allReady) {
        self.footerStatusLabel.stringValue = @"未就绪 · 完成全部就绪项后自动启用开关";
    } else {
        self.footerStatusLabel.stringValue = [NSString stringWithFormat:@"已就绪 · 镜像 %d 窗 · HID %llu 次", mirrorWin, totalVHID];
    }
}

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    sdLog("SkyPro v0.0.1 terminating");
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    [self.statusTimer invalidate];
    sdMirrorClearAllOnMain();
    sdVHIDSendReset();
    sdCleanupControlSocket();
}

@end
