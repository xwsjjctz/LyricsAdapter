// SPDX-License-Identifier: GPL-3.0-only
// Ported 2026-12-25 from legacy/electron/native/macos-statusbar-native/src/addon.mm.
// Keep its AppKit drawing, tracking and optical alignment. The Swift player
// owns the NSStatusItem and receives typed actions in place of N-API.
#import "StatusLyricsAppKit.h"

static const CGFloat kControlStripWidth = 120.0;

static NSUInteger Utf16IndexForGraphemeCount(NSString* text, NSUInteger count) {
  if (count == 0 || text.length == 0) return 0;

  __block NSUInteger graphemes = 0;
  __block NSUInteger utf16Index = 0;
  [text enumerateSubstringsInRange:NSMakeRange(0, text.length)
                           options:NSStringEnumerationByComposedCharacterSequences
                        usingBlock:^(NSString* _Nullable substring,
                                     NSRange substringRange,
                                     NSRange enclosingRange,
                                     BOOL* stop) {
    (void)substring;
    (void)enclosingRange;
    utf16Index = NSMaxRange(substringRange);
    graphemes += 1;
    if (graphemes >= count) *stop = YES;
  }];
  return utf16Index;
}

@interface LALyricsStatusView ()
@property(nonatomic, copy) NSString* lyricText;
@property(nonatomic) NSUInteger highlightedGraphemes;
@property(nonatomic) BOOL playing;
@property(nonatomic) BOOL pointerInside;
@property(nonatomic, strong) NSTrackingArea* pointerTrackingArea;
@property(nonatomic, strong) NSImageView* previousImageView;
@property(nonatomic, strong) NSImageView* toggleImageView;
@property(nonatomic, strong) NSImageView* nextImageView;
@end

@implementation LALyricsStatusView

- (instancetype)initWithFrame:(NSRect)frameRect {
  self = [super initWithFrame:frameRect];
  if (self == nil) return nil;

  _lyricText = @"";
  _previousImageView = [self createSymbolImageView:@"backward.end.fill"];
  _toggleImageView = [self createSymbolImageView:@"play.fill"];
  _nextImageView = [self createSymbolImageView:@"forward.end.fill"];
  [_previousImageView setAccessibilityLabel:@"上一首"];
  [_toggleImageView setAccessibilityLabel:@"播放"];
  [_nextImageView setAccessibilityLabel:@"下一首"];
  [self addSubview:_previousImageView];
  [self addSubview:_toggleImageView];
  [self addSubview:_nextImageView];
  [self setControlsHidden:YES];
  return self;
}

- (NSImageView*)createSymbolImageView:(NSString*)symbolName {
  NSImageView* imageView = [[NSImageView alloc] initWithFrame:NSZeroRect];
  imageView.imageScaling = NSImageScaleProportionallyDown;
  imageView.contentTintColor = NSColor.labelColor;
  imageView.image = [self symbolImage:symbolName];
  return imageView;
}

- (NSImage*)symbolImage:(NSString*)symbolName {
  NSImage* image = [NSImage imageWithSystemSymbolName:symbolName
                             accessibilityDescription:nil];
  NSImageSymbolConfiguration* configuration =
      [NSImageSymbolConfiguration configurationWithPointSize:14.0
                                                       weight:NSFontWeightSemibold];
  image = [image imageWithSymbolConfiguration:configuration];
  [image setTemplate:YES];
  return image;
}

- (void)updateText:(NSString *)text highlighted:(NSUInteger)highlighted playing:(BOOL)playing {
  self.lyricText = text;
  self.highlightedGraphemes = highlighted;
  self.playing = playing;
  [self refreshPointerInside];
  [self setNeedsDisplay:YES];
}

- (void)setControlsHidden:(BOOL)hidden {
  self.previousImageView.hidden = hidden;
  self.toggleImageView.hidden = hidden;
  self.nextImageView.hidden = hidden;
}

- (void)setPlaying:(BOOL)playing {
  if (_playing == playing && self.toggleImageView.image != nil) return;
  _playing = playing;
  [self.toggleImageView setAccessibilityLabel:playing ? @"暂停" : @"播放"];
  self.toggleImageView.image = [self symbolImage:(playing ? @"pause.fill" : @"play.fill")];
}

- (void)layout {
  [super layout];
  CGFloat stripWidth = MIN(self.bounds.size.width, kControlStripWidth);
  CGFloat regionWidth = stripWidth / 3.0;
  CGFloat originX = NSMidX(self.bounds) - stripWidth / 2.0;
  CGFloat iconSize = MIN(16.0, MAX(0.0, self.bounds.size.height - 4.0));
  CGFloat iconY = NSMidY(self.bounds) - iconSize / 2.0;
  NSArray<NSImageView*>* images = @[
    self.previousImageView,
    self.toggleImageView,
    self.nextImageView,
  ];
  [images enumerateObjectsUsingBlock:^(NSImageView* imageView,
                                       NSUInteger index, BOOL* stop) {
    (void)stop;
    CGFloat centerX = originX + regionWidth * ((CGFloat)index + 0.5);
    // The middle SF Symbols sit slightly high beside the previous/next glyphs.
    // Apply the same optical correction to both play and pause so switching
    // playback state cannot move the perceived control centre.
    CGFloat opticalYOffset = imageView == self.toggleImageView ? -0.75 : 0.0;
    imageView.frame = NSMakeRect(centerX - iconSize / 2.0,
                                 iconY + opticalYOffset,
                                 iconSize, iconSize);
  }];
}

