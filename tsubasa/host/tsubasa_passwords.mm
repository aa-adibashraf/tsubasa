// Apple Passwords in the page, as Safari has them, with no extension: Tsubasa talks to the
// Passwords app's browser helper (PasswordManagerBrowserExtensionHelper, the native messaging host
// Apple's iCloud Passwords extension uses). macOS starts it only for a browser holding Apple's
// web-browser entitlement (Tsubasa's signed builds; a dev build's helper is killed at launch).
//
// - Pairing, once a launch: the first login field Tsubasa sees starts it; macOS shows a six-digit
//   code, and a panel under the field takes it (it goes on by itself at the sixth digit). The
//   conversation itself (SRP pairing, sealed messages) is the core's (applepw.rs).
// - A login field gets the keyboard (a click, Tab, a page loading with one focused; in the page or
//   an embedded frame): a script in Tsubasa's isolated world says what it is and where. A username
//   or password field lists the site's logins (only that site's); a new-password field offers a
//   strong password; a code field offers one-time codes (Passwords' own, Messages, Mail). Picking
//   a login asks the helper for its password (macOS may ask for Touch ID) and fills the form;
//   picking one of Passwords' codes asks for it as it is then.
// - A page waiting for a passkey in that field: the browser hands its passkeys over instead of
//   showing a menu of its own on top (showPasskeys:forTab:use:), and they're in the same list.
// - A sign-in goes through (↩ or a click with a password typed, then the page moves on or the field
//   goes): the login goes to the helper, which asks the person whether to save it (its own prompt,
//   the only one). A strong password Tsubasa made is saved at once.
//
// What the helper says and does (never codes or passwords) goes to ~/Library/Logs/Tsubasa/
// Passwords.log. Settings › Passwords turns it all on or off (TsubasaMacAutoFill in the defaults).

#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

#include <algorithm>

#include "tsubasa_views.h"
#include "tsubasa_window.h"

// The window controller (tsubasa_window.mm), for its login assistant.
@interface TsubasaWindowController (Passwords)
- (TsubasaTab)focusedTab;
- (TsubasaTab)peekedTab;  // 0: none
- (TsubasaTab)miniTab;    // 0: none
- (nullable NSWindow*)miniWindow;
- (nullable NSView*)pageViewOfTab:(TsubasaTab)tab;
- (nullable NSImage*)faviconForTab:(TsubasaTab)tab;
@end

namespace {

NSString* const kOnKey = @"TsubasaMacAutoFill";
NSString* const kNeverKey = @"TsubasaPasswordsNeverSave";
NSString* const kLastUsedKey = @"TsubasaPasswordsLastUsed";
NSString* const kOrigin = @"chrome-extension://pejdijmoenmkgeppbflobdenhhabjlaj/";
NSString* const kManifest = @"NativeMessagingHosts/com.apple.passwordmanager.json";

// --- The log (what happened, never what was typed) ---

void Log(NSString* format, ...) NS_FORMAT_FUNCTION(1, 2);
void Log(NSString* format, ...) {
  static NSFileHandle* file;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSString* dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/Tsubasa"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* path = [dir stringByAppendingPathComponent:@"Passwords.log"];
    NSDictionary* attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if ([attrs fileSize] > (1u << 20)) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) [NSData.data writeToFile:path atomically:NO];
    file = [NSFileHandle fileHandleForWritingAtPath:path];
    [file seekToEndOfFile];
  });
  va_list args;
  va_start(args, format);
  NSString* line = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  static NSDateFormatter* when;
  if (!when) {
    when = [[NSDateFormatter alloc] init];
    when.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
  }
  NSString* out = [NSString stringWithFormat:@"%@ %@\n", [when stringFromDate:NSDate.date], line];
  [file writeData:[out dataUsingEncoding:NSUTF8StringEncoding] error:nil];
  if (getenv("TSUBASA_DEBUG_PASSWORDS")) fprintf(stderr, "tsubasa-passwords: %s", out.UTF8String);
}

// A message to or from the helper, for the log: its command and request, nothing sealed.
NSString* Outline(NSString* json) {
  NSDictionary* m = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  if (![m isKindOfClass:NSDictionary.class]) return @"(not JSON)";
  NSMutableString* s = [NSMutableString stringWithFormat:@"cmd %@", m[@"cmd"]];
  id payload = m[@"payload"] ?: m[@"msg"];
  if ([payload isKindOfClass:NSString.class]) {
    payload = [NSJSONSerialization JSONObjectWithData:[payload dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
  }
  if ([payload isKindOfClass:NSDictionary.class] && payload[@"QID"]) [s appendFormat:@" %@", payload[@"QID"]];
  if (m[@"capabilities"]) {
    NSData* caps = [NSJSONSerialization dataWithJSONObject:m[@"capabilities"] options:0 error:nil];
    [s appendFormat:@" capabilities %@", caps ? [[NSString alloc] initWithData:caps encoding:NSUTF8StringEncoding] : @"?"];
  }
  if (m[@"url"]) [s appendFormat:@" url %@", m[@"url"]];
  return s;
}

// The helper, from Apple's manifest (where macOS installs it for Chrome), else where it lives.
NSString* HelperPath() {
  NSArray* dirs = @[
    @"/Library/Google/Chrome", [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Google/Chrome"],
    @"/Library/Application Support/Chromium"
  ];
  for (NSString* dir in dirs) {
    NSData* d = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:kManifest]];
    NSDictionary* m = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    NSString* path = [m isKindOfClass:NSDictionary.class] ? m[@"path"] : nil;
    if ([path isKindOfClass:NSString.class] && [NSFileManager.defaultManager isExecutableFileAtPath:path]) return path;
  }
  NSString* known = @"/System/Cryptexes/App/System/Library/CoreServices/PasswordManagerBrowserExtensionHelper.app/Contents/MacOS/"
                    @"PasswordManagerBrowserExtensionHelper";
  return [NSFileManager.defaultManager isExecutableFileAtPath:known] ? known : nil;
}

// Debugging: TSUBASA_TEST_LOGINS="a@b.c d@e.f" answers for the Passwords app (no helper, no code), with
// these for any site.
NSArray<NSString*>* TestLogins() {
  const char* logins = getenv("TSUBASA_TEST_LOGINS");
  return logins ? [@(logins) componentsSeparatedByString:@" "] : nil;
}

// What was picked last on each site. A test's stays in memory: its browser has the person's defaults.
NSDictionary<NSString*, NSString*>* g_test_last_used;
NSDictionary<NSString*, NSString*>* LastUsed() {
  return (TestLogins() ? g_test_last_used : [NSUserDefaults.standardUserDefaults dictionaryForKey:kLastUsedKey]) ?: @{};
}
void SetLastUsed(NSDictionary<NSString*, NSString*>* last) {
  if (TestLogins()) {
    g_test_last_used = last;
  } else {
    [NSUserDefaults.standardUserDefaults setObject:last forKey:kLastUsedKey];
  }
}

NSString* JSONString(id value) {
  NSData* d = [NSJSONSerialization dataWithJSONObject:@[ value ?: @"" ] options:0 error:nil];
  NSString* s = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"[\"\"]";
  return [s substringWithRange:NSMakeRange(1, s.length - 2)];
}

NSImage* PasswordsAppIcon() {
  static NSImage* icon;
  if (!icon) {
    NSURL* app = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.Passwords"];
    icon = app ? [NSWorkspace.sharedWorkspace iconForFile:app.path] : [NSImage imageWithSystemSymbolName:@"key.fill" accessibilityDescription:nil];
  }
  return icon;
}



// A strong password as Safari makes them: three groups of six, one capital, one digit
// (xxxxxx-xxxxxx-xxxxxx), letters easy to tell apart.
NSString* StrongPassword() {
  NSString* letters = @"abcdefghijkmnopqrstuvwxyz";
  NSString* digits = @"23456789";
  NSMutableString* p = [NSMutableString string];
  for (int i = 0; i < 18; ++i) [p appendFormat:@"%C", [letters characterAtIndex:arc4random_uniform((uint32_t)letters.length)]];
  const uint32_t digit = arc4random_uniform(18), upper = (digit + 1 + arc4random_uniform(17)) % 18;
  [p replaceCharactersInRange:NSMakeRange(digit, 1) withString:[NSString stringWithFormat:@"%C", [digits characterAtIndex:arc4random_uniform(8)]]];
  [p replaceCharactersInRange:NSMakeRange(upper, 1) withString:[[p substringWithRange:NSMakeRange(upper, 1)] uppercaseString]];
  [p insertString:@"-" atIndex:12];
  [p insertString:@"-" atIndex:6];
  return p;
}

// --- Page scripts (Tsubasa's isolated world: the page's scripts don't see them) ---

NSString* const kHelpers =
    @"const vis = (e) => { const r = e.getBoundingClientRect(); if (r.width < 2 || r.height < 2) return false; "
    @"const s = getComputedStyle(e); return s.visibility !== 'hidden' && s.display !== 'none'; };\n"
    @"const texty = (e) => ['text', 'email', 'tel', ''].includes((e.getAttribute('type') || 'text').toLowerCase());\n"
    // A filled field glows a moment (as Safari tints what it filled), then goes back to its look.
    @"const flash = (e) => { const was = e.style.backgroundColor, tr = e.style.transition;"
    @" e.style.transition = 'background-color 0.2s'; e.style.backgroundColor = 'rgba(255, 204, 0, 0.30)';"
    @" setTimeout(() => { e.style.transition = 'background-color 1.4s'; e.style.backgroundColor = was;"
    @" setTimeout(() => { e.style.transition = tr; }, 1500); }, 1400); };\n"
    @"const setValue = (e, v) => { e.focus(); Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(e, v);"
    @" e.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertReplacementText', data: v }));"
    @" e.dispatchEvent(new Event('change', { bubbles: true })); flash(e); };\n";

// What has the keyboard: a login form's username, password or new-password field, or a one-time
// code field, and where (CSS pixels); {iframe: true} when an embedded frame has it, with where that
// frame's page starts in this one and its scale (a transform's).
NSString* DescribeScript() {
  return [NSString stringWithFormat:@"(() => {\n%@%@", kHelpers, @R"JS(
  const el = document.activeElement;
  if (el && (el.tagName === 'IFRAME' || el.tagName === 'FRAME')) {
    const r = el.getBoundingClientRect(), s = getComputedStyle(el);
    const k = el.offsetWidth ? r.width / el.offsetWidth : 1;
    return { iframe: true, scale: k, x: r.left + k * (el.clientLeft + parseFloat(s.paddingLeft)),
             y: r.top + k * (el.clientTop + parseFloat(s.paddingTop)) };
  }
  if (!el || el.tagName !== 'INPUT' || el.disabled || el.readOnly || !document.hasFocus()) return null;
  const type = (el.getAttribute('type') || 'text').toLowerCase();
  const scope = el.form || document;
  const pws = [...scope.querySelectorAll('input[type=password]')].filter(vis);
  const ac = (el.getAttribute('autocomplete') || '').toLowerCase();
  const hint = [el.name, el.id, el.placeholder, el.getAttribute('aria-label'), el.className].join(' ').toLowerCase();
  let kind = null;
  // A code split into boxes, a digit each (4 to 8 of them in a row).
  const boxes = el.maxLength === 1 ? [...scope.querySelectorAll('input')].filter((e) => vis(e) && e.maxLength === 1) : [];
  if (boxes.length >= 4 && boxes.length <= 8) {
    kind = 'code';
  } else if (ac.includes('one-time-code') || (type !== 'password' &&
      /\botp\b|one.?time|2fa|totp|verification.?code|security.?code|auth.?code|mfa|passcode|\bcode\b/.test(hint) &&
      (el.maxLength <= 0 || el.maxLength <= 10))) {
    kind = 'code';
  } else if (type === 'password') {
    kind = ac.includes('new-password') || pws.length >= 2 ? 'new' : 'password';
  } else if (texty(el)) {
    if (/username|webauthn/.test(ac) || (ac.includes('email') && pws.length)) kind = 'user';
    else if (pws.length) {
      const all = [...scope.querySelectorAll('input')].filter(vis);
      const before = all.slice(0, all.indexOf(pws[0])).filter(texty);
      if (before[before.length - 1] === el || /user|login|email|e-mail|account|identifier/.test(hint)) kind = 'user';
    } else if (type === 'email' || /user|login|email|e-mail|identifier/.test(hint)) {
      // A first step that asks only for the name (the password comes next).
      const fields = [...scope.querySelectorAll('input:not([type=hidden]):not([type=checkbox]):not([type=radio])')].filter(vis);
      if (fields.length <= 2) kind = 'user';
    }
  }
  if (!kind) return null;
  const r = el.getBoundingClientRect();
  // What already sits at the field's right end (another password manager's button, the site's own
  // eye, an icon painted in the field): Tsubasa's key goes left of all of it.
  const mine = new Set();
  for (let e = el; e; e = e.parentElement) mine.add(e);
  const labels = el.labels ? [...el.labels] : [];
  let reserve = 0;
  for (let dx = 3; dx < Math.min(r.width * 0.5, 160); dx += 3) {
    for (const y of [r.top + r.height * 0.3, r.top + r.height * 0.5, r.top + r.height * 0.7]) {
      const top = document.elementFromPoint(r.right - dx, y);
      if (!top || mine.has(top) || labels.includes(top)) continue;
      // Something laid over the whole field (a wrapper, a floating label) isn't in the way.
      if (top.getBoundingClientRect().width > r.width * 0.6) continue;
      reserve = dx;
      break;
    }
  }
  const cs = getComputedStyle(el);
  if (cs.backgroundImage && cs.backgroundImage !== 'none' && !/gradient/.test(cs.backgroundImage)) reserve = Math.max(reserve, 30);
  return { kind, host: location.host, url: location.href, x: r.left, y: r.top, w: r.width, h: r.height,
           dpr: devicePixelRatio, value: kind === 'user' ? el.value : '', reserve, passkey: /\bwebauthn\b/.test(ac) };
})())JS"];
}

