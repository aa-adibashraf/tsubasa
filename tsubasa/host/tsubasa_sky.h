// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The sky the downloads fly in (tsubasa_sky.mm).

#ifndef TSUBASA_SKY_H_
#define TSUBASA_SKY_H_

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

#import "tsubasa_style.h"

NS_ASSUME_NONNULL_BEGIN

// Every file on its way is a bird. It crosses the sky from left to right as the file comes down, its
// wing's feathers are the file's slices and fill as they arrive, and it beats them faster the faster
// it's going. Those that wait, or were paused, sit on the wire; one that has landed glides down out of
// sight. The sky is the hour's.
@interface TsubasaSkyView : NSView <TsubasaHoverable, TsubasaCursorView>
// A strip in the popover: no names under the birds, nobody idling on the wire.
- (instancetype)initSmall:(BOOL)small;
// The flights to show (TsubasaFlights' dictionaries): flying, waiting, paused, failed. One that
// was there and has landed since comes down.
- (void)setFlights:(NSArray<NSDictionary<NSString*, id>*>*)flights speed:(double)speed;
// Room its top corners keep for what's written there: birds go round it.
@property(nonatomic) NSSize topLeft, topRight;
@property(nonatomic) long long picked;
@property(copy, nullable) void (^onPick)(long long flight);
@property(copy, nullable) NSMenu* _Nullable (^menuFor)(long long flight);
// How much of the view's foot is only sky (the list lies over it).
@property(nonatomic) CGFloat ground;
// Where the wire hangs (its lowest point), from the top; the birds fly above it.
@property(readonly) CGFloat wire;
// Tests: how many birds, and where they are.
- (NSString*)test;
@end

// One of those birds by itself, for the tour. Its place is its shoulder's; it's 92 points long.
// `scale`: pixels a point it's drawn with (more for a large one).
@interface TsubasaBirdLayer : CALayer
- (instancetype)initWithScale:(CGFloat)scale;
@property(nonatomic) int pose;  // 0 flies, 1 sits, 2 sleeps
// The wings, somewhere in their beat (radians); `effort` 0 glides, 1 beats fully.
- (void)flap:(double)phase effort:(double)effort;
@end

// A kind of file's colour (its wingtips, its dot in the list) and symbol.
NSColor* TsubasaKindColor(NSString* kind);
NSString* TsubasaKindSymbol(NSString* kind);
// How much of each of `slices` equal slices of a file is here, from its parts (0–1 each).
NSArray<NSNumber*>* TsubasaSlices(NSArray* parts, NSUInteger slices, double whole);

NS_ASSUME_NONNULL_END

#endif  // TSUBASA_SKY_H_
