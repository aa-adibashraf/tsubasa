// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The tour's sky (tsubasa_tour_sky.mm, tour/sky.metal): a day of it, live.

#ifndef TSUBASA_TOUR_SKY_H_
#define TSUBASA_TOUR_SKY_H_

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

// Two layers: the sky with its clouds, and the nearest clouds alone, to stand things behind. Without
// Metal, or until its shader is ready, `back` is a plain gradient of the hour.
@interface TsubasaTourSky : NSObject
@property(readonly) CALayer* back;
@property(readonly) CALayer* front;
// The hour, 5 to 31 (past 24: the next morning).
@property double hour;
// Where we've flown to, in heights of the view.
@property CGPoint camera;
// How far up the clouds have come: 0 where they lie, 1 over everything.
@property double rise;
- (void)setSize:(NSSize)size;
- (void)drawAt:(double)time;
// Tests: a picture of one of the two, now.
- (nullable CGImageRef)pictureOfFront:(BOOL)front at:(double)time CF_RETURNS_RETAINED;
@end

NS_ASSUME_NONNULL_END

#endif  // TSUBASA_TOUR_SKY_H_