// Fills the form the keyboard is in (or the page's sign-in form) with a login.
NSString* FillScript(NSString* user, NSString* password) {
  return [NSString stringWithFormat:@"((user, pass) => {\n%@%@)(%@, %@)", kHelpers, @R"JS(
  const el = document.activeElement;
  let scope = el && el.form ? el.form : document;
  if (scope === document) {
    const pw = [...document.querySelectorAll('input[type=password]')].find(vis);
    if (pw && pw.form) scope = pw.form;
  }
  const pws = [...scope.querySelectorAll('input[type=password]')].filter(vis);
  const all = [...scope.querySelectorAll('input')].filter(vis);
  let u = all.find((e) => texty(e) && /username|email/.test((e.getAttribute('autocomplete') || '').toLowerCase()));
  if (!u && pws.length) u = all.slice(0, all.indexOf(pws[0])).filter(texty).pop();
  if (!u && !pws.length && el && el.tagName === 'INPUT' && texty(el)) u = el;
  const p = pws.find((e) => !/new-password/.test(e.getAttribute('autocomplete') || '')) || pws[0];
  if (u && user) setValue(u, user);
  if (p && pass) setValue(p, pass);
  return { user: !!u, pass: !!p };
})JS", JSONString(user), JSONString(password)];
}

// A new password into the form's new-password fields (and their confirmation).
NSString* FillNewScript(NSString* password) {
  return [NSString stringWithFormat:@"((pass) => {\n%@%@)(%@)", kHelpers, @R"JS(
  const el = document.activeElement;
  const scope = el && el.form ? el.form : document;
  const pws = [...scope.querySelectorAll('input[type=password]')].filter(vis);
  let news = pws.filter((e) => /new-password/.test(e.getAttribute('autocomplete') || ''));
  if (!news.length) news = pws.length >= 3 ? pws.slice(-2) : pws.filter((e) => e === el || pws.length === 2 || pws.length === 1);
  news.forEach((e) => setValue(e, pass));
  if (el && news.includes(el)) el.focus();
  return news.length;
})JS", JSONString(password)];
}

// A one-time code into the field that has the keyboard (or split boxes, one digit each).
NSString* FillCodeScript(NSString* code) {
  return [NSString stringWithFormat:@"((code) => {\n%@%@)(%@)", kHelpers, @R"JS(
  const el = document.activeElement;
  if (!el || el.tagName !== 'INPUT') return false;
  if (el.maxLength === 1) {
    const boxes = [...(el.form || document).querySelectorAll('input')].filter((e) => vis(e) && e.maxLength === 1);
    const start = boxes.indexOf(el);
    [...code].forEach((c, i) => { if (boxes[start + i]) setValue(boxes[start + i], c); });
    return true;
  }
  setValue(el, code);
  return true;
})JS", JSONString(code)];
}

// The login being sent (↩, or a click): the form's username and password, if a password is typed.
NSString* CaptureScript() {
  return [NSString stringWithFormat:@"(() => {\n%@%@", kHelpers, @R"JS(
  const el = document.activeElement;
  let scope = el && el.form ? el.form : document;
  let pws = [...scope.querySelectorAll('input[type=password]')].filter(vis).filter((e) => e.value);
  if (!pws.length && scope !== document) {
    scope = document;
    pws = [...document.querySelectorAll('input[type=password]')].filter(vis).filter((e) => e.value);
  }
  const all = [...scope.querySelectorAll('input')].filter(vis);
  let u = all.find((e) => texty(e) && e.value && /username|email/.test((e.getAttribute('autocomplete') || '').toLowerCase()));
  if (!u && pws.length) u = all.slice(0, all.indexOf(pws[0])).filter((e) => texty(e) && e.value).pop();
  if (!u && el && el.tagName === 'INPUT' && texty(el) && el.value) u = el;
  // New-password forms (sign up, change): the last one is the new password (the first may be the old).
  const pass = pws.length ? pws[pws.length - 1].value : '';
  return { host: location.host, url: location.href, user: u ? u.value : '', pass, kind: pws.length >= 2 ? 'new' : 'login' };
})())JS"];
}

// Whether the password typed is still in a field on the page (a failed sign-in keeps it).
NSString* StillThereScript(NSString* password) {
  return [NSString stringWithFormat:@"((pass) => [...document.querySelectorAll('input[type=password]')]"
                                    @".some((e) => e.value === pass && e.getClientRects().length > 0))(%@)",
                                    JSONString(password)];
}

}  // namespace

@protocol TsubasaPasswordListener <NSObject>
- (void)passwordEvent:(NSDictionary*)event;
@end

// --- The code panel: six boxes for the code macOS shows ---

@interface TsubasaCodeBoxes : NSView
@property(copy) void (^done)(NSString* code);
@property(copy) void (^cancel)(void);
- (BOOL)type:(NSEvent*)event;
- (void)clear;
- (void)shake;
@end

@implementation TsubasaCodeBoxes {
  NSMutableString* _digits;
  NSArray<CALayer*>* _boxes;
  NSArray<CATextLayer*>* _texts;
  CALayer* _caret;
}

- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) return nil;
  self.wantsLayer = YES;
  _digits = [NSMutableString string];
  NSMutableArray* boxes = [NSMutableArray array];
  NSMutableArray* texts = [NSMutableArray array];
  const CGFloat w = 40, h = 50, gap = 8, mid = 14;
  CGFloat x = (frame.size.width - (6 * w + 5 * gap + mid)) / 2;
  for (int i = 0; i < 6; ++i) {
    CALayer* box = [CALayer layer];
    box.frame = CGRectMake(x, 0, w, h);
    box.cornerRadius = 10;
    box.borderWidth = 1.5;
    [self.layer addSublayer:box];
    CATextLayer* t = [CATextLayer layer];
    t.frame = CGRectMake(0, 9, w, 32);
    t.alignmentMode = kCAAlignmentCenter;
    t.font = (__bridge CFTypeRef)[NSFont monospacedDigitSystemFontOfSize:26 weight:NSFontWeightSemibold];
    t.fontSize = 26;
    t.contentsScale = 2;
    [box addSublayer:t];
    [boxes addObject:box];
    [texts addObject:t];
    x += w + gap + (i == 2 ? mid : 0);
  }
  _boxes = boxes;
  _texts = texts;
  _caret = [CALayer layer];
  _caret.cornerRadius = 1;
  [self.layer addSublayer:_caret];
  CABasicAnimation* blink = [CABasicAnimation animationWithKeyPath:@"opacity"];
  blink.fromValue = @1;
  blink.toValue = @0;
  blink.duration = 0.55;
  blink.autoreverses = YES;
  blink.repeatCount = HUGE_VALF;
  [_caret addAnimation:blink forKey:@"blink"];
  [self redraw];
  return self;
}

- (BOOL)acceptsFirstResponder {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
// A click on the boxes brings Tsubasa back to the front (its window takes the keys typed).
- (void)mouseDown:(NSEvent*)event {
  [NSApp activate];
  [self.window.parentWindow makeKeyAndOrderFront:nil];
}
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  [self redraw];
}

- (void)redraw {
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
    for (NSUInteger i = 0; i < 6; ++i) {
      const BOOL current = i == MIN(self->_digits.length, 5u) && self->_digits.length < 6;
      self->_boxes[i].backgroundColor = [NSColor.textBackgroundColor colorWithAlphaComponent:0.7].CGColor;
      self->_boxes[i].borderColor = (current ? NSColor.controlAccentColor : NSColor.separatorColor).CGColor;
      self->_texts[i].foregroundColor = NSColor.labelColor.CGColor;
      self->_texts[i].string = i < self->_digits.length ? [self->_digits substringWithRange:NSMakeRange(i, 1)] : @"";
    }
    self->_caret.backgroundColor = NSColor.controlAccentColor.CGColor;
  }];
  if (_digits.length < 6) {
    const CGRect b = _boxes[_digits.length].frame;
    _caret.frame = CGRectMake(CGRectGetMidX(b) - 1, b.origin.y + 13, 2, 24);
    _caret.hidden = NO;
  } else {
    _caret.hidden = YES;
  }
  [CATransaction commit];
}

- (void)take:(NSString*)text {
  for (NSUInteger i = 0; i < text.length && _digits.length < 6; ++i) {
    const unichar c = [text characterAtIndex:i];
    if (c >= '0' && c <= '9') [_digits appendFormat:@"%C", c];
  }
  [self redraw];
  if (_digits.length == 6 && self.done) {
    NSString* code = [_digits copy];
    dispatch_async(dispatch_get_main_queue(), ^{
      self.done(code);
    });
  }
}

- (void)keyDown:(NSEvent*)event {
  [self type:event];
}

// A key typed while the panel is up (YES: it was the panel's).
- (BOOL)type:(NSEvent*)event {
  const unsigned short key = event.keyCode;
  const NSEventModifierFlags mods = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
  if (key == 53) {  // esc
    if (self.cancel) self.cancel();
    return YES;
  }
  if (key == 51 || key == 117) {  // ⌫ ⌦
    if (_digits.length) [_digits deleteCharactersInRange:NSMakeRange(_digits.length - 1, 1)];
    [self redraw];
    return YES;
  }
  if ((mods & NSEventModifierFlagCommand) && [event.charactersIgnoringModifiers isEqualToString:@"v"]) {
    [self paste:nil];
    return YES;
  }
  if (mods & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) return NO;  // shortcuts go on
  NSString* chars = event.characters ?: @"";
  if (chars.length == 1 && [chars characterAtIndex:0] >= '0' && [chars characterAtIndex:0] <= '9') {
    [self take:chars];
    return YES;
  }
  return NO;  // other keys reach the page
}

- (void)paste:(id)sender {
  [_digits setString:@""];
  [self take:[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] ?: @""];
}

- (void)clear {
  [_digits setString:@""];
  [self redraw];
}

- (void)shake {
  CAKeyframeAnimation* a = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
  a.values = @[ @0, @-10, @9, @-7, @5, @-3, @0 ];
  a.duration = 0.42;
  [self.layer addAnimation:a forKey:@"shake"];
}

@end

@interface TsubasaCodePanel : NSPanel
@end

@implementation TsubasaCodePanel
// The keyboard stays with the page: what's typed while the panel is up comes to it through the
// helper's key monitor.
- (BOOL)canBecomeKeyWindow {
  return NO;
}
- (void)cancelOperation:(id)sender {
}
@end

// --- The helper: one for the app, started when first needed, kept while Tsubasa runs ---

@interface TsubasaPasswordHelper : NSObject
+ (instancetype)shared;
@property(readonly) BOOL paired;
@property(readonly) BOOL pairing;
// Why it can't be used (nil: it can, or it's starting).
@property(readonly, copy, nullable) NSString* unavailable;
// Where the code panel goes: under this rect (screen coordinates) in this window.
@property(weak, nullable) NSWindow* window;
@property NSRect anchor;
// The person said not now to the code this launch (pairing waits until they ask).
@property(readonly) BOOL declined;
- (void)addListener:(id<TsubasaPasswordListener>)listener;
- (void)pair;
- (void)logins:(NSString*)host;
- (void)password:(NSString*)site user:(NSString*)user;
- (void)codes:(NSString*)url;
- (void)currentCode:(NSString*)url user:(NSString*)user;
// Opens the Passwords app at a site's logins, or at a new password for it.
- (void)openPasswords:(NSString*)host newPassword:(BOOL)newPassword;
- (void)save:(NSString*)host user:(NSString*)user password:(NSString*)password;
@end

@implementation TsubasaPasswordHelper {
  NSTask* _task;
  NSFileHandle* _in;
  NSMutableData* _buffer;
  TsubasaApplePasswords* _core;
  NSHashTable* _listeners;
  CFAbsoluteTime _started;
  TsubasaCodePanel* _panel;
  TsubasaCodeBoxes* _boxes;
  NSTextField* _panelTitle;
  NSTextField* _panelDetail;
  BOOL _rejected;
  BOOL _pairing;
  NSString* _unavailable;
  id _keys;
  // While the code panel is up: macOS's own code window takes the keyboard from Tsubasa; it's
  // taken back (a few times, in the first seconds, so a switch on purpose isn't fought).
  id _activations;
  CFAbsoluteTime _panelShown;
  int _takenBack;
  // While the code panel is up: it keeps clear of macOS's own code window (which shows the code to
  // type, and can come up after it, anywhere).
  NSTimer* _dodge;
}

+ (instancetype)shared {
  static TsubasaPasswordHelper* shared;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    shared = [[TsubasaPasswordHelper alloc] init];
  });
  return shared;
}

