// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// What the tour's files share: its pages (tsubasa_tour_art.mm). What the window uses is in
// tsubasa_views.h.

#ifndef TSUBASA_TOUR_H_
#define TSUBASA_TOUR_H_

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

// A page, 0 to 10 (-1: the place the person typed, `place`), as large as it gets.
CGImageRef _Nullable TsubasaTourPage(int page, NSString* _Nullable place, NSSize size, CGFloat scale) CF_RETURNS_RETAINED;
NSString* TsubasaTourPageTitle(int page);
NSColor* TsubasaTourPageColour(int page);

NS_ASSUME_NONNULL_END

#endif  // TSUBASA_TOUR_H_
