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

@property (nonatomic, assign) BOOL needsSetupGate;
@property (nonatomic, assign) BOOL lastLayoutWasGate;
@property (nonatomic, assign) BOOL vhidActionInFlight;
@property (nonatomic, copy) NSString *toastMessage;
@property (nonatomic, assign) uint64_t toastUntilUsec;

@property (nonatomic, retain) NSWindow *mainWindow;
@property (nonatomic, retain) SDFlippedView *gateContainer;
@property (nonatomic, retain) SDPillButton *gateSRBtn;
@property (nonatomic, retain) NSTextField *gateSRDoneLabel;
@property (nonatomic, retain) SDPillButton *gateAXBtn;
@property (nonatomic, retain) NSTextField *gateAXDoneLabel;
@property (nonatomic, retain) NSTextField *gateVHIDSubLabel;
@property (nonatomic, retain) SDPillButton *gateVHIDBtn;
@property (nonatomic, retain) NSTextField *gateVHIDDoneLabel;
@property (nonatomic, retain) NSTextField *gateFootLabel;

@property (nonatomic, retain) SDFlippedView *mainContainer;
@property (nonatomic, retain) SDStatusPillView *headerPill;
@property (nonatomic, retain) NSTextField *mirrorSubLabel;
@property (nonatomic, retain) NSSwitch *mirrorSwitch;
@property (nonatomic, retain) SDIconBadgeView *mirrorIconBadge;