- (instancetype)init {
  if (!(self = [super init])) return nil;
  _listeners = [NSHashTable weakObjectsHashTable];
  return self;
}

- (void)addListener:(id<TsubasaPasswordListener>)listener {
  [_listeners addObject:listener];
}

- (BOOL)paired {
  if (TestLogins()) return YES;
  return _core && _task.running && tsubasa_applepw_paired(_core);
}

- (BOOL)pairing {
  return _pairing && _task.running;
}

- (NSString*)unavailable {
  return _unavailable;
}

- (BOOL)launch {
  if (_task.running) return YES;
  NSString* path = HelperPath();
  if (!path) {
    _unavailable = @"The Passwords app's helper isn't on this Mac (macOS 14 or later, with iCloud Passwords).";
    Log(@"no helper");
    return NO;
  }
  if (_core) tsubasa_applepw_free(_core);
  _core = tsubasa_applepw_new();
  _buffer = [NSMutableData data];
  _pairing = NO;
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:path];
  task.arguments = @[ kOrigin ];
  NSPipe* input = [NSPipe pipe];
  NSPipe* output = [NSPipe pipe];
  task.standardInput = input;
  task.standardOutput = output;
  task.standardError = NSFileHandle.fileHandleWithNullDevice;
  __weak TsubasaPasswordHelper* weak = self;
  output.fileHandleForReading.readabilityHandler = ^(NSFileHandle* h) {
    NSData* data = h.availableData;
    if (!data.length) {
      h.readabilityHandler = nil;
      return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      [weak took:data];
    });
  };
  task.terminationHandler = ^(NSTask* t) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [weak ended:t];
    });
  };
  NSError* error = nil;
  if (![task launchAndReturnError:&error]) {
    _unavailable = @"The Passwords app's helper didn't start.";
    Log(@"helper didn't start: %@", error.localizedDescription);
    return NO;
  }
  Log(@"helper started (pid %d)", task.processIdentifier);
  _task = task;
  _in = input.fileHandleForWriting;
  _started = CFAbsoluteTimeGetCurrent();
  _unavailable = nil;
  [self apply:tsubasa_applepw_start(_core)];
  return YES;
}

- (void)ended:(NSTask*)task {
  if (task != _task) return;
  const BOOL killedAtOnce = task.terminationReason == NSTaskTerminationReasonUncaughtSignal && CFAbsoluteTimeGetCurrent() - _started < 3;
  Log(@"helper ended: %@ %d after %.1f s", task.terminationReason == NSTaskTerminationReasonUncaughtSignal ? @"signal" : @"exit",
      task.terminationStatus, CFAbsoluteTimeGetCurrent() - _started);
  _task = nil;
  _in = nil;
  _pairing = NO;
  // macOS kills it at launch for an app without Apple's browser entitlement (a dev build).
  if (killedAtOnce) _unavailable = @"This copy of Tsubasa can't reach Passwords: it needs Tsubasa's signed build.";
  [self closePanel];
  [self tell:@{@"kind" : @"gone"}];
}

- (void)took:(NSData*)data {
  [_buffer appendData:data];
  while (_buffer.length >= 4) {
    uint32_t n = 0;
    memcpy(&n, _buffer.bytes, 4);
    if (n > (16u << 20)) {
      Log(@"helper sent a message %u bytes long: stopping it", n);
      [_task terminate];
      return;
    }
    if (_buffer.length < 4 + n) break;
    NSString* message = [[NSString alloc] initWithBytes:(const char*)_buffer.bytes + 4 length:n encoding:NSUTF8StringEncoding];
    [_buffer replaceBytesInRange:NSMakeRange(0, 4 + n) withBytes:NULL length:0];
    if (!message || !_core) continue;
    Log(@"← %@", Outline(message));
    [self apply:tsubasa_applepw_receive(_core, message.UTF8String)];
  }
}

- (void)write:(NSString*)message {
  Log(@"→ %@", Outline(message));
  NSData* body = [message dataUsingEncoding:NSUTF8StringEncoding];
  const uint32_t n = static_cast<uint32_t>(body.length);
  NSMutableData* frame = [NSMutableData dataWithBytes:&n length:4];
  [frame appendData:body];
  NSError* error = nil;
  if (![_in writeData:frame error:&error]) Log(@"couldn't write to the helper: %@", error.localizedDescription);
}

// The core's answer: messages for the helper, and what happened.
- (void)apply:(const char*)json {
  if (!json) return;
  NSDictionary* r = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:nil];
  for (NSString* m in r[@"send"]) [self write:m];
  for (NSDictionary* e in r[@"events"]) {
    NSString* kind = e[@"kind"];
    if ([kind isEqualToString:@"pin-rejected"] || [kind isEqualToString:@"failed"] || [kind isEqualToString:@"unavailable"]) {
      Log(@"event %@ %@", kind, e[@"why"] ?: [NSString stringWithFormat:@"cmd %@ status %@", e[@"cmd"], e[@"status"]]);
    } else if (e[@"count"]) {
      Log(@"event %@ (%@)", kind, e[@"count"]);
    } else {
      Log(@"event %@", kind);
    }
    if ([kind isEqualToString:@"need-pin"]) {
      _pairing = YES;
      [self showPanel];
    } else if ([kind isEqualToString:@"pin-rejected"]) {
      // The core starts a new pairing (a new code comes); the panel says so and stays.
      _rejected = YES;
      [self panelSays:@"That code didn't work" detail:@"macOS is showing a new code. Enter that one." shake:YES];
    } else if ([kind isEqualToString:@"paired"]) {
      _rejected = NO;
      _pairing = NO;
      [self panelDone];
      [self tell:e];
    } else if ([kind isEqualToString:@"unavailable"]) {
      _unavailable = e[@"why"];
      _pairing = NO;
      [self closePanel];
      [self tell:e];
    } else {
      [self tell:e];
    }
  }
}

- (void)tell:(NSDictionary*)event {
  for (id<TsubasaPasswordListener> l in _listeners.allObjects) [l passwordEvent:event];
}

// --- The code panel ---

- (void)showPanel {
  NSWindow* window = self.window ?: NSApp.keyWindow ?: NSApp.mainWindow;
  if (!_panel) {
    const CGFloat W = 380, H = 210;
    TsubasaCodePanel* p = [[TsubasaCodePanel alloc] initWithContentRect:NSMakeRect(0, 0, W, H)
                                                               styleMask:NSWindowStyleMaskBorderless
                                                                 backing:NSBackingStoreBuffered
                                                                   defer:YES];
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.hasShadow = YES;
    p.level = NSPopUpMenuWindowLevel;
    NSVisualEffectView* glass = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
    glass.material = NSVisualEffectMaterialPopover;
    glass.state = NSVisualEffectStateActive;
    glass.wantsLayer = YES;
    glass.layer.cornerRadius = 18;
    glass.layer.masksToBounds = YES;
    NSImageView* icon = [NSImageView imageViewWithImage:PasswordsAppIcon()];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.frame = NSMakeRect(14, H - 50, 34, 34);
    [glass addSubview:icon];
    _panelTitle = [NSTextField labelWithString:@""];
    _panelTitle.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _panelTitle.frame = NSMakeRect(52, H - 42, W - 72, 20);
    [glass addSubview:_panelTitle];
    _panelDetail = [NSTextField wrappingLabelWithString:@""];
    _panelDetail.font = [NSFont systemFontOfSize:12];
    _panelDetail.textColor = NSColor.secondaryLabelColor;
    _panelDetail.frame = NSMakeRect(52, H - 82, W - 72, 34);
    [glass addSubview:_panelDetail];
    _boxes = [[TsubasaCodeBoxes alloc] initWithFrame:NSMakeRect(0, 52, W, 50)];
    __weak TsubasaPasswordHelper* weak = self;
    _boxes.done = ^(NSString* code) {
      [weak entered:code];
    };
    _boxes.cancel = ^{
      [weak declinePairing];
    };
    [glass addSubview:_boxes];
    NSButton* notNow = [NSButton buttonWithTitle:@"Not Now" target:self action:@selector(declinePairing)];
    notNow.bezelStyle = NSBezelStyleAccessoryBarAction;
    [notNow sizeToFit];
    [notNow setFrameOrigin:NSMakePoint(W - 16 - notNow.frame.size.width, 14)];
    [glass addSubview:notNow];
    NSButton* passwords = [NSButton buttonWithTitle:@"Open Passwords" target:self action:@selector(openPasswords)];
    passwords.bezelStyle = NSBezelStyleAccessoryBarAction;
    [passwords sizeToFit];
    [passwords setFrameOrigin:NSMakePoint(16, 14)];
    [glass addSubview:passwords];
    p.contentView = glass;
    _panel = p;
  }
  // Already up: it stays as it is (what's typed so far included).
  if (_panel.visible) return;
  if (!_rejected) [self panelSays:@"Connect to Passwords" detail:@"Type the code macOS is showing. Tsubasa asks once each time it opens." shake:NO];
  [_boxes clear];
  // Under the field that asked, else at the top of the window.
  const NSSize size = _panel.frame.size;
  NSRect anchor = self.anchor;
  if (NSIsEmptyRect(anchor) && window) {
    const NSRect w = window.frame;
    anchor = NSMakeRect(NSMidX(w) - size.width / 2, NSMaxY(w) - 60, size.width, 0);
  }
  NSPoint origin = NSMakePoint(NSMinX(anchor), NSMinY(anchor) - 8 - size.height);
  const NSRect visible = (window.screen ?: NSScreen.mainScreen).visibleFrame;
  if (origin.y < NSMinY(visible)) origin.y = NSMaxY(anchor) + 8;
  origin.x = std::max(NSMinX(visible) + 8, std::min(origin.x, NSMaxX(visible) - size.width - 8));
  [_panel setFrameOrigin:origin];
  if (window && _panel.parentWindow != window) {
    [_panel.parentWindow removeChildWindow:_panel];
    [window addChildWindow:_panel ordered:NSWindowAbove];
  }
  [_panel orderFront:nil];
  [self watchActivations:window];
  [self dodgeCodeWindow];
  if (!_dodge) {
    __weak TsubasaPasswordHelper* weak = self;
    _dodge = [NSTimer scheduledTimerWithTimeInterval:0.4
                                             repeats:YES
                                               block:^(NSTimer*) {
                                                 [weak dodgeCodeWindow];
                                               }];
  }
  // Digits typed anywhere in Tsubasa while it's up go to it (the page keeps the keyboard).
  if (!_keys) {
    __weak TsubasaPasswordHelper* weak = self;
    _keys = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                  handler:^NSEvent*(NSEvent* event) {
                                                    TsubasaPasswordHelper* me = weak;
                                                    if (!me || !me->_panel.visible) return event;
                                                    return [me->_boxes type:event] ? nil : event;
                                                  }];
  }
}

- (void)panelSays:(NSString*)title detail:(NSString*)detail shake:(BOOL)shake {
  _panelTitle.stringValue = title;
  _panelDetail.stringValue = detail;
  if (shake) {
    [_boxes clear];
    [_boxes shake];
  }
}

- (void)panelDone {
  if (!_panel.visible) return;
  [self panelSays:@"Connected" detail:@"Your passwords are ready in Tsubasa." shake:NO];
  TsubasaCodePanel* p = _panel;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (self->_panel == p) [self closePanel];
  });
}

- (void)watchActivations:(NSWindow*)window {
  _panelShown = CFAbsoluteTimeGetCurrent();
  _takenBack = 0;
  if (_activations) return;
  __weak TsubasaPasswordHelper* weak = self;
  __weak NSWindow* weakWindow = window;
  _activations = [NSWorkspace.sharedWorkspace.notificationCenter
      addObserverForName:NSWorkspaceDidActivateApplicationNotification
                  object:nil
                   queue:NSOperationQueue.mainQueue
              usingBlock:^(NSNotification* n) {
                TsubasaPasswordHelper* me = weak;
                NSRunningApplication* app = n.userInfo[NSWorkspaceApplicationKey];
                if (!me || !me->_panel.visible || [app isEqual:NSRunningApplication.currentApplication]) return;
                Log(@"%@ took the keyboard while the code panel was up", app.bundleIdentifier ?: app.localizedName ?: @"another app");
                if (CFAbsoluteTimeGetCurrent() - me->_panelShown > 8 || me->_takenBack >= 3) return;
                me->_takenBack++;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                  [me takeKeyboardBack:weakWindow];
                });
              }];
  // Already gone by the time the panel shows (the code window came first).
  if (!NSApp.isActive) [self takeKeyboardBack:window];
}

- (void)takeKeyboardBack:(NSWindow*)window {
  if (!_panel.visible) return;
  [NSApp activate];
  if (!NSApp.isActive) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [NSApp activateIgnoringOtherApps:YES];
#pragma clang diagnostic pop
  }
  [window makeKeyAndOrderFront:nil];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    Log(@"keyboard back with Tsubasa: %@", NSApp.isActive ? @"yes" : @"no");
  });
}

