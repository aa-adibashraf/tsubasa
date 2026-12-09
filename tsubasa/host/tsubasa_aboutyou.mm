// About you: what the person tells their agents once so they needn't again (a phone number, a
// delivery address, a name as it goes on forms), kept in the Mac's keychain (encrypted, this Mac
// only, never synced). The person sees, edits and deletes it in Settings › Agents; agents read it
// with `tsubasa me` and add what they'll need again with `tsubasa remember`. Never passwords, card
// numbers or one-time codes: those stay in Passwords, and are refused here.

#import <AppKit/AppKit.h>
#import <Security/Security.h>

#include "tsubasa_views.h"

namespace {

// TSUBASA_ABOUTYOU_SERVICE: another keychain item (tests keep out of the person's).
NSString* Service(void) {
  const char* env = getenv("TSUBASA_ABOUTYOU_SERVICE");
  return env ? @(env) : @"Tsubasa — About you";
}
NSString* const kAccount = @"entries";
NSString* const kForAgentsKey = @"TsubasaAboutYouForAgents";

NSMutableArray<NSDictionary*>* g_entries;  // read once, then kept

NSDictionary* Query(void) {
  return @{
    (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
    (__bridge id)kSecAttrService : Service(),
    (__bridge id)kSecAttrAccount : kAccount,
  };
}

NSMutableArray<NSDictionary*>* Entries(void) {
  if (g_entries) return g_entries;
  g_entries = [NSMutableArray array];
  NSMutableDictionary* q = [Query() mutableCopy];
  q[(__bridge id)kSecReturnData] = @YES;
  q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
  CFTypeRef out = nullptr;
  if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &out) == errSecSuccess && out) {
    NSData* data = (__bridge_transfer NSData*)out;
    NSArray* list = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([list isKindOfClass:NSArray.class]) {
      for (id e in list) {
        if ([e isKindOfClass:NSDictionary.class] && [e[@"label"] isKindOfClass:NSString.class]) [g_entries addObject:e];
      }
    }
  }
  return g_entries;
}

BOOL Save(NSString** error) {
  NSData* data = [NSJSONSerialization dataWithJSONObject:Entries() options:0 error:nil];
  NSDictionary* attrs = @{
    (__bridge id)kSecValueData : data,
    (__bridge id)kSecAttrAccessible : (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
    (__bridge id)kSecAttrLabel : Service(),
    (__bridge id)kSecAttrDescription : @"What you told your agents in Tsubasa",
  };
  OSStatus st = SecItemUpdate((__bridge CFDictionaryRef)Query(), (__bridge CFDictionaryRef)attrs);
  if (st == errSecItemNotFound) {
    NSMutableDictionary* add = [Query() mutableCopy];
    [add addEntriesFromDictionary:attrs];
    st = SecItemAdd((__bridge CFDictionaryRef)add, nullptr);
  }
  if (st != errSecSuccess && error) {
    *error = [NSString stringWithFormat:@"the keychain refused it (%d)", (int)st];
  }
  return st == errSecSuccess;
}

// A card number: 13–19 digits (spaces and dashes aside) passing Luhn's check.
BOOL LooksLikeCard(NSString* s) {
  NSMutableString* digits = [NSMutableString string];
  for (NSUInteger i = 0; i < s.length; ++i) {
    const unichar c = [s characterAtIndex:i];
    if (c >= '0' && c <= '9') [digits appendFormat:@"%C", c];
    else if (c != ' ' && c != '-') return NO;
  }
  if (digits.length < 13 || digits.length > 19) return NO;
  int sum = 0;
  BOOL dbl = NO;
  for (NSInteger i = (NSInteger)digits.length - 1; i >= 0; --i) {
    int d = [digits characterAtIndex:i] - '0';
    if (dbl && (d *= 2) > 9) d -= 9;
    sum += d;
    dbl = !dbl;
  }
  return sum % 10 == 0;
}

NSInteger IndexOf(NSString* label) {
  NSArray* list = Entries();
  for (NSUInteger i = 0; i < list.count; ++i) {
    if ([list[i][@"label"] caseInsensitiveCompare:label] == NSOrderedSame) return (NSInteger)i;
  }
  return NSNotFound;
}

}  // namespace

NSArray<NSDictionary*>* TsubasaAboutYou(void) {
  return [Entries() copy];
}

NSString* TsubasaAboutYouProblem(NSString* label, NSString* value) {
  NSString* l = label.lowercaseString;
  for (NSString* word in @[ @"password", @"passcode", @"cvv", @"cvc", @"security code", @"one-time", @"otp", @"2fa", @"secret", @"api key", @"token" ]) {
    if ([l isEqualToString:word] || [l containsString:[word stringByAppendingString:@" "]] || [l hasSuffix:word]) {
      return @"passwords, codes and keys aren't kept here: they stay in Passwords (ask the person at the page)";
    }
  }
  for (NSString* part in [value componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
    if (LooksLikeCard(part) || LooksLikeCard([part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet])) {
      return @"card numbers aren't kept here: they stay in Passwords and payment cards";
    }
  }
  if (!label.length) return @"it needs a name (phone, delivery address…)";
  if (label.length > 80 || value.length > 2000) return @"that's too long to keep";
  return nil;
}

BOOL TsubasaAboutYouSet(NSString* label, NSString* value, NSString* by, NSString* was, NSString** error) {
  label = [label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  value = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (NSString* problem = TsubasaAboutYouProblem(label, value)) {
    if (error) *error = problem;
    return NO;
  }
  NSMutableArray* list = Entries();
  NSDictionary* entry = @{@"label" : label, @"value" : value ?: @"", @"by" : by ?: @"you", @"time" : @(NSDate.date.timeIntervalSince1970)};
  NSInteger at = IndexOf(was.length ? was : label);
  if (was.length && at != NSNotFound && ![was isEqualToString:label]) {
    // Renamed: one under the new name already goes.
    const NSInteger clash = IndexOf(label);
    if (clash != NSNotFound && clash != at) {
      [list removeObjectAtIndex:clash];
      at = IndexOf(was);
    }
  }
  if (at == NSNotFound) [list addObject:entry];
  else list[at] = entry;
  const BOOL ok = Save(error);
  [NSNotificationCenter.defaultCenter postNotificationName:@"TsubasaAboutYouChanged" object:nil];
  return ok;
}

BOOL TsubasaAboutYouRemove(NSString* label) {
  const NSInteger at = IndexOf(label);
  if (at == NSNotFound) return NO;
  [Entries() removeObjectAtIndex:at];
  Save(nil);
  [NSNotificationCenter.defaultCenter postNotificationName:@"TsubasaAboutYouChanged" object:nil];
  return YES;
}

BOOL TsubasaAboutYouForAgents(void) {
  id v = [NSUserDefaults.standardUserDefaults objectForKey:kForAgentsKey];
  return v ? [v boolValue] : YES;
}

void TsubasaSetAboutYouForAgents(BOOL on) {
  [NSUserDefaults.standardUserDefaults setBool:on forKey:kForAgentsKey];
}
