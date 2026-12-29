// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The pages in the tour (tsubasa_tour.mm): made-up ones, painted, so they look like somewhere to be
// without being anyone's site. Drawn as wide as a page gets; a narrower one shows its left part.

#import "tsubasa_tour.h"

#include <algorithm>
#include <cmath>

namespace {

NSColor* Rgb(uint32_t hex, CGFloat a = 1) {
  return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0 green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:a];
}
NSFont* Serif(CGFloat size, NSFontWeight weight = NSFontWeightRegular, BOOL italic = NO) {
  NSFontDescriptor* d = [[NSFont systemFontOfSize:size weight:weight].fontDescriptor fontDescriptorWithDesign:NSFontDescriptorSystemDesignSerif];
  if (italic) d = [d fontDescriptorWithSymbolicTraits:NSFontDescriptorTraitItalic];
  return [NSFont fontWithDescriptor:d size:size] ?: [NSFont systemFontOfSize:size weight:weight];
}
// A page being drawn: from its top left, in points.
struct Sheet {
  CGFloat w, h, pad;
  NSColor* ink;

  void fill(NSRect r, NSColor* c, CGFloat radius = 0) const {
    [c setFill];
    radius ? [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill] : NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
  }
  void oval(CGFloat x, CGFloat y, CGFloat r, NSColor* c) const {
    [c setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x - r, y - r, 2 * r, 2 * r)] fill];
  }
  void wash(NSRect r, NSArray<NSColor*>* colors, CGFloat angle = 90, CGFloat radius = 0) const {
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] addClip];
    [[[NSGradient alloc] initWithColors:colors] drawInRect:r angle:angle];
    [NSGraphicsContext restoreGraphicsState];
  }
  CGFloat text(NSString* t, NSFont* font, NSColor* c, CGFloat x, CGFloat y, CGFloat width, CGFloat leading = 0, CGFloat kern = 0) const {
    NSMutableParagraphStyle* p = [[NSMutableParagraphStyle alloc] init];
    p.lineSpacing = leading;
    NSDictionary* a = @{NSFontAttributeName : font, NSForegroundColorAttributeName : c, NSParagraphStyleAttributeName : p, NSKernAttributeName : @(kern)};
    const NSRect r = [t boundingRectWithSize:NSMakeSize(width, 4000) options:NSStringDrawingUsesLineFragmentOrigin attributes:a];
    [t drawWithRect:NSMakeRect(x, y, width, r.size.height + 2) options:NSStringDrawingUsesLineFragmentOrigin attributes:a];
    return y + std::ceil(r.size.height);
  }
  // Lines of words too small to read, `n` of them.
  CGFloat lines(CGFloat x, CGFloat y, CGFloat width, int n, int seed, CGFloat tall = 6, CGFloat gap = 9) const {
    for (int i = 0; i < n; ++i) {
      const CGFloat part = i == n - 1 ? 0.45 + 0.1 * (seed % 3) : 0.88 + 0.12 * std::fabs(std::sin(seed * 3.1 + i * 1.7));
      fill(NSMakeRect(x, y, width * part, tall), [ink colorWithAlphaComponent:0.15], tall / 2);
      y += tall + gap;
    }
    return y;
  }
  // Hills, one behind another, up to a line `at` (0 top … 1) of the rect.
  void hills(NSRect r, CGFloat at, NSArray<NSColor*>* colors, double seed, CGFloat swell = 0.10) const {
    const NSUInteger n = colors.count;
    for (NSUInteger k = 0; k < n; ++k) {
      NSBezierPath* p = [NSBezierPath bezierPath];
      const CGFloat base = NSMinY(r) + r.size.height * (at + (1 - at) * k / std::max<NSUInteger>(1, n));
      [p moveToPoint:NSMakePoint(NSMinX(r), NSMaxY(r))];
      for (CGFloat x = 0; x <= r.size.width; x += 4) {
        const double t = x / r.size.width;
        const double y = std::sin(t * (4.1 + k) + seed + k * 2.3) * 0.62 + std::sin(t * (9.7 + 2 * k) + seed * 2.1 + k) * 0.24;
        [p lineToPoint:NSMakePoint(NSMinX(r) + x, base - y * r.size.height * swell)];
      }
      [p lineToPoint:NSMakePoint(NSMaxX(r), NSMaxY(r))];
      [p closePath];
      [colors[k] setFill];
      [p fill];
    }
  }
};