@property (nonatomic, retain) SDIconBadgeView *vhidIconBadge;
@property (nonatomic, retain) NSTextField *vhidSubLabel;
@property (nonatomic, retain) SDStatusPillView *vhidReadyPill;
@property (nonatomic, retain) NSSwitch *vhidSwitch;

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
    [_gateContainer release];
    [_gateSRBtn release];
    [_gateSRDoneLabel release];
    [_gateAXBtn release];
    [_gateAXDoneLabel release];
    [_gateVHIDSubLabel release];
    [_gateVHIDBtn release];
    [_gateVHIDDoneLabel release];
    [_gateFootLabel release];
    [_mainContainer release];
    [_headerPill release];
    [_mirrorSubLabel release];
    [_mirrorSwitch release];
    [_mirrorIconBadge release];
    [_vhidIconBadge release];
    [_vhidSubLabel release];
    [_vhidReadyPill release];
    [_vhidSwitch release];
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
    self.needsSetupGate = !allReady;
    sdSyncPrerequisitesState(allReady);

    sdLog("SkyPro v3.4 (Kernel VHID Only + Randomized IPC) launched (pid=%d, screenRec=%d, AX=%d, vhidReady=%d)",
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
    self.statusItem.button.toolTip = @"SkyPro · 天空上的老司机（左键打开面板 · 右键快捷菜单）";
    self.statusItem.button.target = self;
    self.statusItem.button.action = @selector(statusItemClicked:);
    [self.statusItem.button sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];

    NSMenu *menu = [[[NSMenu alloc] init] autorelease];
    menu.autoenablesItems = NO;
    self.statusMenu = menu;

    NSMenuItem *openItem = [[[NSMenuItem alloc] initWithTitle:@"打开 SkyPro 主界面" action:@selector(showMainWindow:) keyEquivalent:@""] autorelease];
    openItem.target = self;
    [menu addItem:openItem];
    [menu addItem:[NSMenuItem separatorItem]];

    self.mirrorItem = [[[NSMenuItem alloc] initWithTitle:@"全局防截屏镜像" action:@selector(toggleMirror:) keyEquivalent:@""] autorelease];
    self.mirrorItem.target = self;
    [menu addItem:self.mirrorItem];

    self.vhidInputItem = [[[NSMenuItem alloc] initWithTitle:@"内核虚拟 HID 输入保护" action:@selector(toggleVHIDInput:) keyEquivalent:@""] autorelease];
    self.vhidInputItem.target = self;
    [menu addItem:self.vhidInputItem];

    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *installVHIDMenu = [[[NSMenuItem alloc] initWithTitle:@"安装 / 授权内核虚拟 HID 驱动…" action:@selector(installOrAuthorizeVHID:) keyEquivalent:@""] autorelease];
    installVHIDMenu.target = self;
    [menu addItem:installVHIDMenu];

    NSMenuItem *uninstallVHIDMenu = [[[NSMenuItem alloc] initWithTitle:@"一键卸载内核虚拟 HID 驱动…" action:@selector(uninstallVHID:) keyEquivalent:@""] autorelease];
    uninstallVHIDMenu.target = self;
    [menu addItem:uninstallVHIDMenu];

    [menu addItem:[NSMenuItem separatorItem]];

    self.statusInfoItem = [[[NSMenuItem alloc] initWithTitle:@"状态…" action:nil keyEquivalent:@""] autorelease];
    self.statusInfoItem.enabled = NO;
    [menu addItem:self.statusInfoItem];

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
    const CGFloat gateH = 426.0;
    const CGFloat mainH = 290.0;
    const CGFloat initH = self.needsSetupGate ? gateH : mainH;

    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, W, initH)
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

    NSVisualEffectView *bg = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, W, initH)];
    bg.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    bg.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    bg.material = NSVisualEffectMaterialPopover;
    bg.state = NSVisualEffectStateActive;
    w.contentView = bg;
    [bg release];

    // ---------- A. Mandatory 3-prerequisite setup gate (locked until ScreenRec + AX + Kernel VHID are ALL ready) ----------
    SDFlippedView *gc = [[SDFlippedView alloc] initWithFrame:NSMakeRect(0, 0, W, gateH)];
    gc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [bg addSubview:gc];
    self.gateContainer = gc;
    [gc release];

    SDHeroIconView *gHero = [[[SDHeroIconView alloc] initWithFrame:NSMakeRect((W - 54.0) * 0.5, 38, 54, 54)] autorelease];
    [self.gateContainer addSubview:gHero];

    NSTextField *gTitle = [self makeLabel:@"SkyPro · 必须完成以下授权"
                                    frame:NSMakeRect(20, 102, W - 40, 24)
                                     font:[NSFont systemFontOfSize:17.5 weight:NSFontWeightSemibold]
                                    color:[NSColor labelColor]];
    gTitle.alignment = NSTextAlignmentCenter;
    [self.gateContainer addSubview:gTitle];

    NSTextField *gSub = [self makeLabel:@"需同时开启全部 3 项权限与内核虚拟 HID 驱动方可使用"
                                  frame:NSMakeRect(16, 129, W - 32, 18)
                                   font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular]
                                  color:[NSColor secondaryLabelColor]];
    gSub.alignment = NSTextAlignmentCenter;
    [self.gateContainer addSubview:gSub];

    SDCardView *gCard = [[[SDCardView alloc] initWithFrame:NSMakeRect(18, 160, W - 36, 198)] autorelease];
    [self.gateContainer addSubview:gCard];

    // Row 1: Screen Recording
    SDIconBadgeView *srIcon = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(14, 17, 32, 32)] autorelease];
    srIcon.symbolName = @"rectangle.inset.filled.and.person.filled";
    srIcon.activeTint = YES;
    [gCard addSubview:srIcon];
    [gCard addSubview:[self makeLabel:@"1. 屏幕录制权限"
                                frame:NSMakeRect(56, 13, 160, 19)
                                 font:[NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium]
                                color:[NSColor labelColor]]];
    [gCard addSubview:[self makeLabel:@"通过 SkyLight 镜像防截屏窗口"
                                frame:NSMakeRect(56, 34, 170, 16)
                                 font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                color:[NSColor secondaryLabelColor]]];
    self.gateSRBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(232, 19, 78, 28)] autorelease];
    self.gateSRBtn.title = @"前往授权";
    self.gateSRBtn.primaryStyle = YES;
    self.gateSRBtn.target = self;
    self.gateSRBtn.action = @selector(openScreenRecSettings:);
    [gCard addSubview:self.gateSRBtn];

    self.gateSRDoneLabel = [self makeLabel:@"✓ 已授权"
                                     frame:NSMakeRect(232, 24, 78, 18)
                                      font:[NSFont systemFontOfSize:12.0 weight:NSFontWeightMedium]
                                     color:[NSColor systemGreenColor]];
    self.gateSRDoneLabel.alignment = NSTextAlignmentRight;
    self.gateSRDoneLabel.hidden = YES;
    [gCard addSubview:self.gateSRDoneLabel];

    [gCard addSubview:[[[SDDividerView alloc] initWithFrame:NSMakeRect(16, 66, W - 68, 1)] autorelease]];

    // Row 2: Accessibility
    SDIconBadgeView *axIcon = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(14, 83, 32, 32)] autorelease];
    axIcon.symbolName = @"hand.raised.fill";
    axIcon.activeTint = YES;
    [gCard addSubview:axIcon];
    [gCard addSubview:[self makeLabel:@"2. 辅助功能权限"
                                frame:NSMakeRect(56, 79, 160, 19)
                                 font:[NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium]
                                color:[NSColor labelColor]]];
    [gCard addSubview:[self makeLabel:@"拦截合成输入并转交内核 HID"
                                frame:NSMakeRect(56, 100, 170, 16)
                                 font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                color:[NSColor secondaryLabelColor]]];
    self.gateAXBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(232, 85, 78, 28)] autorelease];
    self.gateAXBtn.title = @"前往授权";
    self.gateAXBtn.primaryStyle = YES;
    self.gateAXBtn.target = self;
    self.gateAXBtn.action = @selector(openAccessibilitySettings:);
    [gCard addSubview:self.gateAXBtn];

    self.gateAXDoneLabel = [self makeLabel:@"✓ 已授权"
                                     frame:NSMakeRect(232, 90, 78, 18)
                                      font:[NSFont systemFontOfSize:12.0 weight:NSFontWeightMedium]
                                     color:[NSColor systemGreenColor]];
    self.gateAXDoneLabel.alignment = NSTextAlignmentRight;
    self.gateAXDoneLabel.hidden = YES;
    [gCard addSubview:self.gateAXDoneLabel];

    [gCard addSubview:[[[SDDividerView alloc] initWithFrame:NSMakeRect(16, 132, W - 68, 1)] autorelease]];

    // Row 3: Mandatory Kernel Virtual HID Driver
    SDIconBadgeView *vhidIcon = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(14, 149, 32, 32)] autorelease];
    vhidIcon.symbolName = @"cpu";
    vhidIcon.activeTint = YES;
    [gCard addSubview:vhidIcon];
    [gCard addSubview:[self makeLabel:@"3. 内核虚拟 HID 驱动"
                                frame:NSMakeRect(56, 145, 160, 19)
                                 font:[NSFont systemFontOfSize:13.0 weight:NSFontWeightMedium]
                                color:[NSColor labelColor]]];
    self.gateVHIDSubLabel = [self makeLabel:@"DriverKit 原生虚拟键鼠（免关 SIP）"
                                      frame:NSMakeRect(56, 166, 174, 16)
                                       font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                      color:[NSColor secondaryLabelColor]];
    [gCard addSubview:self.gateVHIDSubLabel];

    self.gateVHIDBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect(232, 151, 78, 28)] autorelease];
    self.gateVHIDBtn.title = @"一键安装";
    self.gateVHIDBtn.primaryStyle = YES;
    self.gateVHIDBtn.target = self;
    self.gateVHIDBtn.action = @selector(installOrAuthorizeVHID:);
    [gCard addSubview:self.gateVHIDBtn];

    self.gateVHIDDoneLabel = [self makeLabel:@"✓ 已就绪"
                                       frame:NSMakeRect(232, 156, 78, 18)
                                        font:[NSFont systemFontOfSize:12.0 weight:NSFontWeightMedium]
                                       color:[NSColor systemGreenColor]];
    self.gateVHIDDoneLabel.alignment = NSTextAlignmentRight;
    self.gateVHIDDoneLabel.hidden = YES;
    [gCard addSubview:self.gateVHIDDoneLabel];

    self.gateFootLabel = [self makeLabel:@"三项全部就绪后自动解锁主界面 · 支持随时一键卸载"
                                   frame:NSMakeRect(16, 374, W - 32, 16)
                                    font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                   color:[NSColor tertiaryLabelColor]];
    self.gateFootLabel.alignment = NSTextAlignmentCenter;
    [self.gateContainer addSubview:self.gateFootLabel];

    SDPillButton *gateUninstBtn = [[[SDPillButton alloc] initWithFrame:NSMakeRect((W - 148.0) * 0.5, 394, 148, 22)] autorelease];
    gateUninstBtn.title = @"一键卸载已装内核驱动";
    gateUninstBtn.primaryStyle = NO;
    gateUninstBtn.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightRegular];
    gateUninstBtn.target = self;
    gateUninstBtn.action = @selector(uninstallVHID:);
    [self.gateContainer addSubview:gateUninstBtn];

    // ---------- B. Main control panel (unlocked ONLY when all 3 prerequisites pass) ----------
    SDFlippedView *mc = [[SDFlippedView alloc] initWithFrame:NSMakeRect(0, 0, W, mainH)];
    mc.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [bg addSubview:mc];
    self.mainContainer = mc;
    [mc release];

    SDHeroIconView *hero = [[[SDHeroIconView alloc] initWithFrame:NSMakeRect(18, 35, 42, 42)] autorelease];
    [self.mainContainer addSubview:hero];

    [self.mainContainer addSubview:[self makeLabel:@"SkyPro"
                                             frame:NSMakeRect(70, 37, 170, 22)
                                              font:[NSFont systemFontOfSize:17.0 weight:NSFontWeightSemibold]
                                             color:[NSColor labelColor]]];
    [self.mainContainer addSubview:[self makeLabel:@"天空上的老司机 · 内核级镜像与 HID"
                                             frame:NSMakeRect(70, 59, 200, 16)
                                              font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                             color:[NSColor secondaryLabelColor]]];

    self.headerPill = [[[SDStatusPillView alloc] initWithFrame:NSMakeRect(W - 18 - 76, 44, 76, 24)] autorelease];
    [self.headerPill setText:@"保护中" tone:1];
    [self.mainContainer addSubview:self.headerPill];

    // Card 1: Window Mirroring
    SDCardView *mirrorCard = [[[SDCardView alloc] initWithFrame:NSMakeRect(18, 92, W - 36, 66)] autorelease];
    [self.mainContainer addSubview:mirrorCard];

    self.mirrorIconBadge = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(14, 16, 34, 34)] autorelease];
    self.mirrorIconBadge.symbolName = @"rectangle.on.rectangle";
    self.mirrorIconBadge.activeTint = YES;
    [mirrorCard addSubview:self.mirrorIconBadge];

    [mirrorCard addSubview:[self makeLabel:@"防截屏镜像"
                                     frame:NSMakeRect(58, 14, 190, 19)
                                      font:[NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold]
                                     color:[NSColor labelColor]]];
    self.mirrorSubLabel = [self makeLabel:@"全局自动镜像全部防截屏窗口"
                                    frame:NSMakeRect(58, 35, 200, 16)
                                     font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                    color:[NSColor secondaryLabelColor]];
    [mirrorCard addSubview:self.mirrorSubLabel];

    self.mirrorSwitch = [[[NSSwitch alloc] initWithFrame:NSMakeRect(268, 21, 42, 24)] autorelease];
    self.mirrorSwitch.controlSize = NSControlSizeSmall;
    self.mirrorSwitch.target = self;
    self.mirrorSwitch.action = @selector(mirrorSwitchChanged:);
    [mirrorCard addSubview:self.mirrorSwitch];

    // Card 2: Pure Kernel Virtual HID Input (Mode 1 removed)
    SDCardView *vhidCard = [[[SDCardView alloc] initWithFrame:NSMakeRect(18, 170, W - 36, 70)] autorelease];
    [self.mainContainer addSubview:vhidCard];

    self.vhidIconBadge = [[[SDIconBadgeView alloc] initWithFrame:NSMakeRect(14, 18, 34, 34)] autorelease];
    self.vhidIconBadge.symbolName = @"cpu";
    self.vhidIconBadge.activeTint = YES;
    [vhidCard addSubview:self.vhidIconBadge];

    [vhidCard addSubview:[self makeLabel:@"内核虚拟 HID"
                                   frame:NSMakeRect(58, 15, 110, 19)
                                    font:[NSFont systemFontOfSize:13.5 weight:NSFontWeightSemibold]
                                   color:[NSColor labelColor]]];

    self.vhidReadyPill = [[[SDStatusPillView alloc] initWithFrame:NSMakeRect(156, 14, 62, 20)] autorelease];
    [self.vhidReadyPill setText:@"内核就绪" tone:1];
    [vhidCard addSubview:self.vhidReadyPill];

    self.vhidSubLabel = [self makeLabel:@"IOHID DriverKit 原生硬件事件"
                                  frame:NSMakeRect(58, 37, 200, 16)
                                   font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                  color:[NSColor secondaryLabelColor]];
    [vhidCard addSubview:self.vhidSubLabel];

    self.vhidSwitch = [[[NSSwitch alloc] initWithFrame:NSMakeRect(268, 23, 42, 24)] autorelease];
    self.vhidSwitch.controlSize = NSControlSizeSmall;
    self.vhidSwitch.target = self;
    self.vhidSwitch.action = @selector(vhidSwitchChanged:);
    [vhidCard addSubview:self.vhidSwitch];

    // Footer bar
    self.footerBar = [[[SDFlippedView alloc] initWithFrame:NSMakeRect(18, 250, W - 36, 28)] autorelease];
    [self.mainContainer addSubview:self.footerBar];

    self.footerStatusLabel = [self makeLabel:@"内核级全局保护就绪"
                                       frame:NSMakeRect(4, 6, W - 36 - 36, 16)
                                        font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular]
                                       color:[NSColor secondaryLabelColor]];
    self.footerStatusLabel.alignment = NSTextAlignmentLeft;
    [self.footerBar addSubview:self.footerStatusLabel];

    self.moreMenuBtn = [[[NSButton alloc] initWithFrame:NSMakeRect(W - 36 - 26, 2, 26, 24)] autorelease];
    self.moreMenuBtn.bordered = NO;
    self.moreMenuBtn.image = sdSymbolImage(@"ellipsis.circle", 15.0, NSFontWeightRegular, [NSColor secondaryLabelColor]);
    self.moreMenuBtn.toolTip = @"更多操作（含一键卸载内核驱动）";
    self.moreMenuBtn.target = self;
    self.moreMenuBtn.action = @selector(showMoreMenu:);
    [self.footerBar addSubview:self.moreMenuBtn];

    [self buildMoreMenu];

    self.mainWindow = w;
    [w release];
    self.lastLayoutWasGate = !self.needsSetupGate;
    [self updateLayoutAnimated:NO];
}