// macOS's code window (Apple's helper shows the code there): on screen, in Cocoa's coordinates.
static NSArray<NSValue*>* CodeWindows(void) {
  NSMutableSet<NSNumber*>* pids = [NSMutableSet set];
  for (NSRunningApplication* app in
       [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.PasswordManagerBrowserExtensionHelper"]) {
    [pids addObject:@(app.processIdentifier)];
  }
  NSMutableArray<NSValue*>* out = [NSMutableArray array];
  if (!pids.count) return out;
  CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
  if (!list) return out;
  // Quartz measures from the top of the main screen, down.
  const CGFloat top = NSMaxY(NSScreen.screens.firstObject.frame);
  for (NSDictionary* w in (__bridge NSArray*)list) {
    if (![pids containsObject:w[(id)kCGWindowOwnerPID]]) continue;
    CGRect r;
    if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r)) continue;
    if (r.size.width < 80 || r.size.height < 60) continue;  // not a menu-bar item or a sliver
    [out addObject:[NSValue valueWithRect:NSMakeRect(r.origin.x, top - r.origin.y - r.size.height, r.size.width, r.size.height)]];
  }
  CFRelease(list);
  return out;
}

// The code panel moves out from over macOS's code window: under it, else over it, else beside it.
- (void)dodgeCodeWindow {
  if (!_panel.visible) {
    [_dodge invalidate];
    _dodge = nil;
    return;
  }
  const NSRect mine = _panel.frame;
  for (NSValue* v in CodeWindows()) {
    const NSRect code = v.rectValue;
    if (!NSIntersectsRect(NSInsetRect(mine, -6, -6), code)) continue;
    NSScreen* screen = _panel.screen ?: NSScreen.mainScreen;
    const NSRect vis = screen.visibleFrame;
    const NSSize size = mine.size;
    const CGFloat x = std::clamp(NSMidX(code) - size.width / 2, NSMinX(vis) + 8, NSMaxX(vis) - size.width - 8);
    NSPoint to;
    if (NSMinY(code) - 12 - size.height >= NSMinY(vis)) {
      to = NSMakePoint(x, NSMinY(code) - 12 - size.height);
    } else if (NSMaxY(code) + 12 + size.height <= NSMaxY(vis)) {
      to = NSMakePoint(x, NSMaxY(code) + 12);
    } else {
      const CGFloat y = std::clamp(NSMidY(code) - size.height / 2, NSMinY(vis) + 8, NSMaxY(vis) - size.height - 8);
      to = NSMaxX(vis) - NSMaxX(code) >= size.width + 12 ? NSMakePoint(NSMaxX(code) + 12, y) : NSMakePoint(NSMinX(code) - 12 - size.width, y);
    }
    Log(@"code panel %@ over macOS's code window %@ (screen %@): to %@", NSStringFromRect(mine), NSStringFromRect(code),
        NSStringFromRect(vis), NSStringFromPoint(to));
    [_panel setFrame:NSMakeRect(to.x, to.y, size.width, size.height) display:YES animate:NO];
    if (!NSEqualPoints(_panel.frame.origin, to)) Log(@"code panel stayed at %@", NSStringFromRect(_panel.frame));
    return;
  }
}

- (void)closePanel {
  if (!_panel) return;
  [_dodge invalidate];
  _dodge = nil;
  if (_activations) [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:_activations];
  _activations = nil;
  [_panel.parentWindow removeChildWindow:_panel];
  [_panel orderOut:nil];
  if (_keys) [NSEvent removeMonitor:_keys];
  _keys = nil;
}

- (void)entered:(NSString*)code {
  if (!_core) return;
  [self panelSays:@"Connecting…" detail:@"" shake:NO];
  [self apply:tsubasa_applepw_pin(_core, code.UTF8String)];
}

- (void)declinePairing {
  Log(@"code: not now");
  _declined = YES;
  _pairing = NO;
  if (_core) [self apply:tsubasa_applepw_cancel_pin(_core)];
  [self closePanel];
  [self tell:@{@"kind" : @"pin-cancelled"}];
}

- (void)openPasswords {
  TsubasaOpenPasswordsApp();
}

// --- Requests ---

- (void)pair {
  if (self.paired || ![self launch] || !_core) return;
  _declined = NO;
  if (_pairing) {
    if (!_panel.visible) [self showPanel];
    return;
  }
  [self apply:tsubasa_applepw_pair(_core)];
}

- (void)logins:(NSString*)host {
  if (NSArray<NSString*>* test = TestLogins()) {
    NSMutableArray* logins = [NSMutableArray array];
    for (NSString* user in test) {
      if (user.length) [logins addObject:@{@"user" : user, @"site" : host}];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      [self tell:@{@"kind" : @"logins", @"host" : host, @"logins" : logins, @"auth" : @YES}];
    });
    return;
  }
  if ([self launch] && _core) [self apply:tsubasa_applepw_logins(_core, host.UTF8String)];
}

- (void)password:(NSString*)site user:(NSString*)user {
  if ([self launch] && _core) [self apply:tsubasa_applepw_password(_core, site.UTF8String, user.UTF8String)];
}

- (void)openPasswords:(NSString*)host newPassword:(BOOL)newPassword {
  if ([self launch] && _core) {
    [self apply:tsubasa_applepw_open(_core, host.UTF8String, newPassword)];
  } else {
    TsubasaOpenPasswordsApp();
  }
}

- (void)codes:(NSString*)url {
  if (NSArray<NSString*>* test = TestLogins()) {
    // As Passwords gives its own: whose they are, without the code.
    NSMutableArray* codes = [NSMutableArray array];
    for (NSString* user in test) {
      if (user.length) [codes addObject:@{@"code" : @"", @"source" : @"totp", @"domain" : [NSURL URLWithString:url].host ?: @"", @"user" : user}];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      [self tell:@{@"kind" : @"codes", @"codes" : codes, @"auth" : @YES}];
    });
    return;
  }
  if ([self launch] && _core) [self apply:tsubasa_applepw_codes(_core, url.UTF8String)];
}

- (void)currentCode:(NSString*)url user:(NSString*)user {
  if (NSArray<NSString*>* test = TestLogins()) {
    // 100001 for the first, 100002 for the second…
    NSMutableArray* codes = [NSMutableArray array];
    for (NSString* u in test) {
      [codes addObject:@{@"code" : [NSString stringWithFormat:@"%lu", 100001 + (unsigned long)codes.count], @"source" : @"totp", @"domain" : [NSURL URLWithString:url].host ?: @"", @"user" : u}];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      [self tell:@{@"kind" : @"current-code", @"codes" : codes}];
    });
    return;
  }
  if ([self launch] && _core) [self apply:tsubasa_applepw_current_code(_core, url.UTF8String, user.UTF8String)];
}

- (void)save:(NSString*)host user:(NSString*)user password:(NSString*)password {
  if ([self launch] && _core) [self apply:tsubasa_applepw_save(_core, host.UTF8String, user.UTF8String, password.UTF8String)];
}

@end

// --- The list under a login field: Apple Passwords' logins, codes or a strong password ---


@interface TsubasaLoginRow : NSView
@property(copy) void (^pick)(void);
@property(nonatomic) BOOL selected;
@end

@implementation TsubasaLoginRow {
  BOOL _hover;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (void)paint {
  self.layer.backgroundColor = _selected ? NSColor.controlAccentColor.CGColor
                             : _hover    ? [NSColor.labelColor colorWithAlphaComponent:0.07].CGColor
                                         : NSColor.clearColor.CGColor;
  for (NSView* v in self.subviews) {
    if ([v isKindOfClass:NSTextField.class]) {
      NSTextField* t = (NSTextField*)v;
      t.textColor = _selected ? NSColor.whiteColor : ([t.identifier isEqualToString:@"sub"] ? NSColor.secondaryLabelColor : NSColor.labelColor);
    }
  }
}
- (void)setSelected:(BOOL)selected {
  _selected = selected;
  [self paint];
}
- (void)mouseDown:(NSEvent*)event {
  if (self.pick) self.pick();
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* a in self.trackingAreas) [self removeTrackingArea:a];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways
                                                       owner:self
                                                    userInfo:nil]];
}
- (void)mouseEntered:(NSEvent*)event {
  _hover = YES;
  [self paint];
}
- (void)mouseExited:(NSEvent*)event {
  _hover = NO;
  [self paint];
}
@end

@interface TsubasaLoginList : NSPanel
@end

@implementation TsubasaLoginList {
  NSMutableArray<TsubasaLoginRow*>* _rows;
  NSInteger _selected;
}

- (instancetype)init {
  self = [super initWithContentRect:NSMakeRect(0, 0, 300, 40)
                          styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                            backing:NSBackingStoreBuffered
                              defer:YES];
  self.opaque = NO;
  self.backgroundColor = NSColor.clearColor;
  self.hasShadow = YES;
  self.level = NSPopUpMenuWindowLevel;
  self.hidesOnDeactivate = YES;
  _rows = [NSMutableArray array];
  _selected = -1;
  return self;
}

- (BOOL)canBecomeKeyWindow {
  return NO;
}

// The badge on a row's left: the site's icon, or a symbol.
- (NSView*)badge:(NSDictionary*)r {
  const CGFloat d = 30;
  NSView* v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, d, d)];
  v.wantsLayer = YES;
  v.layer.cornerRadius = d / 2;
  // One quiet look for every row: the site's icon on a tile, else a symbol.
  v.layer.cornerRadius = 8;
  v.layer.backgroundColor = [NSColor.labelColor colorWithAlphaComponent:0.07].CGColor;
  if ([r[@"image"] isKindOfClass:NSImage.class]) {
    NSImageView* i = [NSImageView imageViewWithImage:r[@"image"]];
    i.imageScaling = NSImageScaleProportionallyUpOrDown;
    i.frame = NSMakeRect(7, 7, 16, 16);
    [v addSubview:i];
  } else {
    NSImageView* i = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:r[@"symbol"] ?: @"key.fill" accessibilityDescription:nil]];
    i.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium];
    i.contentTintColor = NSColor.secondaryLabelColor;
    i.frame = NSMakeRect(6, 6, 18, 18);
    [v addSubview:i];
  }
  return v;
}

// Rows: @{@"title", @"subtitle", @"image" (the site's icon) or @"symbol", @"mono" (title in
// digits), @"auth" (filling asks for Touch ID), @"footer" (a small last row, set apart; @"hint" on its
// right), @"pick" (block)}. The header names Passwords
// and the site.
- (void)setRows:(NSArray<NSDictionary*>*)rows width:(CGFloat)width header:(NSString*)site {
  const CGFloat rowH = 46, footH = 32, headH = 30, pad = 6;
  CGFloat H = headH + 2 * pad;
  BOOL foot = NO;  // the footers go together, under one line
  for (NSDictionary* r in rows) {
    const BOOL footer = [r[@"footer"] boolValue];
    H += footer ? footH + (foot ? 0 : 7) : rowH;
    foot = footer;
  }
  NSVisualEffectView* glass = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, width, H)];
  glass.material = NSVisualEffectMaterialMenu;
  glass.state = NSVisualEffectStateActive;
  glass.blendingMode = NSVisualEffectBlendingModeBehindWindow;
  glass.wantsLayer = YES;
  glass.layer.cornerRadius = 13;
  glass.layer.masksToBounds = YES;
  glass.layer.borderWidth = 0.5;
  glass.layer.borderColor = [NSColor.labelColor colorWithAlphaComponent:0.12].CGColor;
  // Header: where these come from.
  CGFloat y = H - pad - headH;
  NSImageView* app = [NSImageView imageViewWithImage:PasswordsAppIcon()];
  app.imageScaling = NSImageScaleProportionallyUpOrDown;
  app.frame = NSMakeRect(12, y + 6, 18, 18);
  [glass addSubview:app];
  NSTextField* from = [NSTextField labelWithString:@"Passwords"];
  from.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
  from.textColor = NSColor.secondaryLabelColor;
  [from sizeToFit];
  [from setFrameOrigin:NSMakePoint(36, y + 7)];
  [glass addSubview:from];
  if (site.length) {
    NSTextField* where = [NSTextField labelWithString:site];
    where.font = [NSFont systemFontOfSize:11];
    where.textColor = NSColor.tertiaryLabelColor;
    where.alignment = NSTextAlignmentRight;
    where.lineBreakMode = NSLineBreakByTruncatingHead;
    const CGFloat x0 = NSMaxX(from.frame) + 12;
    where.frame = NSMakeRect(x0, y + 8, width - 14 - x0, 15);
    [glass addSubview:where];
  }
  [_rows removeAllObjects];
  foot = NO;
  for (NSDictionary* r in rows) {
    const BOOL footer = [r[@"footer"] boolValue];
    const BOOL first = footer && !foot;
    foot = footer;
    if (first) {
      y -= 7;
      NSBox* line = [[NSBox alloc] initWithFrame:NSMakeRect(12, y + 3, width - 24, 1)];
      line.boxType = NSBoxSeparator;
      [glass addSubview:line];
    }
    const CGFloat h = footer ? footH : rowH;
    y -= h;
    TsubasaLoginRow* row = [[TsubasaLoginRow alloc] initWithFrame:NSMakeRect(pad, y, width - 2 * pad, h)];
    row.wantsLayer = YES;
    row.layer.cornerRadius = 8;
    row.pick = r[@"pick"];
    if (footer) {
      NSTextField* t = [NSTextField labelWithString:r[@"title"]];
      t.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
      t.frame = NSMakeRect(12, 8, width - 2 * pad - 24, 16);
      [row addSubview:t];
      if ([r[@"hint"] length]) {
        NSTextField* hint = [NSTextField labelWithString:r[@"hint"]];
        hint.identifier = @"sub";
        hint.font = [NSFont systemFontOfSize:11];
        hint.alignment = NSTextAlignmentRight;
        hint.frame = NSMakeRect(width - 2 * pad - 170, 8, 158, 15);
        [row addSubview:hint];
      }
    } else {
      NSView* badge = [self badge:r];
      [badge setFrameOrigin:NSMakePoint(8, (h - 30) / 2)];
      [row addSubview:badge];
      const BOOL two = [r[@"subtitle"] length] > 0;
      const CGFloat right = [r[@"auth"] boolValue] ? 28 : 0;
      if (right > 0) {
        // Filling it asks for Touch ID (or the Mac's password).
        NSImageView* touch = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"touchid" accessibilityDescription:@"Touch ID"]];
        touch.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightRegular];
        touch.contentTintColor = NSColor.tertiaryLabelColor;
        touch.frame = NSMakeRect(width - 2 * pad - 30, (h - 18) / 2, 18, 18);
        [row addSubview:touch];
      }
      NSTextField* title = [NSTextField labelWithString:r[@"title"]];
      title.font = [r[@"mono"] boolValue] ? [NSFont monospacedDigitSystemFontOfSize:16 weight:NSFontWeightSemibold]
                                           : [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
      title.lineBreakMode = NSLineBreakByTruncatingTail;
      title.frame = NSMakeRect(48, two ? 23 : 14, width - 2 * pad - 58 - right, 19);
      [row addSubview:title];
      if (two) {
        NSTextField* sub = [NSTextField labelWithString:r[@"subtitle"]];
        sub.identifier = @"sub";
        sub.font = [r[@"monoSub"] boolValue] ? [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular] : [NSFont systemFontOfSize:11];
        sub.lineBreakMode = NSLineBreakByTruncatingTail;
        sub.frame = NSMakeRect(48, 7, width - 2 * pad - 58 - right, 15);
        [row addSubview:sub];
      }
    }
    [row setSelected:NO];
    [glass addSubview:row];
    [_rows addObject:row];
  }
  self.contentView = glass;
  [self setContentSize:NSMakeSize(width, H)];
  _selected = -1;
}

