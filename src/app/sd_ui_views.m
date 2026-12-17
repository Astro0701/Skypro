// sd_ui_views.m — Minimalist native macOS visual components

#import "sd_ui_views.h"
#import <QuartzCore/QuartzCore.h>
#include <math.h>

BOOL sdViewIsDark(NSView *v) {
    NSAppearance *ap = v ? v.effectiveAppearance : [NSApp effectiveAppearance];
    NSAppearanceName best = [ap bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    return [best isEqualToString:NSAppearanceNameDarkAqua];
}

NSColor *sdAccentBlue(void) {
    return [NSColor colorWithSRGBRed:0.118 green:0.588 blue:0.980 alpha:1.0];
}

NSImage *sdSymbolImage(NSString *name, CGFloat ptSize, NSFontWeight weight, NSColor *tint) {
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

void sdDrawPilotPlaneGlyph(CGContextRef ctx, CGRect rect, CGColorRef color, CGFloat strokeScale) {
    CGFloat w  = rect.size.width;
    CGFloat h  = rect.size.height;
    CGFloat ox = rect.origin.x;
    CGFloat oy = rect.origin.y;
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

    // 1. Fuselage & tail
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

    // 2. Wing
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

    // 3. Propeller
    CGContextSetLineWidth(ctx, thinLW);
    CGPoint pr0 = SDGP(0.83, 0.395), pr1 = SDGP(0.885, 0.395);
    CGPoint pr2 = SDGP(0.895, 0.235), pr3 = SDGP(0.895, 0.555);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, pr0.x, pr0.y);
    CGContextAddLineToPoint(ctx, pr1.x, pr1.y);
    CGContextMoveToPoint(ctx, pr2.x, pr2.y);
    CGContextAddLineToPoint(ctx, pr3.x, pr3.y);
    CGContextStrokePath(ctx);

    // 4. Pilot & scarf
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

    // Trailing speed line
    CGContextSetLineWidth(ctx, thinLW * 0.72);
    CGPoint v0 = SDGP(0.12, 0.26), v1 = SDGP(0.24, 0.26);
    CGContextBeginPath(ctx);
    CGContextMoveToPoint(ctx, v0.x, v0.y);
    CGContextAddLineToPoint(ctx, v1.x, v1.y);
    CGContextStrokePath(ctx);

    CGContextRestoreGState(ctx);
    #undef SDGP
}

@implementation SDFlippedView
- (BOOL)isFlipped { return YES; }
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
    NSGradient *grad = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:0.10 green:0.23 blue:0.48 alpha:1.0]
                                                     endingColor:[NSColor colorWithSRGBRed:0.035 green:0.09 blue:0.22 alpha:1.0]];
    [grad drawInRect:self.bounds angle:-90.0];
    [grad release];

    CGRect inset = CGRectInset(b, b.size.width * 0.09, b.size.height * 0.09);
    sdDrawPilotPlaneGlyph(ctx, inset, [[NSColor whiteColor] CGColor], 1.12);
    [NSGraphicsContext restoreGraphicsState];
}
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
