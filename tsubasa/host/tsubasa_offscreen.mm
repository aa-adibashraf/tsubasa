// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// Tests never touch the person's screen. With TSUBASA_TEST_OFFSCREEN set (and always in the test
// host, but for --main), from before the app's
// first window: every window (the browser's own, panels, popovers, macOS's print and open panels)
// is put on the invisible "Tsubasa Bench" display (spike/tools/bench-display.sh) as it's placed or
// shown; the app is an accessory (no Dock icon, and window managers leave it alone) and never
// comes to the front. Without that display, or once it goes, the app quits: macOS would move its
// windows to the main screen.
//
// Compiled into the browser (chrome/browser/tsubasa) and the test host, not the interface's
// library: keep both copies identical.

#import <AppKit/AppKit.h>
#import <objc/runtime.h>

#include <algorithm>

@interface TsubasaOffscreen : NSObject
@end

namespace {

NSScreen* Bench() {
  for (NSScreen* screen in NSScreen.screens) {
    if ([screen.localizedName isEqualToString:@"Tsubasa Bench"]) return screen;
  }
  return nil;
}

[[noreturn]] void Leave() {
  fprintf(stderr, "tsubasa: no Tsubasa Bench display: quitting, not showing a test on the screen\n");
  _exit(3);
}

// `frame` moved (never resized) to be wholly on the bench display, unless it is already.
NSRect Held(NSRect frame) {
  NSScreen* bench = Bench();
  if (!bench) Leave();
  const NSRect area = bench.frame;
  if (NSContainsRect(area, frame)) return frame;
  frame.origin.x = std::max(NSMinX(area), std::min(NSMinX(frame), NSMaxX(area) - NSWidth(frame)));
  frame.origin.y = std::max(NSMinY(area), std::min(NSMinY(frame), NSMaxY(area) - NSHeight(frame)));
  return frame;
}

template <typename Block>
void Replace(Class cls, SEL sel, Block (^make)(IMP original)) {
  Method method = class_getInstanceMethod(cls, sel);
  if (!method) return;
  method_setImplementation(method, imp_implementationWithBlock(make(method_getImplementation(method))));
}

void HoldWindows() {
  Class w = NSWindow.class;
  using SetFrame = void (*)(id, SEL, NSRect, BOOL);
  Replace<void (^)(NSWindow*, NSRect, BOOL)>(w, @selector(setFrame:display:), ^(IMP was) {
    return ^(NSWindow* me, NSRect frame, BOOL display) {
      reinterpret_cast<SetFrame>(was)(me, @selector(setFrame:display:), Held(frame), display);
    };
  });
  using SetPoint = void (*)(id, SEL, NSPoint);
  Replace<void (^)(NSWindow*, NSPoint)>(w, @selector(setFrameOrigin:), ^(IMP was) {
    return ^(NSWindow* me, NSPoint at) {
      NSRect frame = me.frame;
      frame.origin = at;
      reinterpret_cast<SetPoint>(was)(me, @selector(setFrameOrigin:), Held(frame).origin);
    };
  });
  // Shown: moved first, if where it was made isn't the bench display.
  auto hold = ^(NSWindow* me) {
    const NSRect held = Held(me.frame);
    if (!NSEqualRects(held, me.frame)) [me setFrameOrigin:held.origin];
  };
  using Order = void (*)(id, SEL, NSWindowOrderingMode, NSInteger);
  Replace<void (^)(NSWindow*, NSWindowOrderingMode, NSInteger)>(w, @selector(orderWindow:relativeTo:), ^(IMP was) {
    return ^(NSWindow* me, NSWindowOrderingMode mode, NSInteger other) {
      if (mode != NSWindowOut) hold(me);
      reinterpret_cast<Order>(was)(me, @selector(orderWindow:relativeTo:), mode, other);
    };
  });
  using Show = void (*)(id, SEL, id);
  for (NSString* name in @[ @"orderFront:", @"makeKeyAndOrderFront:" ]) {
    const SEL sel = NSSelectorFromString(name);
    Replace<void (^)(NSWindow*, id)>(w, sel, ^(IMP was) {
      return ^(NSWindow* me, id sender) {
        hold(me);
        reinterpret_cast<Show>(was)(me, sel, sender);
      };
    });
  }
  using Front = void (*)(id, SEL);
  Replace<void (^)(NSWindow*)>(w, @selector(orderFrontRegardless), ^(IMP was) {
    return ^(NSWindow* me) {
      hold(me);
      reinterpret_cast<Front>(was)(me, @selector(orderFrontRegardless));
    };
  });
  // Never the app in front.
  Replace<void (^)(NSApplication*)>(NSApplication.class, @selector(activate), ^(IMP) {
    return ^(NSApplication*) {};
  });
  Replace<void (^)(NSApplication*, BOOL)>(NSApplication.class, @selector(activateIgnoringOtherApps:), ^(IMP) {
    return ^(NSApplication*, BOOL) {};
  });
  using Policy = BOOL (*)(id, SEL, NSApplicationActivationPolicy);
  Replace<BOOL (^)(NSApplication*, NSApplicationActivationPolicy)>(NSApplication.class, @selector(setActivationPolicy:), ^(IMP was) {
    return ^BOOL(NSApplication* me, NSApplicationActivationPolicy) {
      return reinterpret_cast<Policy>(was)(me, @selector(setActivationPolicy:), NSApplicationActivationPolicyAccessory);
    };
  });
}

}  // namespace

@implementation TsubasaOffscreen
+ (void)load {
  NSProcessInfo* me = NSProcessInfo.processInfo;
  // The test host always, unless asked onto the screen (--main).
  const BOOL host = [me.processName isEqualToString:@"test_host"] && ![me.arguments containsObject:@"--main"];
  if (!host && !getenv("TSUBASA_TEST_OFFSCREEN")) return;
  // Chrome's helpers load the same framework and show nothing.
  for (NSString* arg in me.arguments) {
    if ([arg hasPrefix:@"--type="]) return;
  }
  HoldWindows();
  NSNotificationCenter* center = NSNotificationCenter.defaultCenter;
  [center addObserverForName:NSApplicationWillFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification*) {
    if (!Bench()) Leave();
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  }];
  [center addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:nil usingBlock:^(NSNotification*) {
    if (!Bench()) Leave();
  }];
}
@end