- (void)moveSelection:(NSInteger)by {
  if (!_rows.count) return;
  if (_selected >= 0) [_rows[_selected] setSelected:NO];
  const NSInteger n = static_cast<NSInteger>(_rows.count);
  _selected = _selected < 0 ? (by > 0 ? 0 : n - 1) : (_selected + by + n) % n;
  [_rows[_selected] setSelected:YES];
}

// For tests: each row's words, the chosen one's in brackets.
- (NSString*)said {
  NSMutableArray* all = [NSMutableArray array];
  for (TsubasaLoginRow* row in _rows) {
    NSMutableArray* words = [NSMutableArray array];
    for (NSView* v in row.subviews) {
      if ([v isKindOfClass:NSTextField.class]) [words addObject:((NSTextField*)v).stringValue];
    }
    NSString* said = [words componentsJoinedByString:@" / "];
    [all addObject:row.selected ? [NSString stringWithFormat:@"[%@]", said] : said];
  }
  return [all componentsJoinedByString:@" | "];
}

- (BOOL)pickSelected {
  if (_selected < 0 || _selected >= (NSInteger)_rows.count) return NO;
  if (_rows[_selected].pick) _rows[_selected].pick();
  return YES;
}

@end

// --- "Save the password?" over the page ---

@interface TsubasaSavePrompt : NSPanel
@end

@implementation TsubasaSavePrompt
- (BOOL)canBecomeKeyWindow {
  return NO;
}
@end

// --- The key in a login field (as Safari's): opens the list again ---

@interface TsubasaKeyButton : NSPanel
@property(copy) void (^press)(void);
@end

@interface TsubasaKeyView : NSView
@property(copy) void (^press)(void);
@end

@implementation TsubasaKeyView {
  BOOL _hover;
  NSImageView* _icon;
}
- (instancetype)initWithFrame:(NSRect)frame {
  if (!(self = [super initWithFrame:frame])) return nil;
  self.wantsLayer = YES;
  self.layer.cornerRadius = 6;
  _icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"key.fill" accessibilityDescription:@"Passwords"]];
  _icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:12 weight:NSFontWeightSemibold];
  _icon.frame = NSInsetRect(self.bounds, 3, 3);
  [self addSubview:_icon];
  self.toolTip = @"Passwords";
  [self paint];
  return self;
}
- (void)paint {
  self.layer.backgroundColor = _hover ? [NSColor.controlAccentColor colorWithAlphaComponent:0.16].CGColor : NSColor.clearColor.CGColor;
  _icon.contentTintColor = _hover ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (void)mouseDown:(NSEvent*)event {
  if (self.press) self.press();
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  for (NSTrackingArea* a in self.trackingAreas) [self removeTrackingArea:a];
  [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
                                                     options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingCursorUpdate
                                                       owner:self
                                                    userInfo:nil]];
}
- (void)cursorUpdate:(NSEvent*)event {
  [NSCursor.pointingHandCursor set];
}
- (void)mouseEntered:(NSEvent*)event {
  _hover = YES;
  [self paint];
}
- (void)mouseExited:(NSEvent*)event {
  _hover = NO;
  [self paint];
}
@end

@implementation TsubasaKeyButton
- (instancetype)init {
  self = [super initWithContentRect:NSMakeRect(0, 0, 22, 22)
                          styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                            backing:NSBackingStoreBuffered
                              defer:YES];
  self.opaque = NO;
  self.backgroundColor = NSColor.clearColor;
  self.hasShadow = NO;
  self.level = NSPopUpMenuWindowLevel;
  self.hidesOnDeactivate = YES;
  TsubasaKeyView* v = [[TsubasaKeyView alloc] initWithFrame:NSMakeRect(0, 0, 22, 22)];
  __weak TsubasaKeyButton* weak = self;
  v.press = ^{
    if (weak.press) weak.press();
  };
  self.contentView = v;
  return self;
}
- (BOOL)canBecomeKeyWindow {
  return NO;
}
@end

// --- The login assistant: one per window ---

@interface TsubasaLoginAssist : NSObject <TsubasaPasswordListener>
- (instancetype)initWithController:(TsubasaWindowController*)controller;
- (void)tab:(TsubasaTab)tab url:(NSString*)url loading:(float)loading;
- (void)tabClosed:(TsubasaTab)tab;
- (void)fillPassword;
- (BOOL)passkeys:(NSArray<NSDictionary*>*)passkeys tab:(TsubasaTab)tab use:(BOOL (^)(NSInteger index))use;
- (BOOL)listShown;
- (NSString*)test;
@end

// What a passkey's row says under its name: that it's a passkey, and where it's kept when the browser
// says (it can also say what to press, "Use device sign-in", which the row's fingerprint does already).
static NSString* PasskeyDetail(NSString* said) {
  if (!said.length || [said hasPrefix:@"Use "]) return @"Passkey";
  return [said rangeOfString:@"passkey" options:NSCaseInsensitiveSearch].length ? said : [@"Passkey • " stringByAppendingString:said];
}

@implementation TsubasaLoginAssist {
  __weak TsubasaWindowController* _controller;
  id _monitor;
  TsubasaLoginList* _list;
  TsubasaSavePrompt* _prompt;
  // The field the list is for (its frame: -1 the page itself).
  TsubasaTab _listTab;
  NSInteger _listFrame;
  NSString* _listHost;
  NSDictionary* _field;
  NSRect _fieldOnScreen;
  // Logins per host, as the helper last said (and when).
  NSMutableDictionary<NSString*, NSDictionary*>* _logins;
  // A fill waiting for its password: tab, frame and host.
  TsubasaTab _fillTab;
  NSInteger _fillFrame;
  NSString* _fillHost;
  // One of Passwords' codes picked, waiting for the code as it is now: @{tab, frame, host, user, domain, code (as listed)}.
  NSDictionary* _codeWanted;
  // What was filled per host (no "Save?" for it), and strong passwords made per host.
  NSMutableDictionary<NSString*, NSString*>* _filled;
  NSMutableDictionary<NSString*, NSString*>* _made;
  // A login being sent, per tab: @{host, url, user, pass, at}.
  NSMutableDictionary<NSNumber*, NSDictionary*>* _sending;
  // A username typed on a first step, per host (the password comes on the next page).
  NSMutableDictionary<NSString*, NSString*>* _firstStep;
  // Tabs with a login form in use (↩ and clicks there are watched), and the frame it's in.
  NSMutableDictionary<NSNumber*, NSNumber*>* _watching;
  CFAbsoluteTime _quietUntil;
  // Where each page was last, by tab.
  NSMutableDictionary<NSNumber*, NSString*>* _lastURL;
  // The last click or key was in the mini window (off-screen, no window of a test's is the key one).
  BOOL _inMini;
  // Hosts asked for and not answered yet (and when).
  NSMutableDictionary<NSString*, NSNumber*>* _asking;
  // The key in the field, and what it was placed against (to take it away when that moves).
  TsubasaKeyButton* _key;
  NSTimer* _keyWatch;
  NSRect _keyPage;
  // The next look is the person's doing (a click, ⇥, the key): an empty list may say so.
  BOOL _askedNext;
  BOOL _asked;
  // Scrolling: the list and key go, and come back when it stops.
  NSTimer* _scrollEnd;
  // Being looked at again, in case it moved.
  BOOL _following;
  // The passkeys a page waits for one of (see showPasskeys:forTab:use:), and its tab.
  TsubasaTab _passkeyTab;
  NSArray<NSDictionary*>* _passkeys;
  BOOL (^_usePasskey)(NSInteger index);
}

- (instancetype)initWithController:(TsubasaWindowController*)controller {
  if (!(self = [super init])) return nil;
  _controller = controller;
  _logins = [NSMutableDictionary dictionary];
  _filled = [NSMutableDictionary dictionary];
  _made = [NSMutableDictionary dictionary];
  _sending = [NSMutableDictionary dictionary];
  _firstStep = [NSMutableDictionary dictionary];
  _watching = [NSMutableDictionary dictionary];
  _asking = [NSMutableDictionary dictionary];
  _lastURL = [NSMutableDictionary dictionary];
  _listFrame = -1;
  [TsubasaPasswordHelper.shared addListener:self];
  __weak TsubasaLoginAssist* weak = self;
  _monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp | NSEventMaskKeyDown |
                                                           NSEventMaskKeyUp | NSEventMaskScrollWheel
                                                   handler:^NSEvent*(NSEvent* event) {
                                                     TsubasaLoginAssist* me = weak;
                                                     return me ? [me handle:event] : event;
                                                   }];
  return self;
}

- (void)dealloc {
  if (_monitor) [NSEvent removeMonitor:_monitor];
}

- (BOOL)on {
  return TsubasaMacAutoFillOn() && TsubasaMacAutoFillAvailable();
}

- (NSView*)pageOf:(TsubasaTab)tab {
  return [_controller pageViewOfTab:tab];
}

// The page in hand: the mini window's while that has the keyboard, the one in Peek, or the strip's.
- (TsubasaTab)frontTab {
  TsubasaWindowController* c = _controller;
  if (c.miniTab && (c.miniWindow.isKeyWindow || (_inMini && !c.window.isKeyWindow))) return c.miniTab;
  return c.peekedTab ?: c.focusedTab;
}

// The same, if the page itself has its window's keyboard (0: something else there does).
- (TsubasaTab)focusedPageTab {
  const TsubasaTab tab = self.frontTab;
  NSView* page = [self pageOf:tab];
  return page && page.window.firstResponder == page ? tab : 0;
}

// The window the page in hand is in (the mini window is one of its own).
- (NSWindow*)windowOf:(TsubasaTab)tab {
  return [self pageOf:tab].window ?: _controller.window;
}