void Clipped(NSRect r, CGFloat radius, void (^draw)(void)) {
  [NSGraphicsContext saveGraphicsState];
  [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] addClip];
  draw();
  [NSGraphicsContext restoreGraphicsState];
}

// --- Pages ---

void Kyoto(Sheet s) {
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0xFBF6EC));
  const NSRect hero = NSMakeRect(0, 0, s.w, s.h * 0.44);
  Clipped(hero, 0, ^{
    s.wash(hero, @[ Rgb(0xF7C9A8), Rgb(0xF3E3C8) ]);
    s.oval(s.w * 0.30, hero.size.height * 0.40, 26, Rgb(0xFFF4DE));
    s.hills(hero, 0.50, @[ Rgb(0xD69C8A), Rgb(0xB06F6E), Rgb(0x7C4A5C), Rgb(0x4B2E48) ], 1.2);
    // A pagoda on the nearer hill.
    const CGFloat x = 232, foot = hero.size.height * 0.86;
    for (int i = 0; i < 4; ++i) {
      const CGFloat w = 58 - i * 9, y = foot - 17 * i;
      NSBezierPath* roof = [NSBezierPath bezierPath];
      [roof moveToPoint:NSMakePoint(x - w / 2 - 6, y - 8)];
      [roof curveToPoint:NSMakePoint(x, y - 19) controlPoint1:NSMakePoint(x - w / 4, y - 10) controlPoint2:NSMakePoint(x - 6, y - 16)];
      [roof curveToPoint:NSMakePoint(x + w / 2 + 6, y - 8) controlPoint1:NSMakePoint(x + 6, y - 16) controlPoint2:NSMakePoint(x + w / 4, y - 10)];
      [roof closePath];
      [Rgb(0x2C1A30) setFill];
      [roof fill];
      s.fill(NSMakeRect(x - w * 0.30, y - 9, w * 0.60, 10), Rgb(0x3B2440));
    }
    s.fill(NSMakeRect(x - 0.8, foot - 88, 1.6, 20), Rgb(0x2C1A30));
  });
  CGFloat y = s.text(@"SLOW TRAVEL", [NSFont systemFontOfSize:10 weight:NSFontWeightBold], Rgb(0xB06F6E), s.pad, hero.size.height + 24, 300, 0, 1.6);
  y = s.text(@"Kyoto, in the\nslow season", Serif(31, NSFontWeightMedium), s.ink, s.pad, y + 8, 340, 0, -0.5);
  y = s.lines(s.pad, y + 18, 292, 4, 2);
  s.lines(s.pad, y + 12, 292, 6, 5);
}
void Letters(Sheet s) {
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0xFFFFFF));
  s.text(@"Letters", Serif(30, NSFontWeightMedium), s.ink, s.pad, 26, 300, 0, -0.5);
  NSArray* who = @[ @"Mina", @"The bakery", @"Theo", @"Grandpa", @"Night school", @"Aki & Jun" ];
  NSArray* what = @[ @"The photos from Sunday", @"Your loaf is ready", @"Re: the blue one, surely", @"How do I send a picture", @"Week four: verbs", @"We found the house" ];
  const uint32_t c[] = {0xF2A48C, 0xE9C46A, 0x7FB7BE, 0xA79ACB, 0x8EB486, 0xE58FB0};
  CGFloat y = 86;
  for (NSUInteger i = 0; i < who.count; ++i) {
    s.oval(s.pad + 17, y + 19, 17, Rgb(c[i]));
    s.text([who[i] substringToIndex:1], [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold], NSColor.whiteColor, s.pad + 12, y + 10, 20);
    s.text(who[i], [NSFont systemFontOfSize:13 weight:i < 2 ? NSFontWeightBold : NSFontWeightMedium], s.ink, s.pad + 48, y + 2, 220);
    s.text(what[i], [NSFont systemFontOfSize:12], [s.ink colorWithAlphaComponent:0.55], s.pad + 48, y + 20, 260);
    if (i < 2) s.oval(s.w - s.pad, y + 19, 3.5, Rgb(0x3B82E6));
    s.fill(NSMakeRect(s.pad + 48, y + 46, s.w, 0.75), [s.ink colorWithAlphaComponent:0.10]);
    y += 54;
  }
}
void Map(Sheet s) {
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0xEDEFE4));
  for (int i = 0; i < 5; ++i) s.fill(NSMakeRect(-20 + i * 128, 40 + (i * 97) % 260, 86, 74), Rgb(0xCFE2BF), 14);
  NSBezierPath* river = [NSBezierPath bezierPath];
  [river moveToPoint:NSMakePoint(-20, s.h * 0.72)];
  [river curveToPoint:NSMakePoint(s.w + 20, s.h * 0.30) controlPoint1:NSMakePoint(s.w * 0.35, s.h * 0.92) controlPoint2:NSMakePoint(s.w * 0.45, s.h * 0.22)];
  river.lineWidth = 46;
  [Rgb(0x9CCBEA) setStroke];
  [river stroke];
  for (int k = 0; k < 2; ++k) {
    [(k ? NSColor.whiteColor : Rgb(0xD5D7C8)) setStroke];
    for (int i = 0; i < 9; ++i) {
      NSBezierPath* road = [NSBezierPath bezierPath];
      if (i % 2) {
        [road moveToPoint:NSMakePoint(-10, 30 + i * 52)];
        [road lineToPoint:NSMakePoint(s.w + 10, 6 + i * 58)];
      } else {
        [road moveToPoint:NSMakePoint(20 + i * 62, -10)];
        [road lineToPoint:NSMakePoint(-14 + i * 74, s.h + 10)];
      }
      road.lineWidth = (i % 4 == 0 ? 11 : 7) - k * 2.4;
      [road stroke];
    }
  }
  NSBezierPath* way = [NSBezierPath bezierPath];
  [way moveToPoint:NSMakePoint(76, s.h * 0.86)];
  [way curveToPoint:NSMakePoint(262, s.h * 0.31) controlPoint1:NSMakePoint(120, s.h * 0.52) controlPoint2:NSMakePoint(230, s.h * 0.66)];
  way.lineWidth = 5;
  way.lineCapStyle = NSLineCapStyleRound;
  const CGFloat dash[] = {0.1, 11};
  [way setLineDash:dash count:2 phase:0];
  [Rgb(0x2F6FE0) setStroke];
  [way stroke];
  s.oval(76, s.h * 0.86, 9, NSColor.whiteColor);
  s.oval(76, s.h * 0.86, 5.5, Rgb(0x2F6FE0));
  NSBezierPath* pin = [NSBezierPath bezierPath];
  const CGFloat px = 262, py = s.h * 0.31;
  [pin moveToPoint:NSMakePoint(px, py)];
  [pin curveToPoint:NSMakePoint(px, py - 44) controlPoint1:NSMakePoint(px - 26, py - 22) controlPoint2:NSMakePoint(px - 21, py - 44)];
  [pin curveToPoint:NSMakePoint(px, py) controlPoint1:NSMakePoint(px + 21, py - 44) controlPoint2:NSMakePoint(px + 26, py - 22)];
  [Rgb(0xF0594E) setFill];
  [pin fill];
  s.oval(px, py - 27, 6, NSColor.whiteColor);
  const NSRect note = NSMakeRect(s.pad, 24, 232, 50);
  s.fill(note, [NSColor colorWithWhite:1 alpha:0.94], 25);
  s.text(@"Twenty minutes, on foot", Serif(16, NSFontWeightMedium), s.ink, NSMinX(note) + 22, NSMinY(note) + 15, 200);
}
void Board(Sheet s) {
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0xF4F1FA));
  s.text(@"The spring plan", Serif(30, NSFontWeightMedium), s.ink, s.pad, 26, 360, 0, -0.5);
  NSArray* heads = @[ @"Someday", @"This week", @"Done", @"Later" ];
  const uint32_t c[4][4] = {{0xFFE08A, 0xFFC9B5, 0xFFE08A, 0}, {0xB9D8FF, 0xC6EBC9, 0, 0}, {0xE7D3FF, 0xFFD1E1, 0xB9D8FF, 0xC6EBC9}, {0xFFC9B5, 0xE7D3FF, 0, 0}};
  for (int i = 0; i < 4; ++i) {
    const CGFloat x = s.pad + i * 130;
    s.text(heads[static_cast<NSUInteger>(i)], [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold], [s.ink colorWithAlphaComponent:0.6], x, 80, 120);
    CGFloat y = 104;
    for (int k = 0; k < 4 && c[i][k]; ++k) {
      const CGFloat h = 58 + ((i * 3 + k * 5) % 4) * 14;
      s.fill(NSMakeRect(x, y, 118, h), Rgb(c[i][k]), 10);
      Sheet card = s;
      card.lines(x + 12, y + 14, 92, 2 + (i + k) % 2, i + k, 5, 7);
      y += h + 10;
    }
  }
}
void Song(Sheet s) {
  s.wash(NSMakeRect(0, 0, s.w, s.h), @[ Rgb(0x2B1B5A), Rgb(0xB4457E), Rgb(0xFF9F6E) ], 70);
  const CGFloat x = 178, y = s.h * 0.36, r = std::min<CGFloat>(118, s.h * 0.27);
  s.oval(x, y, r, Rgb(0x160E2C));
  for (int i = 1; i < 8; ++i) {
    [[NSColor colorWithWhite:1 alpha:0.07] setStroke];
    NSBezierPath* ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(NSMakeRect(x - r, y - r, 2 * r, 2 * r), i * r * 0.082, i * r * 0.082)];
    ring.lineWidth = 1;
    [ring stroke];
  }
  s.oval(x, y, r * 0.34, Rgb(0xFFC46B));
  s.oval(x, y, r * 0.05, Rgb(0x160E2C));
  CGFloat t = y + r + 26;
  t = s.text(@"A song for the train", Serif(25, NSFontWeightMedium), NSColor.whiteColor, s.pad, t, 340, 0, -0.3);
  s.text(@"Paper Lanterns", [NSFont systemFontOfSize:13 weight:NSFontWeightMedium], [NSColor colorWithWhite:1 alpha:0.72], s.pad, t + 5, 300);
  s.fill(NSMakeRect(s.pad, t + 40, 300, 4), [NSColor colorWithWhite:1 alpha:0.28], 2);
  s.fill(NSMakeRect(s.pad, t + 40, 112, 4), NSColor.whiteColor, 2);
  s.oval(s.pad + 112, t + 42, 6, NSColor.whiteColor);
}
void Supper(Sheet s) {
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0xFFF3E4));
  CGFloat y = s.text(@"SUNDAY", [NSFont systemFontOfSize:10 weight:NSFontWeightBold], Rgb(0xD9642F), s.pad, 30, 200, 0, 1.8);
  y = s.text(@"Tomatoes on toast,\nand nothing else", Serif(29, NSFontWeightMedium), s.ink, s.pad, y + 8, 340, 0, -0.5);
  const CGFloat px = 188, py = y + 128;
  s.oval(px + 3, py + 8, 104, [NSColor colorWithWhite:0 alpha:0.08]);
  s.oval(px, py, 104, NSColor.whiteColor);
  s.oval(px, py, 82, Rgb(0xF7ECE0));
  s.fill(NSMakeRect(px - 56, py - 42, 112, 84), Rgb(0xDDA15E), 22);
  s.fill(NSMakeRect(px - 50, py - 36, 100, 72), Rgb(0xF3CF93), 18);
  const CGFloat spots[][3] = {{-26, -12, 19}, {12, -16, 17}, {30, 14, 15}, {-8, 17, 18}, {-36, 18, 11}};
  for (auto& t : spots) {
    s.oval(px + t[0], py + t[1], t[2], Rgb(0xD93A2B));
    s.oval(px + t[0], py + t[1], t[2] * 0.70, Rgb(0xF06449));
    s.oval(px + t[0] - t[2] * 0.2, py + t[1] - t[2] * 0.2, t[2] * 0.17, Rgb(0xFFD9A8));
  }
  for (int i = 0; i < 5; ++i) s.oval(px - 38 + i * 19, py - 25 + (i * 23) % 44, 3.6, Rgb(0x5B9A4B));
  s.lines(s.pad, py + 128, 292, 5, 4);
}
void Film(Sheet s) {
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0x0F1020));
  const NSRect screen = NSMakeRect(0, 0, s.w, s.h * 0.60);
  Clipped(screen, 0, ^{
    s.wash(screen, @[ Rgb(0xE9826B), Rgb(0x6A3C7C), Rgb(0x1B1B4A) ], -90);
    s.oval(248, screen.size.height * 0.60, 38, Rgb(0xFFD8A0));
    s.hills(screen, 0.72, @[ Rgb(0x3C2A60), Rgb(0x221B46), Rgb(0x120F2A) ], 3.4, 0.06);
    // A train along the ridge, its windows lit.
    const CGFloat ty = screen.size.height * 0.815;
    for (int i = 0; i < 6; ++i) {
      s.fill(NSMakeRect(-30 + i * 74, ty, 70, 17), Rgb(0x0B0920), 4);
      for (int k = 0; k < 5; ++k) s.fill(NSMakeRect(-23 + i * 74 + k * 12.6, ty + 4.5, 7, 6), Rgb(0xFFD27A), 1.5);
    }
  });
  s.oval(178, screen.size.height * 0.44, 31, [NSColor colorWithWhite:1 alpha:0.22]);
  NSBezierPath* play = [NSBezierPath bezierPath];
  const CGFloat cy = screen.size.height * 0.44;
  [play moveToPoint:NSMakePoint(169, cy - 13)];
  [play lineToPoint:NSMakePoint(192, cy)];
  [play lineToPoint:NSMakePoint(169, cy + 13)];
  [play closePath];
  play.lineJoinStyle = NSLineJoinStyleRound;
  [NSColor.whiteColor setFill];
  [play fill];
  const CGFloat y = s.text(@"The night train", Serif(27, NSFontWeightMedium), NSColor.whiteColor, s.pad, NSMaxY(screen) + 20, 340, 0, -0.3);
  Sheet pale = s;
  pale.ink = NSColor.whiteColor;
  pale.lines(s.pad, y + 14, 292, 3, 1);
}
void Garden(Sheet s) {
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0xF1F6EC));
  s.text(@"Small gardens", Serif(30, NSFontWeightMedium), s.ink, s.pad, 26, 300, 0, -0.5);
  const uint32_t c[] = {0xBFD8A6, 0xF6C6CF, 0xFFE3A3, 0xA9CFE0, 0xD9C6EC, 0xF4B79A};
  for (int i = 0; i < 6; ++i) {
    const CGFloat w = 142, h = i % 3 == 1 ? 150 : 118, x = s.pad + (i % 3) * (w + 12);
    const CGFloat y = 84 + (i / 3) * (i % 3 == 1 ? 162 : 130);
    const NSRect r = NSMakeRect(x, y, w, h);
    s.fill(r, Rgb(c[i]), 12);
    Clipped(r, 12, ^{
      for (int k = 0; k < 3; ++k) {
        const CGFloat fx = x + 30 + k * 41, fy = y + h * 0.50 + (k * 37 + i * 13) % 26;
        s.fill(NSMakeRect(fx - 1.2, fy, 2.4, h), Rgb(0x5C8A4C));
        for (int p = 0; p < 6; ++p) s.oval(fx + 9 * std::cos(p * M_PI / 3 + i), fy + 9 * std::sin(p * M_PI / 3 + i), 6.6, [NSColor colorWithWhite:1 alpha:0.92]);
        s.oval(fx, fy, 5.2, Rgb(k == 1 ? 0xE9833A : 0xF1B72E));
      }
    });
  }
}
void Chapter(Sheet s) {
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0x1D1A22));
  Sheet pale = s;
  pale.ink = Rgb(0xE9DFCC);
  CGFloat y = s.text(@"Chapter four", Serif(15, NSFontWeightRegular, YES), Rgb(0xE9DFCC, 0.62), s.pad + 6, 38, 300);
  y = s.text(@"The lamp", Serif(34, NSFontWeightRegular), Rgb(0xF5ECD9), s.pad + 6, y + 6, 300, 0, -0.5);
  s.text(@"She carried it up the last of the stairs with both hands, though it was not heavy. Outside, the sea had gone the colour of slate, and the first birds were coming in low over the rocks, one behind another, as if somebody were drawing them.", Serif(16.5), Rgb(0xE9DFCC, 0.90), s.pad + 6, y + 20, 296, 7);
}
void Flock(Sheet s) {
  s.wash(NSMakeRect(0, 0, s.w, s.h), @[ Rgb(0x11163A), Rgb(0x2B2F66) ]);
  [Rgb(0xF1EEFF) setStroke];
  for (int i = 0; i < 9; ++i) {
    const int k = (i + 1) / 2;
    const CGFloat x = 196 + (i % 2 ? -1 : 1) * k * 31, y = 62 + k * 23, w = 13 - k * 0.8;
    NSBezierPath* b = [NSBezierPath bezierPath];
    [b moveToPoint:NSMakePoint(x - w, y - 4)];
    [b curveToPoint:NSMakePoint(x, y + 2) controlPoint1:NSMakePoint(x - w * 0.6, y - 8) controlPoint2:NSMakePoint(x - w * 0.2, y - 4)];
    [b curveToPoint:NSMakePoint(x + w, y - 4) controlPoint1:NSMakePoint(x + w * 0.2, y - 4) controlPoint2:NSMakePoint(x + w * 0.6, y - 8)];
    b.lineWidth = 2.4;
    b.lineCapStyle = NSLineCapStyleRound;
    [b stroke];
  }
  const CGFloat y = s.text(@"Why birds fly\nin a V", Serif(32, NSFontWeightRegular), NSColor.whiteColor, s.pad, 204, 330, 0, -0.5);
  Sheet pale = s;
  pale.ink = NSColor.whiteColor;
  pale.lines(s.pad, pale.lines(s.pad, y + 18, 292, 4, 1) + 10, 292, 5, 2);
}
void Tide(Sheet s) {
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0x20303A));
  const NSRect sea = NSMakeRect(0, s.h * 0.52, s.w, s.h * 0.48);
  s.hills(sea, 0.10, @[ Rgb(0x2C4957), Rgb(0x35606E), Rgb(0x437A84), Rgb(0x5B9AA0) ], 0.6, 0.05);
  CGFloat y = s.text(@"Low tide", Serif(31, NSFontWeightRegular, YES), Rgb(0xF4EFE2), s.pad + 4, 42, 300);
  s.text(@"What the water leaves\nit leaves in lines:\na shell, a rope,\nthe whole of the morning.", Serif(17), Rgb(0xF4EFE2, 0.85), s.pad + 4, y + 18, 320, 8);
}
// Where the person said they'd go: its name, large.
void Typed(Sheet s, NSString* place) {
  NSUInteger mix = 7;
  for (NSUInteger i = 0; i < place.length; ++i) mix = mix * 31 + [place characterAtIndex:i];
  const uint32_t pairs[][2] = {{0xFF9F6E, 0xE2557A}, {0x63B3FF, 0x2F5FE0}, {0x7ED6A7, 0x1F8A7A}, {0xFFCF6B, 0xF08A3C}, {0xC79BFF, 0x6A4BD8}, {0xFF9EC0, 0xB44BA8}};
  auto& c = pairs[mix % std::size(pairs)];
  s.fill(NSMakeRect(0, 0, s.w, s.h), Rgb(0xFFFFFF));
  const NSRect hero = NSMakeRect(0, 0, s.w, s.h * 0.52);
  Clipped(hero, 0, ^{
    s.wash(hero, @[ Rgb(c[1]), Rgb(c[0]) ], -65);
    s.oval(s.w * 0.52, hero.size.height * 0.1, 170, [NSColor colorWithWhite:1 alpha:0.10]);
    s.oval(s.w * 0.36, hero.size.height * 0.98, 120, [NSColor colorWithWhite:1 alpha:0.10]);
    NSString* first = [place substringToIndex:std::min<NSUInteger>(1, place.length)].uppercaseString;
    s.text(first, Serif(hero.size.height * 0.74, NSFontWeightMedium), NSColor.whiteColor, s.pad - 2, hero.size.height * 0.06, 400);
  });
  const CGFloat y = s.text(place, Serif(place.length > 18 ? 20 : 27, NSFontWeightMedium), s.ink, s.pad, NSMaxY(hero) + 22, 300, 0, -0.4);
  s.lines(s.pad, s.lines(s.pad, y + 16, 292, 4, 3) + 10, 292, 4, 6);
}

}  // namespace

