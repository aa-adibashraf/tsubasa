// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// App icons: the globe with the white wing in eight colourways (tsubasa/branding/icons, made by
// tsubasa/branding/globe-icon/icons.py). build.sh links each 1024 PNG into this library
// (segment __TSUBASA, section __icon_<name>), so the dev build and the app carry the same set.
// The choice is the app's own default (not the profile's); a colourway shows in the Dock while
// Tsubasa runs. Sky is the app's built-in icon, so choosing it puts the bundle's icon back, the
// one macOS draws with its own light and dark looks (and shows when Tsubasa isn't running).

#import <AppKit/AppKit.h>

#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>

#include "tsubasa_views.h"

namespace {

NSString* const kDefaultsKey = @"TsubasaAppIcon";

NSArray<NSString*>* Names() {
  return @[ @"sky", @"midnight", @"amethyst", @"rose", @"sunset", @"jade", @"graphite", @"noir" ];
}

// The PNG linked into this library for an icon, or nil.
NSData* IconData(NSString* name) {
  Dl_info info;
  if (!dladdr(reinterpret_cast<const void*>(&IconData), &info) || !info.dli_fbase) return nil;
  const auto* header = static_cast<const struct mach_header_64*>(info.dli_fbase);
  NSString* sect = [@"__icon_" stringByAppendingString:name];
  unsigned long size = 0;
  const uint8_t* bytes = getsectiondata(header, "__TSUBASA", sect.UTF8String, &size);
  return bytes && size ? [NSData dataWithBytesNoCopy:const_cast<uint8_t*>(bytes) length:size freeWhenDone:NO] : nil;
}

}  // namespace

NSData* TsubasaBuiltinWallpaper(NSString* path) {
  // "tsubasa:<name>": the picture linked in as section __wall_<name> (build.sh).
  if (![path hasPrefix:@"tsubasa:"]) return nil;
  Dl_info info;
  if (!dladdr(reinterpret_cast<const void*>(&IconData), &info) || !info.dli_fbase) return nil;
  const auto* header = static_cast<const struct mach_header_64*>(info.dli_fbase);
  NSString* sect = [@"__wall_" stringByAppendingString:[path substringFromIndex:8]];
  unsigned long size = 0;
  const uint8_t* bytes = getsectiondata(header, "__TSUBASA", sect.UTF8String, &size);
  return bytes && size ? [NSData dataWithBytesNoCopy:const_cast<uint8_t*>(bytes) length:size freeWhenDone:NO] : nil;
}

NSArray<NSString*>* TsubasaAppIconNames(void) {
  return Names();
}

NSString* TsubasaAppIconTitle(NSString* name) {
  return name.capitalizedString;
}

NSImage* TsubasaAppIconImage(NSString* name) {
  static NSMutableDictionary<NSString*, NSImage*>* cache = [NSMutableDictionary dictionary];
  if (NSImage* hit = cache[name]) return hit;
  NSData* data = IconData(name);
  NSImage* image = data ? [[NSImage alloc] initWithData:data] : nil;
  if (image) cache[name] = image;
  return image;
}

NSString* TsubasaAppIcon(void) {
  NSString* name = [NSUserDefaults.standardUserDefaults stringForKey:kDefaultsKey];
  return [Names() containsObject:name] ? name : @"sky";
}

void TsubasaApplyAppIcon(void) {
  NSString* name = TsubasaAppIcon();
  // Sky is the bundle's own icon: nil gives it back (with macOS's own rendering of it).
  NSApp.applicationIconImage = [name isEqualToString:@"sky"] ? nil : TsubasaAppIconImage(name);
}

void TsubasaSetAppIcon(NSString* name) {
  if (![Names() containsObject:name]) return;
  if ([name isEqualToString:@"sky"]) {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kDefaultsKey];
  } else {
    [NSUserDefaults.standardUserDefaults setObject:name forKey:kDefaultsKey];
  }
  TsubasaApplyAppIcon();
}