- (void)run:(NSString*)script tab:(TsubasaTab)tab frame:(NSInteger)frame done:(void (^)(id result))done {
  id<TsubasaWindowDelegate> d = _controller.delegate;
  if (frame >= 0 && [d respondsToSelector:@selector(tsubasaRunScript:inTab:frame:done:)]) {
    [d tsubasaRunScript:script inTab:tab frame:frame done:done];
  } else if ([d respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) {
    [d tsubasaRunScript:script inTab:tab done:done];
  } else {
    done(nil);
  }
}

// --- Events in this window, and in the mini window ---

- (NSEvent*)handle:(NSEvent*)event {
  TsubasaWindowController* c = _controller;
  if (!c || !event.window || !self.on) return event;
  if (event.window != c.window && (!c.miniTab || event.window != c.miniWindow)) return event;
  if (event.type != NSEventTypeScrollWheel) _inMini = event.window != c.window;
  const TsubasaTab front = self.frontTab;
  NSNumber* watched = _watching[@(front)];
  switch (event.type) {
    case NSEventTypeKeyDown: {
      const unsigned short key = event.keyCode;
      if (_list.visible) {
        if (key == 125 || key == 126) {  // ↓ ↑
          [_list moveSelection:key == 125 ? 1 : -1];
          return nil;
        }
        if ((key == 36 || key == 76) && [_list pickSelected]) return nil;  // ↩
        if (key == 53) {  // esc
          [self hideList];
          return nil;
        }
        // Typing in a username field narrows the list (after the key); elsewhere it goes. ⇥ moves on.
        if (key != 48 && ![_field[@"kind"] isEqualToString:@"user"]) [self hideList];
      }
      if ((key == 36 || key == 76) && watched) [self captureIn:front frame:watched.integerValue];
      return event;
    }
    case NSEventTypeKeyUp: {
      const unsigned short key = event.keyCode;
      if (key == 48) {  // ⇥ into a field
        _askedNext = YES;
        [self lookSoon];
      } else if (!TsubasaPasswordHelper.shared.pairing && [_field[@"kind"] isEqualToString:@"user"] && _listTab == front &&
                 key != 125 && key != 126 && key != 53 &&
                 key != 36 && key != 76 && !(event.modifierFlags & NSEventModifierFlagCommand)) {
        [self lookSoon];  // the list follows what's typed
      }
      return event;
    }
    case NSEventTypeLeftMouseDown:
      if (_list.visible) [self hideList];
      if (watched) [self captureIn:front frame:watched.integerValue];
      return event;
    case NSEventTypeLeftMouseUp:
      _askedNext = YES;
      [self lookSoon];
      return event;
    case NSEventTypeScrollWheel: {
      const BOOL had = _key.visible;
      if (_list.visible) [self hideList];
      [self hideKey];
      if (had) {
        [_scrollEnd invalidate];
        __weak TsubasaLoginAssist* weak = self;
        _scrollEnd = [NSTimer scheduledTimerWithTimeInterval:0.35
                                                     repeats:NO
                                                       block:^(NSTimer*) {
                                                         [weak look];
                                                       }];
      }
      return event;
    }
    default:
      return event;
  }
}

- (void)lookSoon {
  __weak TsubasaLoginAssist* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    [weak look];
  });
}

// What has the keyboard in the focused page (or the frame in it that has it).
- (void)look {
  _asked = _askedNext;
  _askedNext = NO;
  if (!self.on || CFAbsoluteTimeGetCurrent() < _quietUntil) return;
  const TsubasaTab tab = [self focusedPageTab];
  NSView* page = [self pageOf:tab];
  if (!tab || !page) {
    [self hideKey];
    return;
  }
  // Chrome's page view says whether a text field has the keyboard (0: none).
  if ([page respondsToSelector:@selector(textInputType)] && ((int (*)(id, SEL))objc_msgSend)(page, @selector(textInputType)) == 0) {
    [self hideList];
    [self hideKey];
    return;
  }
  __weak TsubasaLoginAssist* weak = self;
  [self fieldIn:tab
           done:^(NSDictionary* field, NSInteger frame) {
             [weak described:field tab:tab frame:frame];
           }];
}

// The login field that has the keyboard in a page, or in a frame of it (a sign-in box from another
// site, or another part of this one), placed in the page's own CSS pixels; nil: none has.
- (void)fieldIn:(TsubasaTab)tab done:(void (^)(NSDictionary* field, NSInteger frame))done {
  [self fieldIn:tab frame:-1 x:0 y:0 scale:1 done:done];
}

// The page, then each frame in turn: those on the way to the field (each says its next one has the
// keyboard) come before it, and add up to where its own page starts. The browser can't say: it only
// places frames that have a process of their own (tsubasaPoint:inFrame:tab:).
- (void)fieldIn:(TsubasaTab)tab
          frame:(NSInteger)frame
              x:(double)x
              y:(double)y
          scale:(double)scale
           done:(void (^)(NSDictionary* field, NSInteger frame))done {
  __weak TsubasaLoginAssist* weak = self;
  [self run:DescribeScript()
        tab:tab
      frame:frame
       done:^(id result) {
         TsubasaLoginAssist* me = weak;
         if (!me) return;
         NSDictionary* r = [result isKindOfClass:NSDictionary.class] ? result : nil;
         const double left = x + scale * [r[@"x"] doubleValue], top = y + scale * [r[@"y"] doubleValue];
         if (r[@"kind"]) {
           NSMutableDictionary* field = [r mutableCopy];
           field[@"x"] = @(left);
           field[@"y"] = @(top);
           for (NSString* size in @[ @"w", @"h", @"reserve" ]) field[size] = @(scale * [r[size] doubleValue]);
           done(field, frame);
           return;
         }
         const BOOL inside = [r[@"iframe"] boolValue];
         id<TsubasaWindowDelegate> d = me->_controller.delegate;
         const NSUInteger frames = [d respondsToSelector:@selector(tsubasaFramesInTab:)] ? [d tsubasaFramesInTab:tab].count : 0;
         if ((frame < 0 && !inside) || frame + 1 >= std::min<NSInteger>(static_cast<NSInteger>(frames), 24)) {
           done(nil, -1);
           return;
         }
         [me fieldIn:tab
               frame:frame + 1
                   x:inside ? left : x
                   y:inside ? top : y
               scale:inside ? scale * [r[@"scale"] doubleValue] : scale
                done:done];
       }];
}

// Where a field is on screen.
- (NSRect)screenRectOf:(NSDictionary*)field tab:(TsubasaTab)tab {
  NSView* page = [self pageOf:tab];
  NSWindow* window = page.window;
  if (!page || !window) return NSZeroRect;
  const CGFloat backing = window.backingScaleFactor ?: 2;
  const CGFloat zoom = [field[@"dpr"] doubleValue] > 0 ? [field[@"dpr"] doubleValue] / backing : 1;
  const CGFloat w = [field[@"w"] doubleValue] * zoom, h = [field[@"h"] doubleValue] * zoom;
  // Chrome's page view isn't flipped: the field's top is from its top edge.
  const NSRect inPage = NSMakeRect([field[@"x"] doubleValue] * zoom, page.bounds.size.height - [field[@"y"] doubleValue] * zoom - h, w, h);
  return [window convertRectToScreen:[page convertRect:inPage toView:nil]];
}

// The field moved (its page still settling, a banner gone): the key and the list go with it.
- (void)follow {
  if (_following) return;
  _following = YES;
  const TsubasaTab tab = _listTab;
  __weak TsubasaLoginAssist* weak = self;
  [self fieldIn:tab
           done:^(NSDictionary* field, NSInteger frame) {
             TsubasaLoginAssist* me = weak;
             if (!me) return;
             me->_following = NO;
             if (!field || tab != me->_listTab || frame != me->_listFrame || ![field[@"host"] isEqual:me->_listHost] ||
                 ![field[@"kind"] isEqual:me->_field[@"kind"]]) {
               return;
             }
             const NSRect was = me->_fieldOnScreen, now = [me screenRectOf:field tab:tab];
             const BOOL still = std::abs(NSMinX(was) - NSMinX(now)) < 1 && std::abs(NSMinY(was) - NSMinY(now)) < 1 &&
                                std::abs(was.size.width - now.size.width) < 1 && std::abs(was.size.height - now.size.height) < 1;
             if (still || NSIsEmptyRect(now)) return;
             me->_field = field;
             me->_fieldOnScreen = now;
             NSView* page = [me pageOf:tab];
             if (!NSIntersectsRect(now, [page.window convertRectToScreen:[page convertRect:page.bounds toView:nil]])) {
               [me hideList];
               [me hideKey];
               return;
             }
             if (me->_key.visible) [me showKey];
             if (me->_list.visible) [me placeList];
           }];
}

- (void)described:(NSDictionary*)field tab:(TsubasaTab)tab frame:(NSInteger)frame {
  if (![field isKindOfClass:NSDictionary.class] || !field[@"kind"] || tab != [self focusedPageTab]) {
    [self hideList];
    [self hideKey];
    return;
  }
  _watching[@(tab)] = @(frame);
  NSString* host = field[@"host"];
  NSString* kind = field[@"kind"];
  if ([kind isEqualToString:@"user"] && [field[@"value"] length]) _firstStep[host] = field[@"value"];
  _listTab = tab;
  _listFrame = frame;
  _listHost = host;
  _field = field;
  _fieldOnScreen = [self screenRectOf:field tab:tab];
  if (!TsubasaPasswordHelper.shared.unavailable || self.passkeysHere.count) [self showKey];
  if ([kind isEqualToString:@"new"]) {
    [self offerStrongPassword];
    return;
  }
  TsubasaPasswordHelper* helper = TsubasaPasswordHelper.shared;
  helper.window = [self windowOf:tab];
  helper.anchor = _fieldOnScreen;
  if (helper.unavailable) {
    [self showPasskeysAlone];
    return;
  }
  if (!helper.paired) {
    // The first login field of a launch pairs at once (the code panel comes under it); after a
    // "Not Now", the list offers it instead.
    if (helper.declined) {
      NSArray* passkeys = self.passkeysHere.count ? [self passkeyRows] : @[];
      [self showRows:[[passkeys arrayByAddingObject:[self pairRow]] arrayByAddingObjectsFromArray:[self otherDeviceRow]]];
    } else {
      [self hideList];
      [helper pair];
    }
    return;
  }
  if ([kind isEqualToString:@"code"]) {
    [helper codes:field[@"url"] ?: host];
    return;
  }
  NSDictionary* known = _logins[host];
  const CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
  if (known && now - [known[@"at"] doubleValue] < 30) {
    [self showLogins:known[@"logins"] host:host];
  } else if (now - [_asking[host] doubleValue] > 2) {
    _asking[host] = @(now);
    [helper logins:host];
  }
  if (_asking[host] && self.passkeysHere.count) {
    // The Passwords app is slow to answer, or doesn't: the passkeys come by themselves.
    __weak TsubasaLoginAssist* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      TsubasaLoginAssist* me = weak;
      if (me && me->_asking[host] && [host isEqualToString:me->_listHost] && !me->_list.visible) [me showPasskeysAlone];
    });
  }
}

// --- Passkeys ---

// A page waits for a passkey in its field, and has these (the browser's word, each time the field
// gets the keyboard). NO: no list of Tsubasa's there, so the browser shows its own menu.
- (BOOL)passkeys:(NSArray<NSDictionary*>*)passkeys tab:(TsubasaTab)tab use:(BOOL (^)(NSInteger index))use {
  if (!self.on || tab != [self focusedPageTab]) return NO;
  _passkeys = [passkeys copy];
  _passkeyTab = tab;
  _usePasskey = [use copy];
  // The list may be up already, without them.
  if (_list.visible && _asked) _askedNext = YES;
  [self lookSoon];
  return YES;
}

// Those for the field in hand, if its page still waits for one.
- (NSArray<NSDictionary*>*)passkeysHere {
  if (!_usePasskey || _passkeyTab != _listTab || ![_field[@"passkey"] boolValue]) return @[];
  return _usePasskey(-1) ? _passkeys : @[];
}

- (NSString*)typedName {
  return [_field[@"kind"] isEqualToString:@"user"] ? [_field[@"value"] lowercaseString] ?: @"" : @"";
}

- (NSArray<NSDictionary*>*)passkeyRows {
  NSMutableArray* rows = [NSMutableArray array];
  __weak TsubasaLoginAssist* weak = self;
  NSString* typed = [self typedName];
  [self.passkeysHere enumerateObjectsUsingBlock:^(NSDictionary* p, NSUInteger i, BOOL*) {
    NSString* user = p[@"title"] ?: @"";
    if ([p[@"kind"] intValue] != 0 || (typed.length && ![user.lowercaseString hasPrefix:typed])) return;
    NSString* last = [@"passkey " stringByAppendingString:user];
    [rows addObject:@{
      @"title" : user.length ? user : @"Passkey",
      @"subtitle" : PasskeyDetail(p[@"detail"]),
      @"symbol" : @"person.badge.key.fill",
      @"auth" : @YES,
      @"last" : last,
      @"pick" : ^{
        [weak usePasskey:static_cast<NSInteger>(i) last:last];
      }
    }];
  }];
  return rows;
}

// The last row for a passkey on a phone or a security key (none: @[]).
- (NSArray<NSDictionary*>*)otherDeviceRow {
  __weak TsubasaLoginAssist* weak = self;
  NSArray<NSDictionary*>* here = self.passkeysHere;
  for (NSUInteger i = 0; i < here.count; ++i) {
    if ([here[i][@"kind"] intValue] != 1) continue;
    return @[ @{
      @"title" : @"Passkey from Another Device…",
      @"footer" : @YES,
      @"pick" : ^{
        [weak usePasskey:static_cast<NSInteger>(i) last:nil];
      }
    } ];
  }
  return @[];
}

// With no word from the Passwords app.
- (void)showPasskeysAlone {
  NSArray* rows = [self passkeyRows];
  const BOOL any = rows.count > 0;
  rows = [rows arrayByAddingObjectsFromArray:[self otherDeviceRow]];
  if (!any && !(rows.count && _asked)) {
    [self hideList];
    return;
  }
  [self showRows:rows];
  if (any) [_list moveSelection:1];
}

- (void)usePasskey:(NSInteger)index last:(NSString*)last {
  [self hideList];
  if (last) [self usedLast:last];
  _quietUntil = CFAbsoluteTimeGetCurrent() + 1.0;
  if (_usePasskey) _usePasskey(index);
}

// What was picked on this site, first in its list the next time.
- (void)usedLast:(NSString*)what {
  if (!_listHost.length) return;
  NSMutableDictionary* last = [LastUsed() mutableCopy];
  last[_listHost] = what;
  if (last.count > 500) [last removeObjectForKey:last.allKeys.firstObject];
  SetLastUsed(last);
}