NSString* TsubasaTourPageTitle(int page) {
  return @[ @"Kyoto", @"Letters", @"The way there", @"The spring plan", @"Paper Lanterns", @"Tomatoes on toast", @"The night train", @"Small gardens",
            @"The lamp", @"Why birds fly in a V", @"Low tide" ][static_cast<NSUInteger>(std::clamp(page, 0, 10))];
}
NSColor* TsubasaTourPageColour(int page) {
  const uint32_t c[] = {0xB06F6E, 0x3B82E6, 0x5FA85B, 0x8C6BD6, 0xF08A5C, 0xD93A2B, 0xE9826B, 0x6CA05A, 0xE0C48A, 0x7D86E8, 0x5B9AA0};
  return Rgb(page < 0 ? 0x5C80D6 : c[std::min(page, 10)]);
}

CGImageRef TsubasaTourPage(int page, NSString* place, NSSize size, CGFloat scale) {
  CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(nullptr, static_cast<size_t>(size.width * scale), static_cast<size_t>(size.height * scale), 8, 0, rgb,
                                         static_cast<uint32_t>(kCGImageAlphaPremultipliedFirst) | static_cast<uint32_t>(kCGBitmapByteOrder32Host));
  CGColorSpaceRelease(rgb);
  if (!c) return nullptr;
  // Every page is laid out 420 points tall.
  const CGFloat z = size.height / 420;
  CGContextTranslateCTM(c, 0, size.height * scale);
  CGContextScaleCTM(c, scale * z, -scale * z);
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:YES];
  Sheet s = {size.width / z, 420, 26, Rgb(0x2A2433)};
  switch (page) {
    case 0: Kyoto(s); break;
    case 1: Letters(s); break;
    case 2: Map(s); break;
    case 3: Board(s); break;
    case 4: Song(s); break;
    case 5: Supper(s); break;
    case 6: Film(s); break;
    case 7: Garden(s); break;
    case 8: Chapter(s); break;
    case 9: Flock(s); break;
    case 10: Tide(s); break;
    default: Typed(s, place ?: @"tsubasa.download"); break;
  }
  [NSGraphicsContext restoreGraphicsState];
  CGImageRef image = CGBitmapContextCreateImage(c);
  CGContextRelease(c);
  return image;
}
