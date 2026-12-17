// sd_ui_views.h — Minimalist native macOS custom UI components (light/dark adaptive)

#ifndef SD_UI_VIEWS_H
#define SD_UI_VIEWS_H

#import <Cocoa/Cocoa.h>

BOOL     sdViewIsDark(NSView *v);
NSColor *sdAccentBlue(void);
NSImage *sdSymbolImage(NSString *name, CGFloat ptSize, NSFontWeight weight, NSColor *tint);
void     sdDrawPilotPlaneGlyph(CGContextRef ctx, CGRect rect, CGColorRef color, CGFloat strokeScale);

@interface SDFlippedView : NSView
@end

@interface SDCardView : NSView
@end

@interface SDDividerView : NSView
@end

@interface SDHeroIconView : NSView
@end

// tone: 0=gray, 1=green, 2=amber, 3=blue
@interface SDStatusPillView : NSView
@property (nonatomic, copy) NSString *pillText;
@property (nonatomic, assign) int tone;
- (void)setText:(NSString *)text tone:(int)tone;
@end

@interface SDPillButton : NSButton
@property (nonatomic, assign) BOOL primaryStyle;
@property (nonatomic, assign) BOOL hovered;
@end

@interface SDIconBadgeView : NSView
@property (nonatomic, copy) NSString *symbolName;
@property (nonatomic, assign) BOOL activeTint;
@property (nonatomic, assign) BOOL dimmed;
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
- (instancetype)initWithFrame:(NSRect)frameRect modeTag:(int)tag symbol:(NSString *)sym title:(NSString *)title subtitle:(NSString *)sub;
- (void)syncAppearance;
@end

#endif // SD_UI_VIEWS_H