- (NSDictionary*)pairRow {
  __weak TsubasaLoginAssist* weak = self;
  return @{
    @"title" : @"Use Your Passwords",
    @"subtitle" : @"Connect to the Passwords app",
    @"symbol" : @"key.fill",
    @"pick" : ^{
      TsubasaLoginAssist* me = weak;
      [me hideList];
      TsubasaPasswordHelper* h = TsubasaPasswordHelper.shared;
      if (me) h.anchor = me->_fieldOnScreen;
      [h pair];
    }
  };
}

// The page's own icon (its favicon), for the list's rows.
- (NSImage*)siteIcon {
  TsubasaWindowController* c = _controller;
  return _listTab && [c respondsToSelector:@selector(faviconForTab:)] ? [c faviconForTab:_listTab] : nil;
}

- (void)showLogins:(NSArray<NSDictionary*>*)logins host:(NSString*)host {
  if (![host isEqualToString:_listHost]) return;
  // Passkeys first, as Safari has them.
  NSMutableArray* rows = [[self passkeyRows] mutableCopy];
  __weak TsubasaLoginAssist* weak = self;
  NSString* typed = [self typedName];
  const BOOL auth = [_logins[host][@"auth"] boolValue];
  for (NSDictionary* l in logins) {
    NSString* user = l[@"user"];
    if (typed.length && ![[user lowercaseString] hasPrefix:typed]) continue;
    NSString* site = l[@"site"];
    [rows addObject:@{
      @"title" : user.length ? user : @"No username",
      @"subtitle" : [l[@"title"] length] ? l[@"title"] : site,
      @"image" : [self siteIcon] ?: NSNull.null,
      @"auth" : @(auth),
      @"last" : user ?: @"",
      @"pick" : ^{
        [weak fill:user site:site];
      }
    }];
  }
  // The one used last on this site first (already chosen: ↩ fills it).
  NSString* last = LastUsed()[host];
  if (last) {
    [rows sortWithOptions:NSSortStable
          usingComparator:^NSComparisonResult(NSDictionary* a, NSDictionary* b) {
            const BOOL la = [a[@"last"] isEqualToString:last], lb = [b[@"last"] isEqualToString:last];
            return la == lb ? NSOrderedSame : (la ? NSOrderedAscending : NSOrderedDescending);
          }];
  }
  const NSUInteger logins_ = rows.count;
  if (!rows.count) {
    // Nothing saved here: said only when the person went to the field (not as a page loads, nor
    // when what they typed matches none).
    if (typed.length || !_asked) {
      [self hideList];
      return;
    }
    [rows addObject:@{
      @"title" : @"No passwords saved for this site",
      @"subtitle" : @"Add one in Passwords",
      @"symbol" : @"plus",
      @"pick" : ^{
        [weak hideList];
        [TsubasaPasswordHelper.shared openPasswords:host newPassword:YES];
      }
    }];
  }
  [rows addObjectsFromArray:[self otherDeviceRow]];
  [rows addObject:@{
    @"title" : @"Open Passwords…",
    @"hint" : logins_ ? @"↑↓ to choose  ↩ to fill" : @"",
    @"footer" : @YES,
    @"pick" : ^{
      [weak hideList];
      [TsubasaPasswordHelper.shared openPasswords:host newPassword:NO];
    }
  }];
  [self showRows:rows];
  if (logins_) [_list moveSelection:1];
}

- (void)showCodes:(NSArray<NSDictionary*>*)codes auth:(BOOL)auth {
  if (![_field[@"kind"] isEqualToString:@"code"]) return;
  NSMutableArray* rows = [NSMutableArray array];
  __weak TsubasaLoginAssist* weak = self;
  for (NSDictionary* c in codes) {
    NSString* code = c[@"code"];
    NSString* source = c[@"source"];
    NSString* user = c[@"user"];
    const BOOL own = [source isEqualToString:@"totp"];  // Passwords' own
    NSString* from = own ? ([c[@"domain"] length] ? [NSString stringWithFormat:@"Verification code · %@", c[@"domain"]] : @"Verification code")
                         : ([source isEqualToString:@"mail"] ? @"From Mail" : @"From Messages");
    if (code.length && user.length) from = [from stringByAppendingFormat:@" · %@", user];
    [rows addObject:@{
      @"title" : code.length ? code : (user.length ? user : @"Verification code"),
      @"subtitle" : from,
      @"mono" : @(code.length > 0),
      @"auth" : @(own && auth),
      @"symbol" : own ? @"key.fill" : ([source isEqualToString:@"mail"] ? @"envelope.fill" : @"message.fill"),
      @"pick" : ^{
        TsubasaLoginAssist* me = weak;
        if (!me) return;
        [me hideList];
        me->_quietUntil = CFAbsoluteTimeGetCurrent() + 1.0;
        if (own) {
          // It changes every half a minute, and may not have come: Passwords says what it is now.
          me->_codeWanted = @{@"tab" : @(me->_listTab), @"frame" : @(me->_listFrame), @"host" : me->_listHost ?: @"", @"user" : user ?: @"", @"domain" : c[@"domain"] ?: @"", @"code" : code ?: @""};
          [TsubasaPasswordHelper.shared currentCode:me->_field[@"url"] ?: me->_listHost user:user ?: @""];
          return;
        }
        [me run:FillCodeScript(code)
              tab:me->_listTab
            frame:me->_listFrame
             done:^(id) {
             }];
      }
    }];
  }
  if (rows.count) {
    [self showRows:rows];
    [_list moveSelection:1];
  } else {
    [self hideList];
  }
}

// The code that was picked, as it is now (else as it was listed, if it was): filled if its field is
// still the one in hand.
- (void)fillCode:(NSArray<NSDictionary*>*)codes {
  NSDictionary* want = _codeWanted;
  _codeWanted = nil;
  if (!want || ![_field[@"kind"] isEqualToString:@"code"] || _listTab != [want[@"tab"] unsignedLongLongValue] ||
      _listFrame != [want[@"frame"] integerValue] || ![_listHost isEqualToString:want[@"host"]]) {
    return;
  }
  NSString* code = want[@"code"];
  for (NSDictionary* c in codes) {
    if (![c[@"code"] length] || ![c[@"user"] isEqual:want[@"user"]] || ![c[@"domain"] isEqual:want[@"domain"]]) continue;
    code = c[@"code"];
    break;
  }
  if (!code.length) return;
  [self hideList];
  _quietUntil = CFAbsoluteTimeGetCurrent() + 1.0;
  [self run:FillCodeScript(code)
        tab:_listTab
      frame:_listFrame
       done:^(id) {
       }];
}

// A new-password field: a strong password, saved to Passwords once the form goes.
- (void)offerStrongPassword {
  NSString* password = StrongPassword();
  NSString* host = _listHost;
  __weak TsubasaLoginAssist* weak = self;
  [self showRows:@[ @{
    @"title" : @"Use Strong Password",
    @"subtitle" : password,
    @"monoSub" : @YES,
    @"symbol" : @"key.viewfinder",
    @"pick" : ^{
      TsubasaLoginAssist* me = weak;
      if (!me) return;
      [me hideList];
      me->_made[host] = password;
      me->_quietUntil = CFAbsoluteTimeGetCurrent() + 1.0;
      [me run:FillNewScript(password)
            tab:me->_listTab
          frame:me->_listFrame
           done:^(id) {
           }];
    }
  } ]];
}

// The list under the field (above it if there's no room below).
- (void)showRows:(NSArray*)rows {
  NSWindow* window = [self windowOf:_listTab];
  if (!window || NSIsEmptyRect(_fieldOnScreen)) return;
  if (!_list) _list = [[TsubasaLoginList alloc] init];
  [_list setRows:rows width:std::max<CGFloat>(std::min<CGFloat>(_fieldOnScreen.size.width, 380), 300) header:_listHost];
  [self placeList];
  if (_list.parentWindow != window) {
    [_list.parentWindow removeChildWindow:_list];
    [window addChildWindow:_list ordered:NSWindowAbove];
  }
  [_list orderFront:nil];
}

- (void)placeList {
  const NSRect field = _fieldOnScreen;
  const NSSize size = _list.frame.size;
  NSPoint origin = NSMakePoint(NSMinX(field), NSMinY(field) - 4 - size.height);
  const NSRect visible = [self windowOf:_listTab].screen.visibleFrame;
  if (origin.y < NSMinY(visible)) origin.y = NSMaxY(field) + 4;
  origin.x = std::min(origin.x, NSMaxX(visible) - size.width);
  [_list setFrameOrigin:origin];
}

- (void)hideList {
  if (!_list.visible) return;
  [_list.parentWindow removeChildWindow:_list];
  [_list orderOut:nil];
}

// The key at the field's right end, left of anything else there (another password manager's
// button, the site's own eye).
- (void)showKey {
  NSWindow* window = [self windowOf:_listTab];
  NSView* page = [self pageOf:_listTab];
  if (!window || !page || NSIsEmptyRect(_fieldOnScreen)) return;
  const CGFloat backing = window.backingScaleFactor ?: 2;
  const CGFloat zoom = [_field[@"dpr"] doubleValue] > 0 ? [_field[@"dpr"] doubleValue] / backing : 1;
  const NSRect f = _fieldOnScreen;
  const CGFloat size = std::min<CGFloat>(22, f.size.height - 4);
  const CGFloat reserve = [_field[@"reserve"] doubleValue] * zoom;
  const CGFloat x = NSMaxX(f) - reserve - 5 - size;
  // No room (a narrow field, or one full of other things): no key.
  if (size < 14 || x < NSMinX(f) + f.size.width * 0.45) {
    [self hideKey];
    return;
  }
  if (!_key) {
    _key = [[TsubasaKeyButton alloc] init];
    __weak TsubasaLoginAssist* weak = self;
    _key.press = ^{
      TsubasaLoginAssist* me = weak;
      if (!me) return;
      if (me->_list.visible) {
        [me hideList];
        return;
      }
      me->_quietUntil = 0;
      me->_askedNext = YES;
      if (me->_field) {
        me->_asked = YES;
        [me described:me->_field tab:me->_listTab frame:me->_listFrame];
      }
    };
  }
  [_key setFrame:NSMakeRect(round(x), round(NSMidY(f) - size / 2), size, size) display:NO];
  [_key.contentView setFrame:NSMakeRect(0, 0, size, size)];
  if (_key.parentWindow != window) {
    [_key.parentWindow removeChildWindow:_key];
    [window addChildWindow:_key ordered:NSWindowAbove];
  }
  [_key orderFront:nil];
  // The page moving (the strip, another page focused) takes it away.
  _keyPage = [page convertRect:page.bounds toView:nil];
  [_keyWatch invalidate];
  __weak TsubasaLoginAssist* weak = self;
  _keyWatch = [NSTimer scheduledTimerWithTimeInterval:0.3
                                              repeats:YES
                                                block:^(NSTimer* t) {
                                                  TsubasaLoginAssist* me = weak;
                                                  if (!me) {
                                                    [t invalidate];
                                                    return;
                                                  }
                                                  NSView* p = [me pageOf:me->_listTab];
                                                  if ([me focusedPageTab] != me->_listTab || !p ||
                                                      !NSEqualRects([p convertRect:p.bounds toView:nil], me->_keyPage)) {
                                                    [me hideKey];
                                                    [me hideList];
                                                    return;
                                                  }
                                                  [me follow];
                                                }];
}

- (void)hideKey {
  [_keyWatch invalidate];
  _keyWatch = nil;
  _following = NO;
  if (!_key.visible) return;
  [_key.parentWindow removeChildWindow:_key];
  [_key orderOut:nil];
}

- (void)fill:(NSString*)user site:(NSString*)site {
  [self hideList];
  [self usedLast:user ?: @""];
  _fillTab = _listTab;
  _fillFrame = _listFrame;
  _fillHost = _listHost;
  [TsubasaPasswordHelper.shared password:site user:user];
}

// ⌘T › Fill Password: the page's sign-in field gets the keyboard, and the list.
- (void)fillPassword {
  const TsubasaTab tab = self.frontTab;
  NSView* page = [self pageOf:tab];
  if (!page) {
    NSBeep();
    return;
  }
  [page.window makeFirstResponder:page];
  if (TsubasaPasswordHelper.shared.declined) [TsubasaPasswordHelper.shared pair];
  __weak TsubasaLoginAssist* weak = self;
  [self run:kTsubasaFocusPasswordField
        tab:tab
      frame:-1
       done:^(id found) {
         TsubasaLoginAssist* me = weak;
         if (![found boolValue]) {
           NSBeep();
           return;
         }
         me->_quietUntil = 0;
         me->_askedNext = YES;
         [me lookSoon];
       }];
}

// --- Saving ---

- (void)captureIn:(TsubasaTab)tab frame:(NSInteger)frame {
  __weak TsubasaLoginAssist* weak = self;
  [self run:CaptureScript()
        tab:tab
      frame:frame
       done:^(NSDictionary* r) {
         TsubasaLoginAssist* me = weak;
         if (!me || ![r isKindOfClass:NSDictionary.class]) return;
         NSString* host = r[@"host"];
         if (![r[@"pass"] length]) {
           if ([r[@"user"] length]) me->_firstStep[host] = r[@"user"];
           return;
         }
         NSMutableDictionary* login = [r mutableCopy];
         if (![login[@"user"] length] && me->_firstStep[host]) login[@"user"] = me->_firstStep[host];
         login[@"at"] = @(CFAbsoluteTimeGetCurrent());
         login[@"frame"] = @(frame);
         me->_sending[@(tab)] = login;
         // A sign-in that doesn't load a new page (most apps): looked at again in a moment.
         dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
           [weak checkSent:tab];
         });
       }];
}

