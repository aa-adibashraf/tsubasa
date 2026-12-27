// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Tsubasa's native look, shared by the strip, the tab bar and the command panel:
// colours from the core's sRGB values, system fonts and symbols, Liquid Glass
// (NSGlassEffectView; a visual effect view before macOS 26), and the few views
// everything is made of. Internal to libtsubasa_mac.

#ifndef TSUBASA_STYLE_H_
#define TSUBASA_STYLE_H_

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

#include "tsubasa_core.h"

NS_ASSUME_NONNULL_BEGIN

typedef uint64_t TsubasaTab;

NSColor* TsubasaColor(TsubasaRgb c, CGFloat alpha);
// The chrome's foreground over the current space.
NSColor* TsubasaFg(const TsubasaLook& look, CGFloat alpha);
NSFont* TsubasaFont(CGFloat size, NSFontWeight weight);
NSFont* TsubasaMono(CGFloat size, NSFontWeight weight);
NSImage* _Nullable TsubasaSymbol(NSString* name, CGFloat size, NSFontWeight weight);
NSTextField* TsubasaLabel(NSString* text, NSFont* font, NSColor* color);
// A label's text width (truncating labels have no intrinsic width).
CGFloat TsubasaTextWidth(NSTextField* label);
NSAppearance* TsubasaAppearance(const TsubasaLook& look);
// Sets a view's appearance only when it changes (setting it restyles the subtree).
void TsubasaSetAppearance(NSView* view, const TsubasaLook& look);
// The parts of the look the chrome is drawn with, as a string to compare.
NSString* TsubasaLookKey(const TsubasaLook& look);

// Glass with a corner radius. Its content view (TsubasaGlassContent) is a flipped
// TsubasaPassView filling it. `strong`: a surface text sits on for long (the
// command panel, popover-like groups) gets a tint so it reads over anything.
// Tsubasa's glass reads over anything, light wallpapers and white pages included: a dark tint
// with light contents. The look its contents draw with, and the tint.
TsubasaLook TsubasaGlassLook(TsubasaLook look);
NSColor* TsubasaGlassTint(void);
// Darkens a glass view with a layer under its contents (the glass's own tint barely shows).
void TsubasaShadeGlass(NSView* glass, CGFloat radius);
// How far a tint inside glass runs past the glass's edges (0: it fits them). Liquid Glass clips its
// contents to its own shape, but its corners aren't a CALayer's: a tint cut to the same radius
// leaves the glass's light rim showing round it (a second, rounder corner and a line along the
// top). Run past the edges, the glass alone shapes it. Seen on macOS 27; 0 where it isn't checked.
CGFloat TsubasaGlassBleed(void);

NSView* TsubasaMakeGlass(CGFloat radius, BOOL strong);
NSView* TsubasaGlassContent(NSView* glass);
void TsubasaSetGlassRadius(NSView* glass, CGFloat radius);
// The glass's corners that sit in the window's (1 bottom left, 2 bottom right, 4 top left, 8 top right)
// take `radius`, to be concentric with it (macOS 27; before it they keep the glass's own).
void TsubasaSetGlassWindowCorners(NSView* glass, uint32_t corners, CGFloat radius);
void TsubasaSetGlassTint(NSView* glass, NSColor* _Nullable tint);
// A container that merges nearby glass (NSGlassEffectContainerView), or a
// plain pass view before macOS 26. Add glass to TsubasaGlassContent of it.
NSView* TsubasaMakeGlassGroup(void);

// Animates a layer property from its presentation value to `to` (and sets it).
void TsubasaAnimate(CALayer* layer, NSString* key, id _Nullable to, CFTimeInterval duration);
// A transform scaling about the centre of a view-backed layer (whose anchor
// point is its origin).
CATransform3D TsubasaScaleAboutCentre(CGSize size, CGFloat scale, CGFloat dy);

// Something the pointer can be over. The controller hit-tests every move and
// tells each view on the path from the hit view up to the root.
@protocol TsubasaHoverable <NSObject>
- (void)setTsubasaHovered:(BOOL)hovered;
@end

// A flipped container that never takes the pointer itself (its subviews do).
@interface TsubasaPassView : NSView
@end

// A popover's (or any other window's) root: it tracks the pointer itself and tells the views on
// the path under it (as the controller does for the main window), so rows light up on hover.
@interface TsubasaHoverRoot : TsubasaPassView
@end

// A button-like view: a hover fill, a press that scales about its centre on a
// spring, and an action. Labels inside it never take clicks.
@interface TsubasaControl : NSView <TsubasaHoverable>
@property(copy, nullable) void (^action)(TsubasaControl* control);
@property(readonly) BOOL hovered;
@property(nonatomic) CGFloat cornerRadius;
// The resting fill (e.g. the focused dock item) and the fill under the pointer.
@property(nonatomic, strong, nullable) NSColor* fill;
@property(nonatomic, strong, nullable) NSColor* hoverFill;
@property CGFloat pressScale;
@property BOOL enabled;
@property(copy, nullable) void (^onHover)(TsubasaControl* control, BOOL hovered);
@property(strong, nullable) id info;  // whatever its owner keys it by
// A right-click menu, made when asked.
@property(copy, nullable) NSMenu* _Nullable (^menuProvider)(void);
// Links or text let go over it: YES if it took them. It lights up while they're held there.
@property(nonatomic, copy, nullable) BOOL (^onDrop)(NSPasteboard* board);
@end

// A favicon: the page's image, or its letter on its colour.
@interface TsubasaFavicon : NSView
- (void)setImage:(nullable NSImage*)image letter:(NSString*)letter rgb:(TsubasaRgb)rgb;
@end

// A keycap ("⌘", "T") for shortcuts.
NSView* TsubasaKeycaps(NSString* keys, const TsubasaLook& look, CGFloat height);

// A choice of a few (⌘T's All / Pages / Commands / History, and every other segmented choice):
// labels over a glass lens that glides to the one picked. `width` 0 fits the labels; otherwise the
// segments share it equally. Light or dark with the view's appearance.
@interface TsubasaSegments : TsubasaPassView
- (instancetype)initWithLabels:(NSArray<NSString*>*)labels height:(CGFloat)height width:(CGFloat)width;
@property(copy, nullable) void (^onPick)(NSInteger index);
@property(readonly) NSInteger selected;
// Picks one; `onPick` isn't called (it is for clicks).
- (void)select:(NSInteger)index animated:(BOOL)animated;
@end
// Drops a first responder that isn't the window's own (another window, or a view in one): a
// popover's window leaves itself as its parent's first responder, and Chrome can't archive that
// when it saves the window's restorable state.
BOOL TsubasaForgetForeignResponder(NSWindow* window);  // YES if it dropped one
// The enabled TsubasaControl at (or holding) a view, or nil.
TsubasaControl* _Nullable TsubasaControlAt(NSView* _Nullable view);
// Over a control the pointer is a hand. Chrome's page views set their own cursor (an I-beam over
// text) as they handle each move, under Tsubasa's controls too: so Tsubasa sets it just after them.
void TsubasaPointAt(NSView* _Nullable view);
// A view with a cursor of its own over it (TsubasaPointAt asks the views from the hit one up).
@protocol TsubasaCursorView
- (NSCursor*)tsubasaCursor;
@end

// A symbol in an image view, tinted.
NSImageView* TsubasaSymbolView(NSString* name, CGFloat size, NSFontWeight weight, NSColor* tint);

NS_ASSUME_NONNULL_END

#endif  // TSUBASA_STYLE_H_