- (void)updateLayoutAnimated:(BOOL)animated {
    if (!self.mainWindow) return;
    BOOL showGate = self.needsSetupGate;

    self.gateContainer.hidden = !showGate;
    self.mainContainer.hidden = showGate;

    if (self.lastLayoutWasGate == showGate) return;
    self.lastLayoutWasGate = showGate;

    CGFloat targetH = showGate ? 426.0 : 290.0;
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
        self.toastUntilUsec = sdNowUsec() + 4000000ULL;
        if (self.footerStatusLabel) self.footerStatusLabel.stringValue = msg ?: @"";
        if (self.gateFootLabel && self.needsSetupGate) self.gateFootLabel.stringValue = msg ?: @"";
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
    if (self.gateVHIDBtn) self.gateVHIDBtn.enabled = NO;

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
                if (self.gateVHIDBtn) self.gateVHIDBtn.enabled = YES;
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
        if (self.gateVHIDBtn) self.gateVHIDBtn.enabled = YES;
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
                if (self.gateVHIDBtn) self.gateVHIDBtn.enabled = YES;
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
            if (self.gateVHIDBtn) self.gateVHIDBtn.enabled = YES;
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
    if (self.gateVHIDBtn) self.gateVHIDBtn.enabled = NO;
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
            if (self.gateVHIDBtn) self.gateVHIDBtn.enabled = YES;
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

    // Continuously enforce ALL 3 mandatory prerequisites (Screen Recording + Accessibility + Kernel Virtual HID)
    int sr = CGPreflightScreenCaptureAccess() ? 1 : 0;
    int ax = AXIsProcessTrusted() ? 1 : 0;
    atomic_store(&gAXTrusted, ax);

    SDBridgeReply v;
    int vOn = 0;
    sdVHIDGetStatusSnapshot(&v, &vOn);
    int vhidReady = (vOn && v.connected && !v.version_mismatch && v.kbd_ready && v.pointing_ready) ? 1 : 0;

    BOOL allReady = (sr && ax && vhidReady);
    sdSyncPrerequisitesState(allReady);

    if (!allReady) {
        if (!self.needsSetupGate) {
            sdMirrorClearAllOnMain();
        }
        self.needsSetupGate = YES;
    } else if (self.needsSetupGate) {
        self.needsSetupGate = NO;
    }

    [self refreshChecks];

    unsigned long long totalVHID = atomic_load(&gMode2ARelayCount);
    int mirrorWin = atomic_load(&gMirrorWindows);
    if (!allReady) {
        self.statusInfoItem.title = @"未就绪 · 请先完成权限与内核驱动授权";
    } else {
        self.statusInfoItem.title = [NSString stringWithFormat:@"%s · 镜像 %d 窗 · 内核 HID %llu 次",
                                     sdInputModeKey(atomic_load(&gInputMode)), mirrorWin, totalVHID];
    }

    if (!self.mainWindow) return;

    [self updateLayoutAnimated:YES];

    if (self.needsSetupGate) {
        self.gateSRBtn.hidden       = (sr != 0);
        self.gateSRDoneLabel.hidden = (sr == 0);
        self.gateAXBtn.hidden       = (ax != 0);
        self.gateAXDoneLabel.hidden = (ax == 0);

        if (vhidReady) {
            self.gateVHIDBtn.hidden       = YES;
            self.gateVHIDDoneLabel.hidden = NO;
            self.gateVHIDSubLabel.stringValue = @"DriverKit 内核虚拟键鼠已就绪";
        } else {
            self.gateVHIDBtn.hidden       = NO;
            self.gateVHIDDoneLabel.hidden = YES;
            if (vOn && v.connected && !v.version_mismatch) {
                self.gateVHIDBtn.title = @"前往授权";
                self.gateVHIDSubLabel.stringValue = @"已安装，请在系统设置允许驱动扩展";
            } else if (vOn && v.connected && v.version_mismatch) {
                self.gateVHIDBtn.title = @"重新安装";
                self.gateVHIDSubLabel.stringValue = @"驱动版本不匹配，需重新安装 v9.0.0";
            } else {
                self.gateVHIDBtn.title = @"一键安装";
                self.gateVHIDSubLabel.stringValue = @"必须安装 DriverKit 内核驱动（免关 SIP）";
            }
            self.gateVHIDBtn.needsDisplay = YES;
        }
        if (self.toastMessage && sdNowUsec() < self.toastUntilUsec) {
            self.gateFootLabel.stringValue = self.toastMessage;
        } else {
            self.gateFootLabel.stringValue = @"三项全部就绪后自动解锁主界面 · 支持随时一键卸载";
        }
        return;
    }

    int protCnt  = sdMirrorTrackedProtectedCount();
    int mirrorOn = atomic_load(&gMirrorEnabled);
    int mode     = atomic_load(&gInputMode);

    BOOL activeAny = (mirrorOn || mode == SDInputModeKarabinerVHID);
    if (activeAny) {
        [self.headerPill setText:@"保护中" tone:1];
    } else {
        [self.headerPill setText:@"已暂停" tone:0];
    }

    self.mirrorSwitch.state = mirrorOn ? NSControlStateValueOn : NSControlStateValueOff;
    self.mirrorIconBadge.activeTint = (mirrorOn != 0);
    self.mirrorIconBadge.dimmed = (mirrorOn == 0);
    self.mirrorIconBadge.needsDisplay = YES;
    if (!mirrorOn) {
        self.mirrorSubLabel.stringValue = @"已关闭 · 暂停镜像防截屏窗口";
    } else if (protCnt > 0) {
        self.mirrorSubLabel.stringValue = [NSString stringWithFormat:@"全局生效 · 正镜像 %d 个防截屏窗口", protCnt];
    } else {
        self.mirrorSubLabel.stringValue = @"全局生效 · 自动镜像全部防截屏窗口";
    }

    BOOL vhidOn = (mode == SDInputModeKarabinerVHID);
    self.vhidSwitch.state = vhidOn ? NSControlStateValueOn : NSControlStateValueOff;
    self.vhidIconBadge.activeTint = vhidOn;
    self.vhidIconBadge.dimmed = !vhidOn;
    self.vhidIconBadge.needsDisplay = YES;
    [self.vhidReadyPill setText:(vhidOn ? @"内核就绪" : @"已暂停") tone:(vhidOn ? 1 : 0)];
    self.vhidSubLabel.stringValue = vhidOn
        ? @"IOHID DriverKit 原生硬件事件 · 零应用层改写"
        : @"已暂停 · 未拦截系统合成输入";

    if (self.toastMessage && sdNowUsec() < self.toastUntilUsec) {
        self.footerStatusLabel.stringValue = self.toastMessage;
    } else if (!vhidOn) {
        self.footerStatusLabel.stringValue = @"内核虚拟 HID 已暂停 · 零负载";
    } else if (totalVHID > 0) {
        self.footerStatusLabel.stringValue = [NSString stringWithFormat:@"内核实时保护中 · 已转发 %llu 次 HID", totalVHID];
    } else if (atomic_load(&gTapReady)) {
        self.footerStatusLabel.stringValue = @"内核实时保护就绪 · 200Hz 低延迟";
    } else {
        self.footerStatusLabel.stringValue = @"等待监听启动";
    }
}

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    sdLog("SkyPro v3.4 terminating");
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    [self.statusTimer invalidate];
    sdMirrorClearAllOnMain();
    sdVHIDSendReset();
    sdCleanupControlSocket();
}

@end