- (void)tab:(TsubasaTab)tab url:(NSString*)url loading:(float)loading {
  if (tab == _listTab && ![url isEqualToString:_lastURL[@(tab)]]) {
    [self hideList];
    [self hideKey];
  }
  _lastURL[@(tab)] = url;
  if (_sending[@(tab)] && loading < 0) {
    __weak TsubasaLoginAssist* weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      [weak checkSent:tab];
    });
  }
  // A page loading with a login field focused (autofocus).
  if (loading < 0 && tab == self.frontTab && self.on) [self lookSoon];
}

// Did the login go through? The password isn't on the page any more: offer to save it.
- (void)checkSent:(TsubasaTab)tab {
  NSDictionary* login = _sending[@(tab)];
  if (!login) return;
  __weak TsubasaLoginAssist* weak = self;
  [self run:StillThereScript(login[@"pass"])
        tab:tab
      frame:[login[@"frame"] integerValue]
       done:^(id still) {
         TsubasaLoginAssist* me = weak;
         if (!me || me->_sending[@(tab)] != login) return;
         if ([still boolValue]) {
           // Still on the form: gone in a while (a failed sign-in), or sent later.
           if (CFAbsoluteTimeGetCurrent() - [login[@"at"] doubleValue] > 30) [me->_sending removeObjectForKey:@(tab)];
           return;
         }
         [me->_sending removeObjectForKey:@(tab)];
         [me sent:login tab:tab];
       }];
}

- (void)sent:(NSDictionary*)login tab:(TsubasaTab)tab {
  NSString* host = login[@"host"];
  NSString* user = login[@"user"] ?: @"";
  NSString* pass = login[@"pass"];
  NSArray* never = [NSUserDefaults.standardUserDefaults arrayForKey:kNeverKey] ?: @[];
  if (!host.length || !pass.length) return;
  TsubasaPasswordHelper* helper = TsubasaPasswordHelper.shared;
  if (helper.unavailable) return;
  // A strong password Tsubasa made: saved at once, as Safari does.
  if ([_made[host] isEqualToString:pass]) {
    [_made removeObjectForKey:host];
    helper.window = [self windowOf:tab];
    [helper save:host user:user password:pass];
    [self showNote:@"Saved to Passwords" tab:tab];
    return;
  }
  if ([never containsObject:host] || [_logins[host][@"never"] boolValue]) return;
  if ([_filled[host] isEqualToString:[NSString stringWithFormat:@"%@\n%@", user, pass]]) return;
  // One click: the Passwords helper asks the person itself (save or update, not now, never for
  // this site), as it does for Apple's own extension, which never asks first. Tsubasa asking too
  // made two.
  helper.window = [self windowOf:tab];
  helper.anchor = NSZeroRect;
  if (!helper.paired) [helper pair];
  [helper save:host user:user password:pass];
}

- (NSVisualEffectView*)promptGlass:(NSSize)size {
  NSVisualEffectView* glass = [[NSVisualEffectView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
  glass.material = NSVisualEffectMaterialPopover;
  glass.state = NSVisualEffectStateActive;
  glass.wantsLayer = YES;
  glass.layer.cornerRadius = 16;
  glass.layer.masksToBounds = YES;
  return glass;
}

- (void)placePrompt:(TsubasaSavePrompt*)p tab:(TsubasaTab)tab {
  NSView* page = [self pageOf:tab];
  NSWindow* window = [self windowOf:tab];
  const NSSize size = p.frame.size;
  // Top centre of the page (of the window, if the page isn't on screen).
  NSRect area = page && page.window == window ? [window convertRectToScreen:[page convertRect:page.bounds toView:nil]]
                                              : [window convertRectToScreen:window.contentView.bounds];
  [p setFrameOrigin:NSMakePoint(NSMidX(area) - size.width / 2, NSMaxY(area) - size.height - 14)];
  [window addChildWindow:p ordered:NSWindowAbove];
  [p orderFront:nil];
}

- (TsubasaSavePrompt*)newPrompt:(NSSize)size {
  TsubasaSavePrompt* p = [[TsubasaSavePrompt alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
                                                              styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                                backing:NSBackingStoreBuffered
                                                                  defer:YES];
  p.opaque = NO;
  p.backgroundColor = NSColor.clearColor;
  p.hasShadow = YES;
  p.level = NSFloatingWindowLevel;
  return p;
}

// A word over the page that goes by itself ("Saved to Passwords").
- (void)showNote:(NSString*)text tab:(TsubasaTab)tab {
  if (!_controller.window) return;
  [self hidePrompt];
  NSTextField* label = [NSTextField labelWithString:text];
  label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
  [label sizeToFit];
  const CGFloat W = label.frame.size.width + 64, H = 40;
  TsubasaSavePrompt* p = [self newPrompt:NSMakeSize(W, H)];
  NSVisualEffectView* glass = [self promptGlass:NSMakeSize(W, H)];
  glass.layer.cornerRadius = H / 2;
  NSImageView* icon = [NSImageView imageViewWithImage:PasswordsAppIcon()];
  icon.imageScaling = NSImageScaleProportionallyUpOrDown;
  icon.frame = NSMakeRect(12, 9, 22, 22);
  [glass addSubview:icon];
  [label setFrameOrigin:NSMakePoint(42, (H - label.frame.size.height) / 2)];
  [glass addSubview:label];
  p.contentView = glass;
  [self placePrompt:p tab:tab];
  _prompt = p;
  __weak TsubasaLoginAssist* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaLoginAssist* me = weak;
    if (me && me->_prompt == p) [me hidePrompt];
  });
}

- (void)hidePrompt {
  if (!_prompt) return;
  [_prompt.parentWindow removeChildWindow:_prompt];
  [_prompt orderOut:nil];
  _prompt = nil;
}

- (void)tabClosed:(TsubasaTab)tab {
  [_sending removeObjectForKey:@(tab)];
  [_watching removeObjectForKey:@(tab)];
  [_lastURL removeObjectForKey:@(tab)];
  if (tab == _passkeyTab) {
    _passkeyTab = 0;
    _passkeys = nil;
    _usePasskey = nil;
  }
  if (tab == _listTab) {
    [self hideList];
    [self hideKey];
  }
}

// --- The helper's answers ---

- (void)passwordEvent:(NSDictionary*)e {
  NSString* kind = e[@"kind"];
  if ([kind isEqualToString:@"logins"]) {
    NSString* host = e[@"host"];
    if (!host.length) return;
    [_asking removeObjectForKey:host];
    _logins[host] = @{@"logins" : e[@"logins"] ?: @[], @"never" : e[@"never"] ?: @NO, @"auth" : e[@"auth"] ?: @NO, @"at" : @(CFAbsoluteTimeGetCurrent())};
    if ([host isEqualToString:_listHost] && _listTab == [self focusedPageTab]) [self showLogins:e[@"logins"] host:host];
  } else if ([kind isEqualToString:@"codes"]) {
    if (_listTab == [self focusedPageTab]) [self showCodes:e[@"codes"] auth:[e[@"auth"] boolValue]];
  } else if ([kind isEqualToString:@"current-code"]) {
    [self fillCode:e[@"codes"]];
  } else if ([kind isEqualToString:@"failed"] && [e[@"cmd"] intValue] == 17) {
    [self fillCode:@[]];
  } else if ([kind isEqualToString:@"paired"]) {
    // Paired from a login field: the list comes for it now.
    if (_listTab && _field) {
      NSView* page = [self pageOf:_listTab];
      [page.window makeFirstResponder:page];
      if (_listTab == [self focusedPageTab]) [self described:_field tab:_listTab frame:_listFrame];
    }
  } else if ([kind isEqualToString:@"password"] && _fillTab) {
    const TsubasaTab tab = _fillTab;
    const NSInteger frame = _fillFrame;
    NSString* user = e[@"user"] ?: @"";
    NSString* pass = e[@"password"] ?: @"";
    _fillTab = 0;
    if (!pass.length || [pass isEqualToString:@"Not Included"]) return;
    if (_fillHost) _filled[_fillHost] = [NSString stringWithFormat:@"%@\n%@", user, pass];
    _quietUntil = CFAbsoluteTimeGetCurrent() + 1.0;
    [self run:FillScript(user, pass)
          tab:tab
        frame:frame
         done:^(id) {
         }];
  } else if ([kind isEqualToString:@"saved"]) {
    [_logins removeObjectForKey:e[@"host"] ?: @""];
  } else if ([kind isEqualToString:@"gone"] || [kind isEqualToString:@"unavailable"]) {
    [self hideList];
    if (_listTab && _listTab == [self focusedPageTab] && self.passkeysHere.count) {
      [self showPasskeysAlone];
    } else {
      [self hideKey];
    }
  } else if ([kind isEqualToString:@"pin-cancelled"]) {
    // "Not Now" to the code: the page's passkeys don't need it.
    if (_listTab && _listTab == [self focusedPageTab] && self.passkeysHere.count) [self described:_field tab:_listTab frame:_listFrame];
  }
}

- (BOOL)listShown {
  return _list.visible;
}

// For tests: where the field, the list and the key are, in the page's points from its top left, and
// what the list says.
- (NSString*)test {
  NSView* page = [self pageOf:_listTab];
  if (!page.window) return @"nothing";
  const NSRect in = [page.window convertRectToScreen:[page convertRect:page.bounds toView:nil]];
  auto at = ^NSString*(NSRect r) {
    return [NSString stringWithFormat:@"%.0f %.0f %.0f %.0f", NSMinX(r) - NSMinX(in), NSMaxY(in) - NSMaxY(r), r.size.width, r.size.height];
  };
  return [NSString stringWithFormat:@"field %@; key %@; list %@; %@", at(_fieldOnScreen), _key.visible ? at(_key.frame) : @"no",
                                    _list.visible ? at(_list.frame) : @"no", _list.visible ? _list.said : @""];
}

@end

// --- For the window controller ---

BOOL TsubasaMacAutoFillAvailable(void) {
  return HelperPath() != nil;
}

BOOL TsubasaMacAutoFillOn(void) {
  NSUserDefaults* d = NSUserDefaults.standardUserDefaults;
  return [d objectForKey:kOnKey] ? [d boolForKey:kOnKey] : YES;
}

BOOL TsubasaMacAutoFillOnThisLaunch(void) {
  return TsubasaMacAutoFillOn() && TsubasaMacAutoFillAvailable();
}

void TsubasaSetMacAutoFillOn(BOOL on) {
  [NSUserDefaults.standardUserDefaults setBool:on forKey:kOnKey];
}

NSString* _Nullable TsubasaPasswordsUnavailable(void) {
  return TsubasaPasswordHelper.shared.unavailable;
}

id TsubasaMakeLoginAssist(TsubasaWindowController* controller) {
  // An earlier build turned on AppKit's own AutoFill for Chromium apps: Tsubasa's list replaces it.
  [NSUserDefaults.standardUserDefaults removeObjectForKey:@"_NSAutoFillIsChromiumBasedApp"];
  return [[TsubasaLoginAssist alloc] initWithController:controller];
}

void TsubasaLoginAssistTab(id assist, TsubasaTab tab, NSString* url, float loading) {
  [(TsubasaLoginAssist*)assist tab:tab url:url loading:loading];
}

void TsubasaLoginAssistTabClosed(id assist, TsubasaTab tab) {
  [(TsubasaLoginAssist*)assist tabClosed:tab];
}

void TsubasaLoginAssistFill(id assist) {
  [(TsubasaLoginAssist*)assist fillPassword];
}

BOOL TsubasaLoginAssistPasskeys(id assist, NSArray<NSDictionary*>* passkeys, TsubasaTab tab, BOOL (^use)(NSInteger index)) {
  return [(TsubasaLoginAssist*)assist passkeys:passkeys tab:tab use:use];
}

BOOL TsubasaLoginAssistListShown(id assist) {
  return [(TsubasaLoginAssist*)assist listShown];
}

NSString* TsubasaLoginAssistTest(id assist) {
  return [(TsubasaLoginAssist*)assist test];
}

// Focuses the visible password field nearest the top of the page (a sign-in form's), else its
// username field: YES if there was one.
NSString* const kTsubasaFocusPasswordField = @R"JS((() => {
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    if (r.width < 4 || r.height < 4 || el.disabled || el.readOnly) return false;
    const s = getComputedStyle(el);
    return s.visibility !== 'hidden' && s.display !== 'none';
  };
  let fields = [...document.querySelectorAll('input[type=password]')].filter(visible);
  if (!fields.length) fields = [...document.querySelectorAll('input[autocomplete~=username], input[type=email]')].filter(visible);
  if (!fields.length) return false;
  fields.sort((a, b) => a.getBoundingClientRect().top - b.getBoundingClientRect().top);
  const f = fields.find((el) => el.getAttribute('autocomplete') !== 'new-password') || fields[0];
  f.scrollIntoView({ block: 'center', inline: 'nearest' });
  f.focus();
  return document.activeElement === f;
})())JS";