- (BOOL)containsCurrentPointer {
  if (!self.window || self.hiddenOrHasHiddenAncestor) return NO;
  NSPoint point = [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
  return NSMouseInRect(point, self.visibleRect, self.isFlipped);
}

- (void)setPointerInsideAndRefresh:(BOOL)inside {
  if (self.pointerInside == inside) return;
  self.pointerInside = inside;
  [self setControlsHidden:!inside];
  [self setNeedsDisplay:YES];
}

- (void)refreshPointerInside {
  [self setPointerInsideAndRefresh:[self containsCurrentPointer]];
}

- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  // InVisibleRect tracks resizing itself. Recreating it during playback/layout
  // produces spurious exits on macOS 26 even though the pointer never moved.
  if (!self.pointerTrackingArea) {
    self.pointerTrackingArea = [[NSTrackingArea alloc]
        initWithRect:NSZeroRect
             options:(NSTrackingMouseEnteredAndExited |
                      NSTrackingActiveAlways | NSTrackingInVisibleRect)
               owner:self userInfo:nil];
    [self addTrackingArea:self.pointerTrackingArea];
  }
  [self refreshPointerInside];
}

- (void)mouseEntered:(NSEvent*)event {
  (void)event;
  [self setPointerInsideAndRefresh:YES];
}

- (void)mouseExited:(NSEvent*)event {
  (void)event;
  [self setPointerInsideAndRefresh:NO];
}

- (void)mouseDown:(NSEvent*)event {
  (void)event;
  [self refreshPointerInside];
  if (!self.pointerInside) return;
  // Status-bar mouse events report locationInWindow as the window centre on
  // recent macOS releases, which made every click hit the middle control.
  // The global pointer location stays accurate, so hit-test from it instead.
  NSPoint windowPoint = [self.window convertPointFromScreen:NSEvent.mouseLocation];
  [self performControlAtPoint:[self convertPoint:windowPoint fromView:nil]];
}

- (void)performControlAtPoint:(NSPoint)point {
  if (!self.onAction || !NSMouseInRect(point, self.bounds, self.isFlipped)) return;
  CGFloat stripWidth = MIN(self.bounds.size.width, kControlStripWidth);
  CGFloat originX = NSMidX(self.bounds) - stripWidth / 2.0;
  if (point.x < originX || point.x >= originX + stripWidth) return;

  CGFloat ratio = (point.x - originX) / stripWidth;
  if (ratio < 1.0 / 3.0) {
    self.onAction(LAStatusActionPrevious);
  } else if (ratio < 2.0 / 3.0) {
    self.onAction(LAStatusActionTogglePlay);
  } else {
    self.onAction(LAStatusActionNext);
  }
}

- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  self.previousImageView.contentTintColor = NSColor.labelColor;
  self.toggleImageView.contentTintColor = NSColor.labelColor;
  self.nextImageView.contentTintColor = NSColor.labelColor;
  [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
  [super drawRect:dirtyRect];
  NSString* text = self.lyricText;
  if (self.pointerInside || text.length == 0) return;

  NSMutableParagraphStyle* paragraph = [[NSMutableParagraphStyle alloc] init];
  paragraph.alignment = NSTextAlignmentCenter;
  paragraph.lineBreakMode = NSLineBreakByClipping;

  // On recent macOS releases, monospacedSystemFontOfSize:weight: can return nil
  // during background NSStatusItem replicant snapshots. Never build an
  // NSDictionary literal from nullable AppKit lookups.
  static NSFont* cachedFont = nil;
  NSFont* font = cachedFont;
  if (font == nil) {
    font = [NSFont monospacedSystemFontOfSize:14.0 weight:NSFontWeightSemibold];
    if (font == nil) font = [NSFont systemFontOfSize:14.0 weight:NSFontWeightSemibold];
    if (font == nil) font = [NSFont userFixedPitchFontOfSize:14.0];
    if (font == nil) font = [NSFont systemFontOfSize:14.0];
    if (font != nil) cachedFont = font;
  }

  NSMutableDictionary<NSAttributedStringKey, id>* attributes =
      [NSMutableDictionary dictionaryWithCapacity:3];
  if (font != nil) attributes[NSFontAttributeName] = font;
  NSColor* foreground = NSColor.labelColor ?: NSColor.textColor;
  if (foreground != nil) attributes[NSForegroundColorAttributeName] = foreground;
  if (paragraph != nil) attributes[NSParagraphStyleAttributeName] = paragraph;

  NSMutableAttributedString* lyric =
      [[NSMutableAttributedString alloc] initWithString:text
                                             attributes:attributes];
  NSUInteger highlightedLength = Utf16IndexForGraphemeCount(
      text, self.highlightedGraphemes);
  NSColor* highlightColor = NSColor.systemYellowColor;
  if (highlightedLength > 0 && highlightColor != nil) {
    [lyric addAttribute:NSForegroundColorAttributeName
                  value:highlightColor
                  range:NSMakeRange(0, MIN(highlightedLength, text.length))];
  }

  CGFloat lineHeight = lyric.size.height;
  NSRect textRect = NSInsetRect(self.bounds, 6.0, 0.0);
  // Centring the font's full line box leaves its visible ink slightly low in
  // the menu bar. One point of optical lift aligns it with adjacent icons.
  textRect.origin.y = floor(NSMidY(self.bounds) - lineHeight / 2.0) + 1.0;
  textRect.size.height = ceil(lineHeight);
  [lyric drawWithRect:textRect
              options:(NSStringDrawingUsesLineFragmentOrigin |
                       NSStringDrawingTruncatesLastVisibleLine)];
}

@end
