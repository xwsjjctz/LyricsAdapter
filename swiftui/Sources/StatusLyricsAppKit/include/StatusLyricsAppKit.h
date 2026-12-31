// SPDX-License-Identifier: GPL-3.0-only
// AppKit portion of legacy/electron/native/macos-statusbar-native/src/addon.mm; no Node runtime.
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LAStatusAction) {
  LAStatusActionPrevious,
  LAStatusActionTogglePlay,
  LAStatusActionNext,
};

@interface LALyricsStatusView : NSView
@property(nonatomic, copy, nullable) void (^onAction)(LAStatusAction action);

- (void)updateText:(NSString *)text
       highlighted:(NSUInteger)highlighted
           playing:(BOOL)playing NS_SWIFT_NAME(update(text:highlighted:playing:));

/// Hit testing is in view coordinates, never NSEvent.locationInWindow.
- (void)performControlAtPoint:(NSPoint)point NS_SWIFT_NAME(performControl(at:));
@end

NS_ASSUME_NONNULL_END
