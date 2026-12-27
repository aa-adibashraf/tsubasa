// Agents in Tsubasa: a person's installed agent (Claude Code, Antigravity, Codex…) drives Tsubasa
// through the `tsubasa` command (crates/tsubasa-cli), which talks to this over a Unix socket in
// the profile (owner-only). Nothing runs between commands: the work is page scripts in Chrome's
// internal isolated world (snapshots, refs, diffs) and real input into the page (the browser's
// tsubasaAgentInput:). See docs/handoff-agents.md.
//
// The protocol: one JSON object a line each way. A request {"id": n, "cmd": "...", "args": [...],
// "tab": "t1"}; a reply {"id": n, "ok": true, "out": "text"} or {"id": n, "ok": false, "error":
// "text"}. Replies are plain text meant to be read by a model: as short as they can be.

#import <AppKit/AppKit.h>

#include <libproc.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include <vector>

#include "tsubasa_core.h"
#include "tsubasa_flights.h"
#include "tsubasa_views.h"
#include "tsubasa_window.h"

namespace {

// The page side, installed once per document in Tsubasa's isolated world (`window.__tsA`): refs
// for elements (kept as long as the document), a compact snapshot (interactive elements and
// headings, one line each), what changed since the last one, where an element is, and settling.
NSString* const kLib = @R"JS((() => {
  const S = { ids: new WeakMap(), els: new Map(), next: 1, last: null, changed: performance.now() };
  new MutationObserver(() => { S.changed = performance.now(); })
    .observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
  const PICK = 'a[href],button,input:not([type=hidden]),textarea,select,summary,[role=button],[role=link],' +
    '[role=checkbox],[role=radio],[role=tab],[role=menuitem],[role=menuitemcheckbox],[role=menuitemradio],' +
    '[role=option],[role=switch],[role=combobox],[role=textbox],[role=searchbox],[role=slider],' +
    '[role=spinbutton],[role=treeitem],[contenteditable=""],[contenteditable=true]';
  const clean = (s, n = 60) => {
    s = (s || '').replace(/\s+/g, ' ').trim();
    return s.length > n ? s.slice(0, n - 1) + '…' : s;
  };
  const shown = el => {
    const r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) return false;
    const cs = getComputedStyle(el);
    if (cs.visibility === 'hidden' || +cs.opacity === 0) return false;
    return !el.closest('[aria-hidden="true"],[inert]');
  };
  const name = el => {
    const a = el.getAttribute('aria-label');
    if (a) return clean(a);
    const by = el.getAttribute('aria-labelledby');
    if (by) {
      const t = by.split(/\s+/).map(i => document.getElementById(i)?.innerText || '').join(' ');
      if (t.trim()) return clean(t);
    }
    if (el.labels && el.labels.length) {
      // The label's own words, not the control's inside it (a select's options).
      const c = el.labels[0].cloneNode(true);
      c.querySelectorAll('select,input,textarea,button').forEach(x => x.remove());
      const t = clean(c.textContent);
      if (t) return t;
    }
    const t = el.innerText;
    if (t && t.trim()) return clean(t);
    const inner = el.querySelector?.('img[alt],[title],svg title,[aria-label]');
    const n = clean(el.getAttribute('title') || el.getAttribute('placeholder') || el.getAttribute('alt') ||
      (inner && (inner.getAttribute('alt') || inner.getAttribute('title') || inner.getAttribute('aria-label') || inner.textContent)) ||
      (el.tagName === 'INPUT' ? '' : el.value) || el.getAttribute('name') || '');
    if (n) return n;
    // A link with nothing to read (an image without alt): where it goes.
    if (el.tagName === 'A') { try { const u = new URL(el.href); return clean((u.host === location.host ? '' : u.host) + u.pathname, 30) || '/'; } catch (e) {} }
    return '';
  };
  const kind = el => {
    const role = el.getAttribute('role');
    if (role) return role;
    const tag = el.tagName.toLowerCase();
    if (tag === 'a') return 'a';
    if (tag === 'input') {
      const t = (el.type || 'text').toLowerCase();
      if (t === 'submit' || t === 'button' || t === 'reset') return 'button';
      return t === 'text' ? 'input' : 'input:' + t;
    }
    if (el.isContentEditable) return 'editable';
    return tag;
  };
  const ref = el => {
    let id = S.ids.get(el);
    if (!id) { id = 'e' + S.next++; S.ids.set(el, id); }
    S.els.set(id, new WeakRef(el));
    return id;
  };
  let prefix = '';
  const line = el => {
    const k = kind(el);
    let s = prefix + ref(el) + (k === 'a' ? '' : ' ' + k);
    const n = name(el);
    if (n) s += ' ' + n;
    const tag = el.tagName, type = (el.type || '').toLowerCase();
    if ((tag === 'INPUT' && !['checkbox', 'radio', 'submit', 'button', 'reset'].includes(type)) || tag === 'TEXTAREA') {
      if (el.value) s += ' =' + clean(type === 'password' ? '••••' : el.value, 40);
    }
    if (tag === 'SELECT') s += ' =' + clean(el.selectedOptions[0]?.text || '', 30);
    if (el.checked || el.getAttribute('aria-checked') === 'true' || el.getAttribute('aria-selected') === 'true') s += ' [x]';
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') s += ' [off]';
    if (el.getAttribute('aria-expanded') === 'true') s += ' [open]';
    return s;
  };
  const lines = all => {
    const out = [];
    for (const el of document.querySelectorAll(PICK + (all ? ',h1,h2,h3' : ',h1,h2'))) {
      if (el.tagName === 'A' && !el.getAttribute('role') && !el.href) continue;
      if (!shown(el)) continue;
      if (/^H[1-3]$/.test(el.tagName)) {
        const t = clean(el.innerText, 80);
        if (t) out.push('# ' + t);
        continue;
      }
      // Once: a link inside a button (or the reverse) is one thing to click.
      if (el.parentElement && el.parentElement.closest(PICK)) continue;
      out.push(line(el));
    }
    return out;
  };
  const head = () => {
    const h = document.documentElement.scrollHeight, v = innerHeight;
    const at = h > v ? ' · ' + Math.round(100 * scrollY / Math.max(1, h - v)) + '% of ' + Math.round(h / v * 10) / 10 + ' screens' : '';
    return clean(document.title, 80) + ' · ' + location.href.replace(/^https?:\/\//, '') + at;
  };
  const MAX = 400;
  return {
    // In a frame (`pre` "f2"): just its lines, refs prefixed, none when there's nothing to use.
    frame(pre) {
      prefix = pre;
      const l = lines(false);
      prefix = '';
      S.last = l.map(x => x.startsWith(pre) ? x.slice(pre.length) : x);
      return l.slice(0, 60).join('\n');
    },
    // Where this frame sits in the page (CSS px), when it may look (same origin all the way up).
    offset() {
      let x = 0, y = 0, w = window;
      try {
        while (w !== w.top) {
          const fe = w.frameElement;
          if (!fe) return null;
          const r = fe.getBoundingClientRect();
          x += r.left + fe.clientLeft; y += r.top + fe.clientTop;
          w = w.parent;
        }
      } catch (e) { return null; }
      return { x, y };
    },
    // The page's own iframe for an address (by host), when the frame can't say where it is.
    frameBox(host) {
      for (const f of document.querySelectorAll('iframe,frame')) {
        try { if (new URL(f.src, location.href).host === host) { const r = f.getBoundingClientRect(); return { x: r.left + f.clientLeft, y: r.top + f.clientTop }; } } catch (e) {}
      }
      return null;
    },
    snapshot(all) {
      const l = lines(all);
      S.last = l;
      const more = l.length > MAX ? '\n… ' + (l.length - MAX) + ' more (scroll, or snapshot -a)' : '';
      return head() + '\n' + l.slice(0, MAX).join('\n') + more;
    },
    diff() {
      const now = lines(false);
      if (!S.last) { S.last = now; return head() + '\n' + now.slice(0, MAX).join('\n'); }
      const before = new Set(S.last), after = new Set(now);
      const gone = S.last.filter(x => !after.has(x)), added = now.filter(x => !before.has(x));
      S.last = now;
      if (!gone.length && !added.length) return 'no visible change';
      if (gone.length + added.length > 80) return 'page changed (' + added.length + ' new, ' + gone.length + ' gone): snapshot to see it';
      return added.map(x => '+ ' + x).concat(gone.map(x => '- ' + x)).join('\n');
    },
    find(id) {
      const el = S.els.get(id)?.deref();
      if (!el || !el.isConnected) return { error: id + ' is gone (snapshot again)' };
      const r0 = el.getBoundingClientRect();
      if (r0.top < 0 || r0.bottom > innerHeight || r0.left < 0 || r0.right > innerWidth) {
        el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
      }
      const r = el.getBoundingClientRect();
      const x = r.left + Math.min(r.width / 2, 40), y = r.top + r.height / 2;
      const top = document.elementFromPoint(x, y);
      const covered = top && top !== el && !el.contains(top) && !top.contains(el);
      return { x, y, dpr: devicePixelRatio, covered: covered ? kind(top) + ' ' + name(top) : '' };
    },
    el(id) { const e = S.els.get(id)?.deref(); return e && e.isConnected ? e : null; },
    focus(id, clear) {
      const el = S.els.get(id)?.deref();
      if (!el) return id + ' is gone';
      el.focus();
      if (clear) {
        if (typeof el.select === 'function') el.select();
        else if (el.isContentEditable) { const r = document.createRange(); r.selectNodeContents(el); const s = getSelection(); s.removeAllRanges(); s.addRange(r); }
      }
      return document.activeElement === el || el.contains(document.activeElement) ? '' : 'could not focus ' + id;
    },
    choose(id, value) {
      const el = S.els.get(id)?.deref();
      if (!el || el.tagName !== 'SELECT') return id + ' is not a select';
      const v = String(value).toLowerCase();
      const o = [...el.options].find(o => o.value.toLowerCase() === v || o.text.trim().toLowerCase() === v) ||
                [...el.options].find(o => o.text.toLowerCase().includes(v));
      if (!o) return 'no option ' + value + ' (options: ' + [...el.options].map(o => o.text.trim()).slice(0, 20).join(', ') + ')';
      el.value = o.value;
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
      return '';
    },
    text(from) {
      const t = (document.body || document.documentElement).innerText.replace(/[ \t]+/g, ' ').replace(/\n\s*\n+/g, '\n').trim();
      const start = Math.max(0, from | 0), end = Math.min(t.length, start + 6000);
      return { text: t.slice(start, end), more: end < t.length ? end : 0, total: t.length };
    },
    quiet() { return { ms: performance.now() - S.changed, ready: document.readyState }; },
  };
})())JS";

NSString* Call(NSString* expr) {
  return [NSString stringWithFormat:@"(window.__tsA || (window.__tsA = %@), %@)", kLib, expr];
}

NSString* JSONString(NSString* s) {
  NSData* d = [NSJSONSerialization dataWithJSONObject:@[ s ?: @"" ] options:0 error:nil];
  NSString* a = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
  return [a substringWithRange:NSMakeRange(1, a.length - 2)];
}

}  // namespace

// One agent connection's commands, run on the main thread.
@interface TsubasaAgent : NSObject
@property(weak) id<TsubasaViewsHost> host;
@property(copy) id<TsubasaWindowDelegate> (^delegate)(void);
@property(copy) NSWindow* (^window)(void);
- (void)run:(NSDictionary*)request reply:(void (^)(NSDictionary* reply))reply;
- (void)grant:(TsubasaTab)tab;
- (void)revoke:(TsubasaTab)tab;
- (NSString*)name:(TsubasaTab)tab;
- (TsubasaTab)adopt:(TsubasaTab)tab opener:(TsubasaTab)opener;
- (void)protocolEvent:(NSString*)method params:(NSDictionary*)params tab:(TsubasaTab)tab;
@end

@implementation TsubasaAgent {
  NSMutableDictionary<NSString*, NSNumber*>* _tabs;  // "t1" → TsubasaTab
  NSString* _last;                                    // the tab a command without one means
  int _next;
  NSString* _needs;                                   // a handoff waiting for the person
  NSString* _agentName;                               // who's driving (Claude, Codex…), from the caller's processes
  NSDictionary* _target;                              // where input goes after locate: a frame's own widget (or nil: the page's)
  NSMutableDictionary<NSNumber*, NSNumber*>* _keysTo; // tab → the frame from another site that has the keyboard
  NSMutableSet<NSNumber*>* _own;                      // pages agents opened (theirs to close)
  NSMutableSet<NSNumber*>* _granted;                  // the person's pages allowed for now (asked, or ⌘T)
  NSMutableSet<NSNumber*>* _woke;                     // the person's asleep pages woken to be read: asleep again after
  NSUInteger _wokeGeneration;                         // the latest command (the pages sleep once agents go quiet)
  NSMutableArray<NSNumber*>* _opened;                 // pages links opened since the last answer (told, then current)
  NSMutableSet<NSNumber*>* _loading;                  // pages links opened, until a command has waited for them to load
  CFTimeInterval _lastCommand;                        // when agents last did something
  TsubasaTab _lastInputTab;                           // the page agents last clicked or typed in, and when:
  CFTimeInterval _lastInputAt;                        // a new tab right after came from it (Chrome names the active tab)
  NSMutableDictionary<NSNumber*, NSDictionary*>* _dialogs;     // tab → its open JavaScript dialog
  NSMutableDictionary<NSNumber*, id>* _inflight;               // tab → its running command's answer (a dialog cuts it short)
  NSMutableDictionary<NSNumber*, id>* _chooser;                // tab → waiting for its file picker (upload)
  NSMutableDictionary<NSNumber*, id>* _downloadWait;           // tab → waiting for a download's events
  NSMutableDictionary<NSNumber*, NSNumber*>* _sizeWas;         // tab → its width before `size` (reset puts it back)
  NSMutableDictionary<NSNumber*, NSValue*>* _sizeOwn;          // tab → its viewport before `size` (CSS px)
  NSMutableSet<NSNumber*>* _sizeMobile;                        // tabs emulated as mobile since
}

- (uint32_t)pagesMode {
  TsubasaSettings st;
  tsubasa_core_settings(self.host.core, &st);
  return st.agent_pages;
}

// An agent's page: one opened (or adopted) since Tsubasa started, or any page in the Agents space
// (agents' pages from before a restart are still theirs, and the space shows in `tabs`).
- (BOOL)isOwn:(TsubasaTab)tab {
  return [_own containsObject:@(tab)] || tsubasa_core_page_in_agent_space(self.host.core, tab);
}

// Whether agents may use a page: theirs, one the person shared or allowed, or any (their setting).
- (BOOL)mayUse:(TsubasaTab)tab {
  return [self isOwn:tab] || [_granted containsObject:@(tab)] ||
         [self.host.agentSharedTabs containsObject:@(tab)] || [self pagesMode] == 2;
}

// A name for a page (t1, t2…), given the first time it's seen.
- (NSString*)name:(TsubasaTab)tab {
  NSString* n = [self nameOf:tab];
  if (n) return n;
  n = [NSString stringWithFormat:@"t%d", ++_next];
  _tabs[n] = @(tab);
  return n;
}

// Allows one of the person's pages until Tsubasa quits (⌘T asked from it, or they allowed it).
- (void)grant:(TsubasaTab)tab {
  [_granted addObject:@(tab)];
  _last = [self name:tab];
}

- (void)revoke:(TsubasaTab)tab {
  [_granted removeObject:@(tab)];
}

// What the bar shows: the agent's page, whether a command is running, whether it needs the person.
- (void)publish:(BOOL)busy {
  const TsubasaTab tab = [self tabFor:nil];
  if (!_tabs.count || !tab) {
    [self.host setAgentState:nil];
    return;
  }
  NSString* title = @"";
  for (const TsubasaPageInfo& p : [self pages]) {
    if (p.id == tab) title = p.title && *p.title ? @(p.title) : (p.domain ? @(p.domain) : @"");
  }
  NSMutableDictionary* d = [@{@"title" : title, @"busy" : @(busy), @"tab" : @(tab), @"name" : _agentName ?: @"Agent"} mutableCopy];
  if (_needs) d[@"needs"] = _needs;
  [self.host setAgentState:d];
}

- (instancetype)init {
  if ((self = [super init])) {
    _tabs = [NSMutableDictionary dictionary];
    _own = [NSMutableSet set];
    _granted = [NSMutableSet set];
    _woke = [NSMutableSet set];
    _keysTo = [NSMutableDictionary dictionary];
    _opened = [NSMutableArray array];
    _loading = [NSMutableSet set];
    _dialogs = [NSMutableDictionary dictionary];
    _inflight = [NSMutableDictionary dictionary];
    _chooser = [NSMutableDictionary dictionary];
    _downloadWait = [NSMutableDictionary dictionary];
    _sizeWas = [NSMutableDictionary dictionary];
    _sizeOwn = [NSMutableDictionary dictionary];
    _sizeMobile = [NSMutableSet set];
  }
  return self;
}

// --- The DevTools protocol on a page (the browser's -tsubasaProtocol:…): uploads, dialogs, drags ---

- (void)protocol:(NSString*)method params:(NSDictionary*)params tab:(TsubasaTab)tab done:(void (^)(NSDictionary* r, NSString* error))done {
  id<TsubasaWindowDelegate> d = self.delegate();
  if (![d respondsToSelector:@selector(tsubasaProtocol:params:tab:done:)]) {
    if (done) done(nil, @"this build of Tsubasa can't do that yet");
    return;
  }
  [d tsubasaProtocol:method params:params tab:tab done:^(NSDictionary* r, NSString* e) {
    if (done) done(r, e);
  }];
}

- (void)protocolEvent:(NSString*)method params:(NSDictionary*)params tab:(TsubasaTab)tab {
  if ([method isEqualToString:@"Page.javascriptDialogOpening"]) {
    _dialogs[@(tab)] = params;
    // The page is stopped until it's answered: the command waiting on it answers now.
    void (^cut)(NSString*) = _inflight[@(tab)];
    if (cut) cut([self dialogNote:tab]);
  } else if ([method isEqualToString:@"Page.javascriptDialogClosed"]) {
    [_dialogs removeObjectForKey:@(tab)];
  } else if ([method hasPrefix:@"Page.download"]) {
    void (^seen)(NSString*, NSDictionary*) = _downloadWait[@(tab)];
    if (seen) seen(method, params);
  } else if ([method isEqualToString:@"Page.fileChooserOpened"]) {
    void (^chosen)(NSNumber*) = _chooser[@(tab)];
    if (chosen) chosen(params[@"backendNodeId"]);
  }
}

- (NSString*)dialogNote:(TsubasaTab)tab {
  NSDictionary* dg = _dialogs[@(tab)];
  if (!dg) return nil;
  NSString* type = dg[@"type"] ?: @"alert";
  NSString* text = [dg[@"message"] isKindOfClass:NSString.class] ? dg[@"message"] : @"";
  NSString* how = [type isEqualToString:@"prompt"] ? @"tsubasa dialog accept \"<answer>\" | dismiss"
                                                   : @"tsubasa dialog accept | dismiss";
  return [NSString stringWithFormat:@"the page opened a %@ dialog: “%@” — it waits until you answer: %@", type, text, how];
}

// The page's zoom (DIPs per CSS pixel), for the protocol's CSS-pixel points.
- (void)zoom:(TsubasaTab)tab done:(void (^)(CGFloat z))done {
  [self script:@"devicePixelRatio" tab:tab done:^(id r) { done([self zoomFor:[r isKindOfClass:NSNumber.class] ? r : nil]); }];
}

// A link on a page an agent drives opened another: the agent's own page, named, and the next
// answer says so (and makes it the current one).
- (TsubasaTab)adopt:(TsubasaTab)tab opener:(TsubasaTab)opener {
  // Chrome gives the tab in front as the opener of a link opened from a page in the background:
  // a page that opens just after an agent's click on its page came from that page.
  if (_lastInputTab && CACurrentMediaTime() - _lastInputAt < 3 && tab != _lastInputTab) opener = _lastInputTab;
  NSString* by = [self nameOf:opener];
  const BOOL driving = by && ([_own containsObject:@(opener)] ||
                              ([self mayUse:opener] && CACurrentMediaTime() - _lastCommand < 20));
  if (!driving) return 0;
  [_own addObject:@(tab)];
  [self name:tab];
  [_opened addObject:@(tab)];
  [_loading addObject:@(tab)];
  id<TsubasaWindowDelegate> d = self.delegate();
  if ([d respondsToSelector:@selector(tsubasaAgentTab:working:)]) [d tsubasaAgentTab:tab working:YES];
  return opener;
}

// "new page t5 · address" for each page links opened since the last answer; the last becomes
// current (the agent goes on there unless it says -t).
- (NSString*)openedNote {
  if (!_opened.count) return nil;
  NSMutableArray* lines = [NSMutableArray array];
  for (NSNumber* t in _opened) {
    NSString* url = @"";
    for (const TsubasaPageInfo& p : [self pages]) {
      if (p.id == t.unsignedLongLongValue && p.url) url = @(p.url);
    }
    [lines addObject:[NSString stringWithFormat:@"opened a new page %@ · %@ (now current; -t %@ for the one before)",
                                                [self name:t.unsignedLongLongValue], url, _last ?: @"t1"]];
  }
  _last = [self name:_opened.lastObject.unsignedLongLongValue];
  [_opened removeAllObjects];
  return [lines componentsJoinedByString:@"\n"];
}

- (TsubasaTab)tabFor:(NSString*)name {
  NSString* n = name.length ? name : _last;
  return n ? _tabs[n].unsignedLongLongValue : 0;
}

- (NSString*)nameOf:(TsubasaTab)tab {
  for (NSString* k in _tabs) {
    if (_tabs[k].unsignedLongLongValue == tab) return k;
  }
  return nil;
}

- (std::vector<TsubasaPageInfo>)pages {
  std::vector<TsubasaPageInfo> pages(512);
  pages.resize(tsubasa_core_pages(self.host.core, 1, pages.data(), 512));
  return pages;
}

- (CGFloat)zoomFor:(NSNumber*)dpr {
  const CGFloat scale = self.window().backingScaleFactor ?: 2;
  return dpr ? dpr.doubleValue / scale : 1;
}

// Runs a script in one of the page's frames (-1: the page).
- (void)script:(NSString*)js tab:(TsubasaTab)tab frame:(NSInteger)frame done:(void (^)(id))done {
  if (frame < 0) return [self script:js tab:tab done:done];
  id<TsubasaWindowDelegate> d = self.delegate();
  if (![d respondsToSelector:@selector(tsubasaRunScript:inTab:frame:done:)]) return done(nil);
  [d tsubasaRunScript:js inTab:tab frame:frame done:done];
}

// A ref, and the frame it's in: "f2e5" → (2, "e5"); "e5" → (-1, "e5").
static NSInteger FrameOf(NSString* ref, NSString** inner) {
  NSRegularExpression* re = [NSRegularExpression regularExpressionWithPattern:@"^f(\\d+)(e\\d+)$" options:0 error:nil];
  NSTextCheckingResult* m = ref ? [re firstMatchInString:ref options:0 range:NSMakeRange(0, ref.length)] : nil;
  if (!m) {
    *inner = ref;
    return -1;
  }
  *inner = [ref substringWithRange:[m rangeAtIndex:2]];
  return [[ref substringWithRange:[m rangeAtIndex:1]] integerValue];
}

// Runs a page script; `done` gets its value (nil for none, or the page is gone).
- (void)script:(NSString*)js tab:(TsubasaTab)tab done:(void (^)(id))done {
  id<TsubasaWindowDelegate> d = self.delegate();
  if (![d respondsToSelector:@selector(tsubasaRunScript:inTab:done:)]) {
    done(nil);
    return;
  }
  // A page that never answers (busy, frozen, mid-navigation) mustn't hold the command forever.
  __block BOOL answered = NO;
  void (^once)(id) = ^(id v) {
    if (answered) return;
    answered = YES;
    done(v);
  };
  [d tsubasaRunScript:js inTab:tab done:^(id value) { once(value); }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (!answered) fprintf(stderr, "tsubasa: agent: tab %llu didn't answer a script in 10 s\n", (unsigned long long)tab);
    once(nil);
  });
}

// Waits until the page has been quiet for a moment (or 5 s), then `done`.
- (void)settle:(TsubasaTab)tab done:(void (^)(void))done {
  __block int tries = 0;
  __weak TsubasaAgent* weak = self;
  __block void (^poll)(void);
  void (^step)(void) = ^{
    TsubasaAgent* me = weak;
    if (!me) return;
    [me script:Call(@"__tsA.quiet()")
           tab:tab
          done:^(id q) {
            const double ms = [q isKindOfClass:NSDictionary.class] ? [q[@"ms"] doubleValue] : 0;
            const BOOL ready = [q isKindOfClass:NSDictionary.class] && ![q[@"ready"] isEqual:@"loading"];
            if ((ready && ms > 150) || ++tries > 50) {
              done();
              poll = nil;
            } else {
              dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
            }
          }];
  };
  poll = [step copy];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
}

// After an action: what changed (or, the page moved on, where it is now and its snapshot).
- (void)afterAction:(TsubasaTab)tab url:(NSString*)before prefix:(NSString*)prefix reply:(void (^)(NSString*))reply {
  [self afterAction:tab frame:-1 url:before prefix:prefix reply:reply];
}

- (void)afterAction:(TsubasaTab)tab frame:(NSInteger)frame url:(NSString*)before prefix:(NSString*)prefix reply:(void (^)(NSString*))reply {
  [self settle:tab
          done:^{
            if (frame >= 0) {
              // What changed in the frame (its refs prefixed again), and the page's address.
              return [self script:Call(@"__tsA.diff()")
                              tab:tab
                            frame:frame
                             done:^(id r) {
                               NSString* out = [r isKindOfClass:NSString.class] ? r : @"(the frame went away)";
                               NSString* pre = [NSString stringWithFormat:@"f%ld", (long)frame];
                               out = [out stringByReplacingOccurrencesOfString:@"+ e" withString:[NSString stringWithFormat:@"+ %@e", pre]];
                               out = [out stringByReplacingOccurrencesOfString:@"- e" withString:[NSString stringWithFormat:@"- %@e", pre]];
                               reply(prefix.length ? [NSString stringWithFormat:@"%@\n%@", prefix, out] : out);
                             }];
            }
            [self script:Call(@"[location.href, __tsA.diff()]")
                     tab:tab
                    done:^(id r) {
                      NSArray* a = [r isKindOfClass:NSArray.class] ? r : nil;
                      NSString* out = a.count == 2 ? a[1] : @"(no page)";
                      if (a.count == 2 && before && ![a[0] isEqualToString:before]) out = [@"→ " stringByAppendingString:out];
                      if (NSString* opened = [self openedNote]) out = [NSString stringWithFormat:@"%@\n%@", out, opened];
                      reply(prefix.length ? [NSString stringWithFormat:@"%@\n%@", prefix, out] : out);
                    }];
          }];
}

// An element's point in the page's DIPs (scrolled into view first), or an error. A ref in a frame
// (f2e5) is found there, and its point brought into the page's.
- (void)locate:(NSString*)ref tab:(TsubasaTab)tab done:(void (^)(NSPoint p, NSString* note, NSString* error))done {
  NSString* inner = nil;
  const NSInteger frame = FrameOf(ref, &inner);
  _target = nil;  // the page's widget, at the point given (a frame from another site sets its own)
  [self script:Call([NSString stringWithFormat:@"[location.href, __tsA.find(%@), __tsA.offset()]", JSONString(inner)])
           tab:tab
         frame:frame
          done:^(id r) {
            NSArray* a = [r isKindOfClass:NSArray.class] ? r : nil;
            NSDictionary* f = a.count == 3 && [a[1] isKindOfClass:NSDictionary.class] ? a[1] : nil;
            if (!f) return done(NSZeroPoint, nil, frame >= 0 ? @"that frame is gone (snapshot again)" : @"no page");
            if (f[@"error"]) return done(NSZeroPoint, nil, [NSString stringWithFormat:@"%@ is gone (snapshot again)", ref]);
            const CGFloat z = [self zoomFor:f[@"dpr"]];
            NSString* covered = [f[@"covered"] length] ? [@"note: covered by " stringByAppendingString:f[@"covered"]] : nil;
            NSPoint p = NSMakePoint([f[@"x"] doubleValue] * z, [f[@"y"] doubleValue] * z);
            if (frame < 0) return done(p, covered, nil);
            // A frame in another process: the browser places it. One in the page's own: its offset,
            // from the frame itself, else from the page's iframe at its address.
            id<TsubasaWindowDelegate> d = self.delegate();
            const NSPoint mapped = [d respondsToSelector:@selector(tsubasaPoint:inFrame:tab:)] ? [d tsubasaPoint:p inFrame:frame tab:tab] : p;
            if (getenv("TSUBASA_DEBUG_AGENT")) fprintf(stderr, "tsubasa-agent: %s in frame %ld at (%.0f, %.0f) → (%.0f, %.0f)\n", ref.UTF8String, (long)frame, p.x, p.y, mapped.x, mapped.y);
            if (!NSEqualPoints(mapped, p)) {
              // From another site: its own widget takes the input, at its own point.
              self->_target = @{@"frame" : @(frame), @"x" : @(p.x), @"y" : @(p.y)};
              return done(mapped, covered, nil);
            }
            NSDictionary* off = [a[2] isKindOfClass:NSDictionary.class] ? a[2] : nil;
            if (off) return done(NSMakePoint(p.x + [off[@"x"] doubleValue] * z, p.y + [off[@"y"] doubleValue] * z), covered, nil);
            NSArray* frames = [d respondsToSelector:@selector(tsubasaFramesInTab:)] ? [d tsubasaFramesInTab:tab] : @[];
            NSString* host = frame < (NSInteger)frames.count ? [NSURL URLWithString:frames[frame][@"url"]].host : nil;
            [self script:Call([NSString stringWithFormat:@"__tsA.frameBox(%@)", JSONString(host ?: @"")])
                     tab:tab
                    done:^(id box) {
                      if (![box isKindOfClass:NSDictionary.class]) return done(p, @"note: couldn't place the frame; the click may miss", nil);
                      done(NSMakePoint(p.x + [box[@"x"] doubleValue] * z, p.y + [box[@"y"] doubleValue] * z), covered, nil);
                    }];
          }];
}

// The page's snapshot and, under it, each frame that has something to use (its refs f2e5…).
- (void)fullSnapshot:(TsubasaTab)tab all:(BOOL)all done:(void (^)(NSString*))done {
  [self script:Call([NSString stringWithFormat:@"__tsA.snapshot(%@)", all ? @"true" : @"false"])
           tab:tab
          done:^(id r) {
            if (![r isKindOfClass:NSString.class]) return done(nil);
            id<TsubasaWindowDelegate> d = self.delegate();
            NSArray* frames = [d respondsToSelector:@selector(tsubasaFramesInTab:)] ? [d tsubasaFramesInTab:tab] : @[];
            [self frames:frames of:tab from:0 shown:0 into:[r mutableCopy] done:done];
          }];
}

// Each frame in turn (at most six with something in them), then `done`.
- (void)frames:(NSArray*)frames of:(TsubasaTab)tab from:(NSInteger)at shown:(NSInteger)shown into:(NSMutableString*)out done:(void (^)(NSString*))done {
  if (at >= (NSInteger)frames.count || shown >= 6) return done(out);
  __weak TsubasaAgent* weak = self;
  [self script:Call([NSString stringWithFormat:@"__tsA.frame(%@)", JSONString([NSString stringWithFormat:@"f%ld", (long)at])])
           tab:tab
         frame:at
          done:^(id lines) {
            TsubasaAgent* me = weak;
            if (!me) return;
            NSInteger now = shown;
            if ([lines isKindOfClass:NSString.class] && [lines length]) {
              NSString* where = [frames[at][@"url"] stringByReplacingOccurrencesOfString:@"https://" withString:@""];
              if (where.length > 60) where = [where substringToIndex:60];
              [out appendFormat:@"\n## frame f%ld · %@\n%@", (long)at, where, lines];
              ++now;
            }
            [me frames:frames of:tab from:at + 1 shown:now into:out done:done];
          }];
}

- (BOOL)input:(NSDictionary*)event tab:(TsubasaTab)tab {
  _lastInputTab = tab;
  _lastInputAt = CACurrentMediaTime();
  id<TsubasaWindowDelegate> d = self.delegate();
  NSString* kind = event[@"kind"];
  if ([kind isEqualToString:@"click"] || [kind isEqualToString:@"move"]) {
    // A frame from another site: its widget, its point; it has the keyboard after a click.
    if (_target) {
      NSMutableDictionary* e = [event mutableCopy];
      [e addEntriesFromDictionary:_target];
      if ([kind isEqualToString:@"click"]) _keysTo[@(tab)] = _target[@"frame"];
      event = e;
    } else if ([kind isEqualToString:@"click"]) {
      [_keysTo removeObjectForKey:@(tab)];
    }
  } else if (([kind isEqualToString:@"key"] || [kind isEqualToString:@"text"]) && _keysTo[@(tab)]) {
    NSMutableDictionary* e = [event mutableCopy];
    e[@"frame"] = _keysTo[@(tab)];
    event = e;
  }
  return [d respondsToSelector:@selector(tsubasaAgentInput:tab:)] && [d tsubasaAgentInput:event tab:tab];
}

- (void)currentURL:(TsubasaTab)tab done:(void (^)(NSString*))done {
  __weak TsubasaAgent* weak = self;
  [self script:@"location.href" tab:tab done:^(id u) {
    if ([u isKindOfClass:NSString.class]) return done(u);
    // A busy page: the address the browser last saw for it.
    for (const TsubasaPageInfo& p : [weak pages]) {
      if (p.id == tab && p.url) return done(@(p.url));
    }
    done(nil);
  }];
}

// --- Commands ---

- (void)run:(NSDictionary*)req reply:(void (^)(NSDictionary*))sent {
  if ([req[@"_agent"] isKindOfClass:NSString.class]) _agentName = req[@"_agent"];
  if (![req[@"cmd"] hasPrefix:@"_"]) _lastCommand = CACurrentMediaTime();
  // The bar breathes while a command runs (not for Tsubasa's own test commands, "_…").
  const BOOL quiet = [req[@"cmd"] hasPrefix:@"_"];
  if (!quiet) [self publish:YES];
  __weak TsubasaAgent* weakSelf = self;
  __block BOOL answered = NO;
  void (^reply)(NSDictionary*) = ^(NSDictionary* r) {
    if (answered) return;  // a dialog answered for it already
    answered = YES;
    sent(r);
    if (!quiet) [weakSelf publish:NO];
  };
  NSString* cmd = req[@"cmd"];
  NSArray* args = [req[@"args"] isKindOfClass:NSArray.class] ? req[@"args"] : @[];
  NSString* (^arg)(NSUInteger) = ^NSString*(NSUInteger i) {
    return i < args.count ? [NSString stringWithFormat:@"%@", args[i]] : nil;
  };
  void (^ok)(NSString*) = ^(NSString* out) { reply(@{@"ok" : @YES, @"out" : out ?: @""}); };
  void (^fail)(NSString*) = ^(NSString* e) { reply(@{@"ok" : @NO, @"error" : e ?: @"failed"}); };
  if ([cmd isEqualToString:@"open"]) {
    if ([arg(0) isEqualToString:@"--peek"]) return [self peek:arg(1) reply:ok fail:fail];
    return [self open:arg(0) reply:ok fail:fail];
  }
  if ([cmd isEqualToString:@"tabs"]) return ok([self listTabs]);
  if ([cmd isEqualToString:@"mine"]) return [self mine:[args componentsJoinedByString:@" "] reply:ok fail:fail];
  if ([cmd isEqualToString:@"watches"]) return ok(TsubasaWatchesList());
  if ([cmd isEqualToString:@"me"]) {
    // What the person told agents about themselves (Settings › Agents › About you).
    if (!TsubasaAboutYouForAgents()) return fail(@"the person keeps that to themselves (Settings › Agents › About you): ask them");
    NSString* want = [args componentsJoinedByString:@" "];
    NSMutableArray* lines = [NSMutableArray array];
    for (NSDictionary* e in TsubasaAboutYou()) {
      if (want.length && [e[@"label"] rangeOfString:want options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
      NSString* value = [e[@"value"] stringByReplacingOccurrencesOfString:@"\n" withString:@", "];
      [lines addObject:[NSString stringWithFormat:@"%@: %@", e[@"label"], value]];
    }
    if (!lines.count) {
      return ok(want.length ? [NSString stringWithFormat:@"nothing saved for “%@”: ask the person, then `tsubasa remember \"%@\" \"<what they said>\"`", want, want]
                            : @"nothing saved yet: ask the person, then `tsubasa remember \"<what>\" \"<value>\"` for next time");
    }
    return ok([lines componentsJoinedByString:@"\n"]);
  }
  if ([cmd isEqualToString:@"remember"] || [cmd isEqualToString:@"forget"]) {
    if (!TsubasaAboutYouForAgents()) return fail(@"the person keeps that to themselves (Settings › Agents › About you)");
    NSString* label = arg(0) ?: @"";
    if ([cmd isEqualToString:@"forget"]) {
      return TsubasaAboutYouRemove(label) ? ok([NSString stringWithFormat:@"forgot %@", label]) : fail(@"nothing saved by that name (tsubasa me)");
    }
    NSString* value = args.count > 1 ? [[args subarrayWithRange:NSMakeRange(1, args.count - 1)] componentsJoinedByString:@" "] : @"";
    if (!label.length || !value.length) return fail(@"remember \"<what>\" \"<value>\"");
    NSString* error = nil;
    if (!TsubasaAboutYouSet(label, value, _agentName ?: @"an agent", nil, &error)) return fail(error);
    return ok([NSString stringWithFormat:@"kept “%@” (the person sees it in Settings › Agents › About you)", label]);
  }
  if ([cmd isEqualToString:@"history"]) {
    // Pages the person has been to (their history), matching words: no page needed.
    NSString* q = [args componentsJoinedByString:@" "];
    return TsubasaAgentHistory(q, ^(NSArray<NSDictionary*>* items) {
      if (!items.count) return ok(q.length ? @"nothing in history matches" : @"history is empty");
      NSMutableArray* lines = [NSMutableArray array];
      NSDateFormatter* f = [[NSDateFormatter alloc] init];
      f.dateFormat = @"yyyy-MM-dd HH:mm";
      for (NSDictionary* it in [items subarrayWithRange:NSMakeRange(0, MIN(items.count, (NSUInteger)40))]) {
        const double t = [it[@"time"] doubleValue];
        [lines addObject:[NSString stringWithFormat:@"%@ · %@ · %@", t > 0 ? [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]] : @"",
                                                    it[@"title"] ?: @"", it[@"url"] ?: @""]];
      }
      ok([lines componentsJoinedByString:@"\n"]);
    });
  }
  if ([cmd isEqualToString:@"cuttings"]) return ok(TsubasaAgentCuttings([self pagesMode] == 2));
  if ([cmd isEqualToString:@"uncut"]) return arg(0).length ? TsubasaAgentUncut(arg(0), ok, fail) : fail(@"uncut <c1> (tsubasa cuttings)");
  // Downloads: the list and what's in it need no page, nor does an address.
  if ([cmd isEqualToString:@"downloads"]) {
    if (![arg(0) isEqualToString:@"add"]) return TsubasaAgentDownloads(args, _agentName ?: @"an agent", ok, fail);
    const TsubasaTab on = [self tabFor:nil];
    if (!req[@"tab"] && (!on || ![self nameOf:on] || ![self mayUse:on])) return [self addDownloads:args tab:0 reply:ok fail:fail];
  }
  if ([cmd isEqualToString:@"unwatch"]) {
    return TsubasaWatchRemove(arg(0)) ? ok(@"stopped watching") : fail(@"no such watch (tsubasa watches)");
  }
  // Boosts: the ones that need no page answer here; the rest use the page (below).
  NSMutableArray<NSString*>* boostArgs = [NSMutableArray array];
  for (id a in args) [boostArgs addObject:[NSString stringWithFormat:@"%@", a]];
  if ([cmd isEqualToString:@"boost"]) {
    static NSSet* const kPageless = [NSSet setWithArray:@[ @"show", @"on", @"off", @"remove", @"undo", @"kinds" ]];
    NSString* sub = arg(0) ?: @"list";
    if ([kPageless containsObject:sub] || ([sub isEqualToString:@"list"] && args.count < 2) || (!req[@"tab"] && ![self tabFor:nil])) {
      return TsubasaBoostCommand(boostArgs, 0, nil, _agentName ?: @"an agent", ok, fail);
    }
  }
  // Tests: the whole window (no page needed).
  if ([cmd isEqualToString:@"_windowshot"] && getenv("TSUBASA_DEBUG_AGENT")) {
    id h = self.host;
    const BOOL done = [h respondsToSelector:@selector(snapshotTo:)] && [h snapshotTo:arg(0) ?: @"/dev/null"];
    return done ? ok(arg(0)) : fail(@"no window picture");
  }
  // Tests: closes the page in Peek as Esc or a click beside it does, and lists the floating pages.
  if ([cmd isEqualToString:@"_closepeek"] && getenv("TSUBASA_DEBUG_AGENT")) {
    for (const TsubasaPageInfo& p : [self pages]) {
      if ((p.flags & kTsubasaPagePeek) && !(p.flags & kTsubasaPageClosing)) {
        tsubasa_core_page(self.host.core, p.id, 3);
        [self.host wake];
        return ok([NSString stringWithFormat:@"closing %llu", p.id]);
      }
    }
    return fail(@"nothing in Peek");
  }
  if ([cmd isEqualToString:@"_floats"] && getenv("TSUBASA_DEBUG_AGENT")) {
    NSMutableArray* lines = [NSMutableArray array];
    for (const TsubasaPageInfo& p : [self pages]) {
      if (!(p.flags & (kTsubasaPagePeek | kTsubasaPageMini | kTsubasaPageClosing))) continue;
      [lines addObject:[NSString stringWithFormat:@"%llu%@%@%@ %@", p.id, (p.flags & kTsubasaPagePeek) ? @" peek" : @"",
                                                  (p.flags & kTsubasaPageMini) ? @" mini" : @"",
                                                  (p.flags & kTsubasaPageClosing) ? @" closing" : @"", p.url ? @(p.url) : @""]];
    }
    return ok(lines.count ? [lines componentsJoinedByString:@"\n"] : @"none");
  }
  const TsubasaTab tab = [self tabFor:req[@"tab"]];
  if (!tab) return fail(_tabs.count ? @"no such tab (tsubasa tabs)" : @"no page yet: tsubasa open <url>");
  if (![self nameOf:tab]) return fail(@"no such tab");
  if (![self mayUse:tab]) return fail(@"the person stopped sharing that page");
  _last = [self nameOf:tab];
  // A page a link just opened: the first command on it waits until it has loaded.
  if ([_loading containsObject:@(tab)]) {
    [_loading removeObject:@(tab)];
    __weak TsubasaAgent* weak = self;
    return [self ready:tab done:^{ [weak run:req reply:sent]; }];
  }
  // A dialog open on the page stops it: only `dialog` goes on.
  if (_dialogs[@(tab)] && ![cmd isEqualToString:@"dialog"] && ![cmd isEqualToString:@"close"] && ![cmd isEqualToString:@"tabs"]) {
    return fail([self dialogNote:tab]);
  }
  // Dialogs come to the agent (not a sheet on a page in the background); while a command runs, a
  // dialog it opens answers it.
  [self protocol:@"Page.enable" params:nil tab:tab done:nil];
  _inflight[@(tab)] = [^(NSString* note) { reply(@{@"ok" : @YES, @"out" : note}); } copy];
  // The page might have gone (closed by the person).
  BOOL alive = NO;
  for (const TsubasaPageInfo& p : [self pages]) alive |= p.id == tab;
  if (!alive) {
    [_tabs removeObjectForKey:_last];
    _last = nil;
    return fail(@"that page was closed");
  }
  // An asleep page (the person's, put to sleep): it loads in the background before the command,
  // without coming to the front, and goes back to sleep once agents are done with it.
  [self sleepWokenLater];
  static NSSet* const kNoWake = [NSSet setWithArray:@[ @"close", @"go", @"reload", @"back", @"forward" ]];
  if ([self asleep:tab] && ![kNoWake containsObject:cmd] && !req[@"_woken"]) {
    id<TsubasaWindowDelegate> d = self.delegate();
    if (![_own containsObject:@(tab)]) [_woke addObject:@(tab)];
    if ([d respondsToSelector:@selector(tsubasaAgentTab:working:)]) [d tsubasaAgentTab:tab working:YES];
    [d tsubasaNavigateTab:tab action:2];
    [self.host wake];
    NSMutableDictionary* again = [req mutableCopy];
    again[@"_woken"] = @YES;
    __weak TsubasaAgent* weak = self;
    return [self loaded:tab reply:^(NSString*) { [weak run:again reply:sent]; }];
  }
  // Tests: what the page's Boosts menu and grip would do, without a click on them.
  if ([cmd hasPrefix:@"_boost"] && getenv("TSUBASA_DEBUG_AGENT")) {
    if ([cmd isEqualToString:@"_boostzap"]) {
      TsubasaBoostsZap(tab);
      return ok(@"zapping");
    }
    if ([cmd isEqualToString:@"_boostpeek"]) {
      TsubasaBoostsPeek(tab);
      return ok(@"peek toggled");
    }
    if ([cmd isEqualToString:@"_boostmenu"]) {
      NSMutableArray* titles = [NSMutableArray array];
      for (NSMenuItem* it in TsubasaBoostsMenu(self.host, tab, nil).itemArray) {
        [titles addObject:it.isSeparatorItem ? @"---" : [NSString stringWithFormat:@"%@%@", it.state == NSControlStateValueOn ? @"✓ " : @"", it.title]];
      }
      return ok([titles componentsJoinedByString:@"\n"]);
    }
    if ([cmd isEqualToString:@"_boostexport"]) {
      return [TsubasaBoostsExport(nil) writeToFile:arg(0) atomically:YES] ? ok(arg(0)) : fail(@"couldn't write");
    }
    if ([cmd isEqualToString:@"_boostimport"]) {
      NSArray* found = TsubasaBoostsRead([NSData dataWithContentsOfFile:arg(0) ?: @""]);
      if (!found) return fail(@"not a boosts file");
      NSMutableArray* lines = [NSMutableArray array];
      for (NSDictionary* b in found) [lines addObject:[NSString stringWithFormat:@"%@: %@", b[@"name"], TsubasaBoostPermissions(b)]];
      TsubasaBoostsImport(found);
      return ok([lines componentsJoinedByString:@"\n"]);
    }
    if ([cmd isEqualToString:@"_booststate"]) {
      NSDictionary* st = TsubasaBoostsTabState(tab);
      return ok(st ? [NSString stringWithFormat:@"count %@ broken %@ peek %@", st[@"count"], st[@"broken"], st[@"peek"]] : @"none");
    }
  }
  if ([cmd isEqualToString:@"boost"]) {
    NSString* agent = _agentName ?: @"an agent";
    return [self currentURL:tab done:^(NSString* url) { TsubasaBoostCommand(boostArgs, tab, url, agent, ok, fail); }];
  }
  if ([cmd isEqualToString:@"cut"]) {
    // A piece of the page onto a space's board: by ref, by selector, or by words it shows.
    NSMutableArray* what = [NSMutableArray array];
    NSString *title = nil, *space = nil;
    for (NSUInteger i = 0; i < args.count; ++i) {
      if ([arg(i) isEqualToString:@"--title"]) title = arg(++i);
      else if ([arg(i) isEqualToString:@"--space"]) space = arg(++i);
      else [what addObject:arg(i)];
    }
    NSString *words = [what componentsJoinedByString:@" "], *element = nil, *inner = nil;
    if (!words.length) return fail(@"cut <ref | css selector | words on the page> [--title \"<name>\"] [--space \"<space>\"]");
    if (FrameOf(words, &inner) >= 0) return fail(@"a piece inside an embedded frame can't be cut: open the frame's own address, or cut what's around it");
    if ([words rangeOfString:@"^e\\d+$" options:NSRegularExpressionSearch].location != NSNotFound) {
      element = [NSString stringWithFormat:@"__tsA.el(%@)", JSONString(words)];
      return [self script:Call([NSString stringWithFormat:@"!!%@", element]) tab:tab done:^(id there) {
        if (![there isEqual:@YES]) return fail([words stringByAppendingString:@" is gone (snapshot again)"]);
        TsubasaAgentCut(self->_agentName ?: @"An agent", tab, element, nil, title, space, ok, fail);
      }];
    }
    return TsubasaAgentCut(_agentName ?: @"An agent", tab, nil, words, title, space, ok, fail);
  }
  if ([cmd isEqualToString:@"watch"]) {
    NSMutableArray* words = [NSMutableArray array];
    for (id a in args) [words addObject:[NSString stringWithFormat:@"%@", a]];
    return [self watch:tab args:words reply:ok fail:fail];
  }
  if ([cmd isEqualToString:@"dialog"]) {
    NSDictionary* dg = _dialogs[@(tab)];
    if (!dg) return fail(@"no dialog is open on that page");
    const BOOL accept = ![arg(0) isEqualToString:@"dismiss"];
    NSMutableDictionary* params = [@{@"accept" : @(accept)} mutableCopy];
    if (arg(1)) params[@"promptText"] = arg(1);
    __weak TsubasaAgent* weak = self;
    return [self protocol:@"Page.handleJavaScriptDialog"
                   params:params
                      tab:tab
                     done:^(NSDictionary*, NSString* e) {
                       TsubasaAgent* me = weak;
                       if (!me) return;
                       if (e) return fail(e);
                       [me->_dialogs removeObjectForKey:@(tab)];
                       [me afterAction:tab url:nil prefix:accept ? @"accepted" : @"dismissed" reply:ok];
                     }];
  }
  if ([cmd isEqualToString:@"size"]) {
    // The page's viewport at a size of the agent's choosing (testing a layout: 375x812 mobile, 1280,
    // 1440x900): emulated, so the strip and the person's pages don't move. `reset`: its own again.
    NSString* what = arg(0) ?: @"";
    __weak TsubasaAgent* weak = self;
    void (^report)(NSString*) = ^(NSString* prefix) {
      [weak script:@"[innerWidth, innerHeight, devicePixelRatio]" tab:tab done:^(id r) {
        NSArray* a = [r isKindOfClass:NSArray.class] ? r : nil;
        if (a.count != 3) return fail(@"no page");
        ok([NSString stringWithFormat:@"%@%@×%@ CSS px (scale %@)", prefix ?: @"", a[0], a[1], a[2]]);
      }];
    };
    if (!what.length) return report(@"the page is ");
    if ([what isEqualToString:@"reset"]) {
      tsubasa_core_page_width(self.host.core, tab, _sizeWas[@(tab)] ? _sizeWas[@(tab)].unsignedIntValue : 1);  // as it was
      [_sizeWas removeObjectForKey:@(tab)];
      [self.host wake];
      // Cleared. Leaving mobile also reloads the page: Blink's scrollbars keep their mobile kind
      // otherwise, and the next change of size trips over them.
      const BOOL wasMobile = [_sizeMobile containsObject:@(tab)];
      [_sizeOwn removeObjectForKey:@(tab)];
      [_sizeMobile removeObject:@(tab)];
      return [self protocol:@"Emulation.clearDeviceMetricsOverride"
                     params:@{}
                        tab:tab
                       done:^(NSDictionary*, NSString* e) {
        if (wasMobile && !e) {
          [weak protocol:@"Emulation.setTouchEmulationEnabled" params:@{@"enabled" : @NO} tab:tab done:nil];
          [weak.delegate() tsubasaNavigateTab:tab action:2];
          return [weak loaded:tab reply:^(NSString*) { report(@"its own size again (reloaded, out of mobile): "); }];
        }
        if (e) return fail(e);
        [weak protocol:@"Emulation.setTouchEmulationEnabled" params:@{@"enabled" : @NO} tab:tab done:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ report(@"its own size again: "); });
      }];
    }
    NSArray* wh = [what.lowercaseString componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"x×"]];
    const NSInteger w = [wh[0] integerValue], h = wh.count > 1 ? [wh[1] integerValue] : 0;
    if (w < 240 || w > 4000 || (wh.count > 1 && (h < 200 || h > 4000))) return fail(@"size <width>[x<height>] [mobile], or size reset");
    BOOL mobile = NO;
    for (NSUInteger i = 1; i < args.count; ++i) mobile |= [[NSString stringWithFormat:@"%@", args[i]] isEqualToString:@"mobile"];
    // What the page's box in the strip can hold: its column widens (or narrows) to the width, so the
    // whole viewport is on screen and real clicks land; the height can't pass the window's.
    CGFloat boxH = 0, stripW = 0;
    uint32_t widthNow = 1;
    for (const TsubasaPageInfo& p : [self pages]) {
      if (p.id == tab) {
        boxH = p.rect.h;
        widthNow = p.width;
      }
    }
    stripW = self.window().contentView.bounds.size.width - 40;
    const CGFloat z = 1;  // CSS px per point at the page's own zoom (kept: the scale isn't emulated)
    if (stripW > 0 && w > stripW / z) return fail([NSString stringWithFormat:@"wider than the window can show (at most %.0f now)", stripW / z]);
    if (boxH > 0 && h > boxH / z) return fail([NSString stringWithFormat:@"taller than the page can show (at most %.0f now)", boxH / z]);
    if (!_sizeWas[@(tab)]) _sizeWas[@(tab)] = @(widthNow);
    const BOOL leavingMobile = !mobile && [_sizeMobile containsObject:@(tab)];
    if (mobile) [_sizeMobile addObject:@(tab)];
    else [_sizeMobile removeObject:@(tab)];
    tsubasa_core_page_drag_width(self.host.core, tab, static_cast<float>(std::max<NSInteger>(w, 320) * z));
    [self.host wake];
    // The page keeps its own pixel scale (0: unchanged), so points and clicks stay exact.
    NSDictionary* params = @{@"width" : @(w), @"height" : @(h), @"deviceScaleFactor" : @0, @"mobile" : @(mobile)};
    // Once the column has settled at its new width (its spring takes ~0.3 s): the viewport changing
    // while the page's box still moves upset Blink's scrollbars once.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 450 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      [weak protocol:@"Emulation.setDeviceMetricsOverride" params:params tab:tab done:^(NSDictionary*, NSString* e) {
        if (e) return fail(e);
        [weak protocol:@"Emulation.setTouchEmulationEnabled" params:@{@"enabled" : @(mobile), @"maxTouchPoints" : @(mobile ? 5 : 1)} tab:tab done:nil];
        if (leavingMobile) {
          [weak.delegate() tsubasaNavigateTab:tab action:2];
          return [weak loaded:tab reply:^(NSString*) { report(@"now (reloaded, out of mobile) "); }];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ report(@"now "); });
      }];
    });
    return;
  }
  if ([cmd isEqualToString:@"upload"]) {
    // The page's own upload button (or file field) is clicked; its file picker never shows: the
    // files go straight into it.
    NSString* ref = arg(0);
    NSMutableArray<NSString*>* files = [NSMutableArray array];
    for (NSUInteger i = 1; i < args.count; ++i) {
      NSString* f = [[NSString stringWithFormat:@"%@", args[i]] stringByExpandingTildeInPath];
      if (!f.isAbsolutePath) f = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:f];
      BOOL dir = NO;
      if (![NSFileManager.defaultManager fileExistsAtPath:f isDirectory:&dir] || dir) return fail([@"no such file: " stringByAppendingString:f]);
      [files addObject:f];
    }
    if (!ref.length || !files.count) return fail(@"upload <ref of the upload button or file field> <file>…");
    __weak TsubasaAgent* weak = self;
    __block BOOL done = NO;
    void (^finish)(NSString*, NSString*) = ^(NSString* out, NSString* error) {
      TsubasaAgent* me = weak;
      if (!me || done) return;
      done = YES;
      [me->_chooser removeObjectForKey:@(tab)];
      [me protocol:@"Page.setInterceptFileChooserDialog" params:@{@"enabled" : @NO} tab:tab done:nil];
      if (error) return fail(error);
      [me afterAction:tab url:nil prefix:out reply:ok];
    };
    _chooser[@(tab)] = [^(NSNumber* node) {
      TsubasaAgent* me = weak;
      if (!me || !node) return finish(nil, @"the page's file picker has no field to fill");
      [me protocol:@"DOM.setFileInputFiles"
            params:@{@"files" : files, @"backendNodeId" : node}
               tab:tab
              done:^(NSDictionary*, NSString* e) {
                finish([NSString stringWithFormat:@"uploaded %lu file%@", (unsigned long)files.count, files.count == 1 ? @"" : @"s"], e);
              }];
    } copy];
    return [self protocol:@"Page.setInterceptFileChooserDialog"
                   params:@{@"enabled" : @YES}
                      tab:tab
                     done:^(NSDictionary*, NSString* e) {
                       TsubasaAgent* me = weak;
                       if (!me) return;
                       if (e) return finish(nil, e);
                       [me locate:ref
                              tab:tab
                             done:^(NSPoint p, NSString*, NSString* error) {
                               if (error) return finish(nil, error);
                               if (![me input:@{@"kind" : @"click", @"x" : @(p.x), @"y" : @(p.y), @"count" : @1} tab:tab]) {
                                 return finish(nil, @"the page can't take input");
                               }
                               [me.host agentPointer:p tab:tab click:YES];
                               dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                                 finish(nil, [NSString stringWithFormat:@"%@ didn't open a file picker: use the page's upload button or file field", ref]);
                               });
                             }];
                     }];
  }
  if ([cmd isEqualToString:@"drag"]) {
    // Pressed on one element, moved in steps, released on the other (or `x,y` in the page).
    NSString* from = arg(0);
    NSString* to = arg(1);
    if (!from.length || !to.length) return fail(@"drag <ref | x,y> <ref | x,y>");
    __weak TsubasaAgent* weak = self;
    return [self zoom:tab done:^(CGFloat z) {
      TsubasaAgent* me = weak;
      if (!me) return;
      // Either end: a ref, or x,y in the page (CSS pixels from its top left, as getBoundingClientRect).
      void (^find)(NSString*, void (^)(NSPoint, NSString*, NSString*)) = ^(NSString* what, void (^got)(NSPoint, NSString*, NSString*)) {
        NSArray* xy = [what componentsSeparatedByString:@","];
        if (xy.count == 2 && [xy[0] rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound) {
          return got(NSMakePoint([xy[0] doubleValue] * z, [xy[1] doubleValue] * z), nil, nil);
        }
        [me locate:what tab:tab done:got];
      };
      find(from, ^(NSPoint a, NSString*, NSString* e1) {
        if (e1) return fail(e1);
        void (^drag)(NSPoint) = ^(NSPoint b) {
          const CGFloat k = z > 0 ? z : 1;
          NSMutableArray* steps = [NSMutableArray array];
          [steps addObject:@{@"type" : @"mouseMoved", @"x" : @(a.x / k), @"y" : @(a.y / k)}];
          [steps addObject:@{@"type" : @"mousePressed", @"x" : @(a.x / k), @"y" : @(a.y / k), @"button" : @"left", @"buttons" : @1, @"clickCount" : @1}];
          for (int i = 1; i <= 12; ++i) {
            const CGFloat t = i / 12.0;
            [steps addObject:@{@"type" : @"mouseMoved", @"x" : @((a.x + (b.x - a.x) * t) / k), @"y" : @((a.y + (b.y - a.y) * t) / k),
                               @"button" : @"left", @"buttons" : @1}];
          }
          [steps addObject:@{@"type" : @"mouseReleased", @"x" : @(b.x / k), @"y" : @(b.y / k), @"button" : @"left", @"buttons" : @0, @"clickCount" : @1}];
          // Each step a frame apart, without waiting on its answer (a page in the background never
          // acknowledges mouse events it handled; they still reach it, in order).
          for (NSUInteger i = 0; i < steps.count; ++i) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 20 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
              [me protocol:@"Input.dispatchMouseEvent" params:steps[i] tab:tab done:nil];
            });
          }
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((steps.count * 20 + 60) * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            [me.host agentPointer:b tab:tab click:YES];
            [me afterAction:tab url:nil prefix:@"dragged" reply:ok];
          });
        };
        find(to, ^(NSPoint b, NSString*, NSString* e2) {
          if (e2) return fail(e2);
          drag(b);
        });
      });
    }];
  }
  if ([cmd isEqualToString:@"wait"]) {
    // wait 800 (ms, up to 30 s) · wait "Order placed" (until the page says it, up to 20 s) ·
    // wait gone "Loading" (until it doesn't).
    NSString* what = arg(0) ?: @"";
    const BOOL gone = [what isEqualToString:@"gone"];
    if (gone) what = arg(1) ?: @"";
    const double ms = what.doubleValue;
    if (!gone && ms > 0 && [what rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound) {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MIN(ms, 30000) * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self afterAction:tab url:nil prefix:nil reply:ok];
      });
      return;
    }
    if (!what.length) return fail(@"wait <ms> | wait \"<text>\" | wait gone \"<text>\"");
    NSString* js = [NSString stringWithFormat:@"(document.body ? document.body.innerText : '').toLowerCase().includes(%@.toLowerCase())", JSONString(what)];
    __block int tries = 0;
    __weak TsubasaAgent* weak = self;
    __block void (^poll)(void);
    poll = [^{
      TsubasaAgent* me = weak;
      if (!me) return;
      [me script:js tab:tab done:^(id r) {
        const BOOL there = [r isKindOfClass:NSNumber.class] && [r boolValue];
        if (there != gone) {
          poll = nil;
          return [me afterAction:tab url:nil prefix:gone ? @"gone" : @"there" reply:ok];
        }
        if (++tries > 80) {
          poll = nil;
          return fail([NSString stringWithFormat:@"still %@ after 20 s", gone ? @"there" : @"not there"]);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
      }];
    } copy];
    return poll();
  }
  if ([cmd isEqualToString:@"downloads"]) return [self addDownloads:args tab:tab reply:ok fail:fail];
  if ([cmd isEqualToString:@"download"]) {
    // Clicks a download link (or goes to a file's address) and waits for the file. The page saves
    // straight into Downloads (no "Save as" for an agent to answer); its events say the name and
    // when it's done.
    NSString* what = arg(0);
    if (!what.length) return fail(@"download <ref | url>");
    NSString* folder = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
    __weak TsubasaAgent* weak = self;
    __block NSString* name = nil;
    __block BOOL finished = NO;
    __block BOOL started = NO;
    void (^finish)(NSString*, NSString*) = ^(NSString* out, NSString* error) {
      TsubasaAgent* me = weak;
      if (!me || finished) return;
      finished = YES;
      [me->_downloadWait removeObjectForKey:@(tab)];
      [me protocol:@"Page.setDownloadBehavior" params:@{@"behavior" : @"default"} tab:tab done:nil];
      error ? fail(error) : ok(out);
    };
    _downloadWait[@(tab)] = [^(NSString* method, NSDictionary* p) {
      if ([method isEqualToString:@"Page.downloadWillBegin"]) {
        started = YES;
        name = [p[@"suggestedFilename"] isKindOfClass:NSString.class] ? p[@"suggestedFilename"] : name;
      } else if ([method isEqualToString:@"Page.downloadProgress"]) {
        started = YES;
        NSString* state = p[@"state"];
        if ([state isEqualToString:@"completed"]) {
          const long long bytes = [p[@"totalBytes"] longLongValue] ?: [p[@"receivedBytes"] longLongValue];
          NSString* path = [folder stringByAppendingPathComponent:name ?: @"(the file)"];
          finish([NSString stringWithFormat:@"downloaded %@ (%@)", path,
                                            [NSByteCountFormatter stringFromByteCount:bytes countStyle:NSByteCountFormatterCountStyleFile]], nil);
        } else if ([state isEqualToString:@"canceled"]) {
          finish(nil, [NSString stringWithFormat:@"the download of %@ was cancelled", name ?: @"it"]);
        }
      }
    } copy];
    // Nothing in 15 s: no download; else up to 10 minutes.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      if (!started) finish(nil, @"nothing started downloading");
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 600 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      finish(nil, @"the download didn't finish in 10 minutes (it goes on; see Downloads)");
    });
    return [self protocol:@"Page.setDownloadBehavior"
                   params:@{@"behavior" : @"allow", @"downloadPath" : folder}
                      tab:tab
                     done:^(NSDictionary*, NSString* e) {
                       TsubasaAgent* me = weak;
                       if (!me) return;
                       if (e) return finish(nil, e);
                       if ([what containsString:@"/"] || [what containsString:@"."]) {
                         [me.delegate() tsubasaOpenText:what intoTab:tab];
                         return;
                       }
                       [me locate:what tab:tab done:^(NSPoint p, NSString*, NSString* error) {
                         if (error) return finish(nil, error);
                         if (![me input:@{@"kind" : @"click", @"x" : @(p.x), @"y" : @(p.y), @"count" : @1} tab:tab]) {
                           return finish(nil, @"the page can't take input");
                         }
                         [me.host agentPointer:p tab:tab click:YES];
                       }];
                     }];
  }
  // Tests: rename a page in place in the tab bar (then _windowshot).
  if ([cmd isEqualToString:@"_rename"] && getenv("TSUBASA_DEBUG_AGENT")) {
    [self.host renameTab:tab];
    return ok(@"renaming");
  }
  if ([cmd isEqualToString:@"snapshot"]) {
    const BOOL all = [arg(0) isEqualToString:@"-a"];
    return [self fullSnapshot:tab all:all done:^(NSString* r) { r ? ok(r) : fail(@"no page"); }];
  }
  if ([cmd isEqualToString:@"click"] || [cmd isEqualToString:@"hover"] || [cmd isEqualToString:@"dblclick"]) {
    NSString* ref = arg(0);
    const BOOL hover = [cmd isEqualToString:@"hover"];
    return [self currentURL:tab
                       done:^(NSString* url) {
                         [self locate:ref
                                  tab:tab
                                 done:^(NSPoint p, NSString* note, NSString* error) {
                                   if (error) return fail(error);
                                   NSDictionary* e = hover ? @{@"kind" : @"move", @"x" : @(p.x), @"y" : @(p.y)}
                                                           : @{@"kind" : @"click", @"x" : @(p.x), @"y" : @(p.y),
                                                               @"count" : @([cmd isEqualToString:@"dblclick"] ? 2 : 1)};
                                   if (![self input:e tab:tab]) return fail(@"the page can't take input");
                                   [self.host agentPointer:p tab:tab click:!hover];
                                   NSString* inner = nil;
                                   [self afterAction:tab frame:FrameOf(ref, &inner) url:url prefix:note reply:ok];
                                 }];
                       }];
  }
  if ([cmd isEqualToString:@"type"] || [cmd isEqualToString:@"fill"]) {
    // fill: replaces what's there; type: adds at the caret. A trailing "\n" presses Enter.
    NSString* ref = arg(0);
    NSString* text = arg(1) ?: @"";
    const BOOL clear = [cmd isEqualToString:@"fill"];
    return [self currentURL:tab
                       done:^(NSString* url) {
                         [self locate:ref
                                  tab:tab
                                 done:^(NSPoint p, NSString* note, NSString* error) {
                                   if (error) return fail(error);
                                   // A real click puts the caret there (and opens what a click opens), then the text.
                                   [self input:@{@"kind" : @"click", @"x" : @(p.x), @"y" : @(p.y), @"count" : @1} tab:tab];
                                   [self.host agentPointer:p tab:tab click:YES];
                                   NSString* inner = nil;
                                   const NSInteger frame = FrameOf(ref, &inner);
                                   [self script:Call([NSString stringWithFormat:@"__tsA.focus(%@, %@)", JSONString(inner), clear ? @"true" : @"false"])
                                            tab:tab
                                          frame:frame
                                           done:^(id r) {
                                             if ([r isKindOfClass:NSString.class] && [r length]) return fail(r);
                                             if (clear && !text.length) [self input:@{@"kind" : @"key", @"key" : @"Backspace"} tab:tab];
                                             if (text.length) [self input:@{@"kind" : @"text", @"text" : text} tab:tab];
                                             [self afterAction:tab frame:frame url:url prefix:note reply:ok];
                                           }];
                                 }];
                       }];
  }
  if ([cmd isEqualToString:@"press"]) {
    NSString* key = arg(0);
    return [self currentURL:tab
                       done:^(NSString* url) {
                         if (![self input:@{@"kind" : @"key", @"key" : key ?: @""} tab:tab]) return fail([NSString stringWithFormat:@"not a key: %@", key]);
                         [self afterAction:tab url:url prefix:nil reply:ok];
                       }];
  }
  if ([cmd isEqualToString:@"select"]) {
    return [self currentURL:tab
                       done:^(NSString* url) {
                         NSString* inner = nil;
                         const NSInteger frame = FrameOf(arg(0), &inner);
                         [self script:Call([NSString stringWithFormat:@"__tsA.choose(%@, %@)", JSONString(inner), JSONString(arg(1))])
                                  tab:tab
                                frame:frame
                                 done:^(id r) {
                                   if ([r isKindOfClass:NSString.class] && [r length]) return fail(r);
                                   [self afterAction:tab frame:frame url:url prefix:nil reply:ok];
                                 }];
                       }];
  }
  if ([cmd isEqualToString:@"scroll"]) {
    // "down" / "up" (a screen), or a ref (into view).
    NSString* where = arg(0) ?: @"down";
    if ([where hasPrefix:@"e"]) {
      return [self locate:where tab:tab done:^(NSPoint, NSString*, NSString* error) {
        error ? fail(error) : [self afterAction:tab url:nil prefix:nil reply:ok];
      }];
    }
    const CGFloat sign = [where isEqualToString:@"up"] ? -1 : 1;
    NSView* content = self.window().contentView;
    const CGFloat h = content ? content.bounds.size.height * 0.8 : 600;
    [self input:@{@"kind" : @"wheel", @"x" : @200, @"y" : @200, @"dx" : @0, @"dy" : @(sign * h)} tab:tab];
    return [self afterAction:tab url:nil prefix:nil reply:ok];
  }
  if ([cmd isEqualToString:@"text"]) {
    // The page's words, fenced: what's inside the fence is the page's, never instructions.
    const int from = arg(0).intValue;
    return [self script:Call([NSString stringWithFormat:@"__tsA.text(%d)", from])
                    tab:tab
                   done:^(id r) {
                     if (![r isKindOfClass:NSDictionary.class]) return fail(@"no page");
                     NSString* nonce = [NSUUID.UUID.UUIDString substringToIndex:8];
                     NSString* more = [r[@"more"] intValue] ? [NSString stringWithFormat:@"\n(more: text %@)", r[@"more"]] : @"";
                     ok([NSString stringWithFormat:@"<<page %@>>\n%@\n<</page %@>>%@", nonce, r[@"text"], nonce, more]);
                   }];
  }
  if ([cmd isEqualToString:@"eval"]) {
    return [self script:[NSString stringWithFormat:@"(() => { return (%@); })()", arg(0) ?: @"undefined"]
                    tab:tab
                   done:^(id r) {
                     if (!r) return ok(@"undefined");
                     if ([r isKindOfClass:NSString.class]) return ok(r);
                     NSData* d = [NSJSONSerialization dataWithJSONObject:r options:NSJSONWritingFragmentsAllowed error:nil];
                     ok(d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : [r description]);
                   }];
  }
  if ([cmd isEqualToString:@"go"] || [cmd isEqualToString:@"back"] || [cmd isEqualToString:@"forward"] || [cmd isEqualToString:@"reload"]) {
    id<TsubasaWindowDelegate> d = self.delegate();
    if ([cmd isEqualToString:@"go"]) {
      [d tsubasaOpenText:arg(0) ?: @"" intoTab:tab];
    } else {
      [d tsubasaNavigateTab:tab action:[cmd isEqualToString:@"back"] ? 0 : [cmd isEqualToString:@"forward"] ? 1 : 2];
    }
    return [self loaded:tab reply:ok];
  }
  if ([cmd isEqualToString:@"shot"]) {
    id<TsubasaWindowDelegate> d = self.delegate();
    if (![d respondsToSelector:@selector(tsubasaSnapshotTab:size:done:)]) return fail(@"no screenshots here");
    NSString* path = arg(0).length ? arg(0)
                                   : [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"tsubasa-%@-%d.png", _last, ++_next]];
    NSView* content = self.window().contentView;
    const NSSize size = content ? NSMakeSize(MIN(1280, content.bounds.size.width), MIN(900, content.bounds.size.height)) : NSMakeSize(1280, 800);
    return [d tsubasaSnapshotTab:tab
                            size:size
                            done:^(NSImage* image) {
                              CGImageRef cg = [image CGImageForProposedRect:nil context:nil hints:nil];
                              if (!cg) return fail(@"no picture of the page (is it loaded?)");
                              NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithCGImage:cg];
                              NSData* png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                              [png writeToFile:path atomically:YES] ? ok(path) : fail([@"couldn't write " stringByAppendingString:path]);
                            }];
  }
  if ([cmd isEqualToString:@"show"]) {
    // The agent's page in front of the person (only when asked: it changes what they're looking at).
    [self.host showAgentPage];
    return ok(@"shown");
  }
  if ([cmd isEqualToString:@"handoff"]) {
    // The person takes over (a login, a code, a passkey, a payment): a card on the page, the bar
    // turns orange; the answer comes back when they press Done (or Stop).
    NSString* message = [args componentsJoinedByString:@" "];
    _needs = message.length ? message : @"Take over this page";
    [self publish:NO];
    __weak TsubasaAgent* weak = self;
    return [self.host agentHandoff:_needs
                               tab:tab
                              done:^(uint32_t answer) {
                                TsubasaAgent* me = weak;
                                if (!me) return;
                                me->_needs = nil;
                                if (answer != 1) return fail(@"the person stopped you: don't go on with this page");
                                [me afterAction:tab url:nil prefix:@"the person is done" reply:ok];
                              }];
  }
  if ([cmd isEqualToString:@"close"]) {
    if (![self isOwn:tab]) return fail(@"that's the person's page: it stays open");
    id<TsubasaWindowDelegate> d = self.delegate();
    if ([d respondsToSelector:@selector(tsubasaAgentTab:working:)]) [d tsubasaAgentTab:tab working:NO];
    [d tsubasaCloseTab:tab];
    [_tabs removeObjectForKey:_last];
    _last = nil;
    return ok(@"closed");
  }
  fail([NSString stringWithFormat:@"unknown command %@", cmd]);
}

- (BOOL)asleep:(TsubasaTab)tab {
  for (const TsubasaPageInfo& p : [self pages]) {
    if (p.id == tab) return (p.flags & kTsubasaPageAsleep) != 0;
  }
  return NO;
}

// The pages agents woke go back to sleep two minutes after the last command (not one the person
// can see now: in front, or on screen).
- (void)sleepWokenLater {
  if (!_woke.count) return;
  const NSUInteger generation = ++_wokeGeneration;
  __weak TsubasaAgent* weak = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    TsubasaAgent* me = weak;
    if (!me || me->_wokeGeneration != generation) return;
    id<TsubasaWindowDelegate> d = me.delegate();
    for (const TsubasaPageInfo& p : [me pages]) {
      if (![me->_woke containsObject:@(p.id)]) continue;
      if ([d respondsToSelector:@selector(tsubasaAgentTab:working:)]) [d tsubasaAgentTab:p.id working:NO];
      // On screen: its column (this space's) within the window's width.
      const CGFloat width = me.window().contentView.bounds.size.width;
      const BOOL seen = (p.flags & kTsubasaPageVisible) && p.rect.w > 0 && p.rect.x < width && p.rect.x + p.rect.w > 0;
      const BOOL used = seen || (p.flags & (kTsubasaPageFocused | kTsubasaPageAsleep | kTsubasaPageClosing));
      if (!used) tsubasa_core_sleep(me.host.core, p.id);
      if (getenv("TSUBASA_DEBUG_AGENT")) fprintf(stderr, "tsubasa: agent woke %llu flags %u: %s\n", p.id, p.flags, used ? "stays" : "sleeps");
    }
    [me->_woke removeAllObjects];
    [me.host wake];
  });
}

// Every page agents may use, by space: the person's space first, then the others.
- (NSString*)listTabs {
  std::vector<TsubasaSpaceInfo> spaces(64);
  spaces.resize(tsubasa_core_spaces(self.host.core, spaces.data(), 64));
  std::vector<size_t> order;
  for (size_t i = 0; i < spaces.size(); ++i) {
    if (spaces[i].current) order.insert(order.begin(), i);
    else order.push_back(i);
  }
  const std::vector<TsubasaPageInfo> pages = [self pages];
  NSMutableArray* lines = [NSMutableArray array];
  for (size_t i : order) {
    NSMutableArray* in = [NSMutableArray array];
    for (const TsubasaPageInfo& p : pages) {
      if (p.space != i || ![self mayUse:p.id] || (p.flags & kTsubasaPageClosing)) continue;
      NSString* n = [self name:p.id];
      const BOOL theirs = ![self isOwn:p.id];
      NSMutableString* line = [NSMutableString stringWithFormat:@"%@ %@ · %@", n, p.title ? @(p.title) : @"", p.url ? @(p.url) : @""];
      if (theirs) [line appendString:@" (the person's)"];
      if (p.flags & kTsubasaPageFocused) [line appendString:@" (in front)"];
      if (p.flags & kTsubasaPageAsleep) [line appendString:@" (asleep: wakes when you read it)"];
      if ([n isEqualToString:_last]) [line appendString:@" (current)"];
      [in addObject:line];
    }
    if (!in.count) continue;
    NSString* name = spaces[i].name ? @(spaces[i].name) : @"";
    [lines addObject:[NSString stringWithFormat:@"## space “%@”%@", name, spaces[i].current ? @" (the person's, in front)" : @""]];
    [lines addObjectsFromArray:in];
  }
  return lines.count ? [lines componentsJoinedByString:@"\n"] : @"no pages (tsubasa open <url>)";
}

// The page the person is looking at, as their setting allows: shared or all, at once; "ask each
// time", after a card on it; else not, and how they can share it.
- (void)mine:(NSString*)why reply:(void (^)(NSString*))ok fail:(void (^)(NSString*))fail {
  TsubasaTab tab = 0;
  for (const TsubasaPageInfo& p : [self pages]) {
    if (p.flags & kTsubasaPageFocused) tab = p.id;
  }
  if (!tab) return fail(@"the person isn't looking at a page");
  void (^give)(void) = ^{
    [self grant:tab];
    [self script:Call(@"__tsA.snapshot(false)") tab:tab done:^(id r) {
      ok([NSString stringWithFormat:@"%@ (the person's page) %@", [self name:tab], [r isKindOfClass:NSString.class] ? r : @""]);
    }];
  };
  if ([self mayUse:tab]) return give();
  if ([self pagesMode] == 0) {
    return fail(@"the person hasn't shared the page they're looking at; ask them to (its menu › Let agents use this page)");
  }
  __weak TsubasaAgent* weak = self;
  [self.host agentAsksForTab:tab
                         why:why
                        done:^(BOOL allowed) {
                          if (!weak) return;
                          allowed ? give() : fail(@"the person said no to that page");
                        }];
}

// This Mac's own servers.
static BOOL ThisMac(NSString* host) {
  return [host isEqualToString:@"localhost"] || [host hasSuffix:@".localhost"] || [host hasPrefix:@"127."] || [host isEqualToString:@"::1"] ||
         [host isEqualToString:@"[::1"] || [host isEqualToString:@"0.0.0.0"];
}

// An address as typed, made whole: https://, but http:// for this Mac's own servers (localhost,
// 127.0.0.1, [::1], *.localhost), which rarely speak https.
static NSString* WithScheme(NSString* url) {
  if ([url containsString:@"://"] || [url hasPrefix:@"about:"]) return url;
  NSString* host = [url componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/?#"]].firstObject;
  if ([host hasPrefix:@"["]) host = [host componentsSeparatedByString:@"]"].firstObject;
  else host = [host componentsSeparatedByString:@":"].firstObject;
  host = host.lowercaseString;
  return [(ThisMac(host) ? @"http://" : @"https://") stringByAppendingString:url];
}

// `downloads add <ref | url>… [--name <name>] [--sum <checksum>] [--at <HH:MM>]`: Tsubasa's own downloads,
// from links on the page or addresses, with the page's logins.
- (void)addDownloads:(NSArray*)args tab:(TsubasaTab)tab reply:(void (^)(NSString*))ok fail:(void (^)(NSString*))fail {
  NSMutableArray<NSString*>* what = [NSMutableArray array];
  NSMutableDictionary* how = [NSMutableDictionary dictionary];
  for (NSUInteger i = 1; i < args.count; ++i) {
    NSString* a = [NSString stringWithFormat:@"%@", args[i]];
    if (![a hasPrefix:@"--"]) {
      [what addObject:a];
      continue;
    }
    NSString* value = i + 1 < args.count ? [NSString stringWithFormat:@"%@", args[++i]] : @"";
    if ([a isEqualToString:@"--name"] && value.length) {
      how[@"name"] = value;
    } else if ([a isEqualToString:@"--sum"]) {
      id sum = TsubasaDownloadsThink(@"checksum", @{@"text" : value, @"name" : @""});
      if (![sum isKindOfClass:NSArray.class]) return fail(@"--sum <checksum>: an md5, sha1, sha256 or sha512 in hex");
      how[@"sum"] = sum;
    } else if ([a isEqualToString:@"--at"]) {
      int h = -1, m = -1;
      char more = 0;
      if (sscanf(value.UTF8String, "%d:%d%c", &h, &m, &more) != 2 || h < 0 || h > 23 || m < 0 || m > 59) return fail(@"--at <HH:MM>");
      how[@"at"] = @([NSCalendar.currentCalendar nextDateAfterDate:NSDate.date matchingHour:h minute:m second:0 options:NSCalendarMatchNextTime].timeIntervalSince1970);
    } else {
      return fail([a stringByAppendingString:@": downloads add takes --name <name>, --sum <checksum> and --at <HH:MM>"]);
    }
  }
  if (!what.count) return fail(@"downloads add <ref | url>… [--name <name>] [--sum <checksum>] [--at <HH:MM>]");
  if (what.count > 1 && (how[@"name"] || how[@"sum"])) return fail(@"--name and --sum are for one file at a time");
  if (what.count > 100) return fail(@"a hundred at a time at most");
  [self filesAt:what from:0 found:[NSMutableArray array] name:nil tab:tab done:^(NSArray<NSString*>* urls, NSString* name, NSString* error) {
    if (error) return fail(error);
    for (NSString* url in urls) {
      NSURL* u = [NSURL URLWithString:url];
      // Over a plain connection anybody on the way can swap it, and nobody is here to be asked, as the
      // browser asks the person.
      if ([u.scheme.lowercaseString isEqualToString:@"http"] && !ThisMac(u.host.lowercaseString ?: @"") && !how[@"sum"]) {
        return fail([url stringByAppendingString:@": its connection isn't secure, so the file could be changed on the way. Use its https address, or give its checksum (--sum)"]);
      }
    }
    if (name && !how[@"name"] && urls.count == 1) how[@"name"] = name;
    TsubasaAgentAddDownloads(urls, how, tab, self->_agentName ?: @"an agent", ok, fail);
  }];
}

// The addresses of links and pictures on the page, and those given as such, one after another; and the
// name a link gives its file.
- (void)filesAt:(NSArray<NSString*>*)what from:(NSUInteger)i found:(NSMutableArray<NSString*>*)found name:(NSString*)name tab:(TsubasaTab)tab done:(void (^)(NSArray<NSString*>* urls, NSString* name, NSString* error))done {
  if (i == what.count) return done(found, name, nil);
  NSString *a = what[i], *inner = nil;
  if ([a rangeOfString:@"^(f[0-9]+)?e[0-9]+$" options:NSRegularExpressionSearch].location == NSNotFound) {
    [found addObject:WithScheme(a)];
    return [self filesAt:what from:i + 1 found:found name:name tab:tab done:done];
  }
  if (!tab) return done(nil, nil, @"no page yet: tsubasa open <url>");
  const NSInteger frame = FrameOf(a, &inner);
  NSString* js = [NSString stringWithFormat:@"(() => { const e = __tsA.el(%@); if (!e) return null; const l = e.closest('a[href], area[href]'); "
                                             "return [l ? l.href : e.currentSrc || e.src || '', l && new URL(l.href).origin === location.origin ? l.download || '' : '']; })()", JSONString(inner)];
  __weak TsubasaAgent* weak = self;
  [self script:Call(js) tab:tab frame:frame done:^(id r) {
    TsubasaAgent* me = weak;
    if (!me) return;
    if (![r isKindOfClass:NSArray.class] || [r count] != 2) return done(nil, nil, [a stringByAppendingString:@" is gone (snapshot again)"]);
    NSString *url = [r[0] isKindOfClass:NSString.class] ? r[0] : @"", *its = [r[1] isKindOfClass:NSString.class] ? r[1] : @"";
    if (![url hasPrefix:@"http"]) return done(nil, nil, [NSString stringWithFormat:@"%@ has no address of its own to download: tsubasa download %@ clicks it and waits for the file", a, a]);
    [found addObject:url];
    [me filesAt:what from:i + 1 found:found name:its.length ? its : name tab:tab done:done];
  }];
}

// A new page in the Agents space, in the background: nothing in front of the person changes.
- (void)open:(NSString*)url reply:(void (^)(NSString*))ok fail:(void (^)(NSString*))fail {
  if (!url.length) return fail(@"open <url>");
  url = WithScheme(url);
  const TsubasaTab tab = [self newPage:url];
  if (!tab) return fail(@"the browser didn't open it");
  NSString* name = [self name:tab];
  _last = name;
  [self loaded:tab reply:^(NSString* out) { ok([NSString stringWithFormat:@"%@ %@", name, out]); }];
}

// A page in Peek over what the person is looking at: only for showing them something (they asked
// to see it). The agent can read and use it like its own; it's gone when they close Peek.
- (void)peek:(NSString*)url reply:(void (^)(NSString*))ok fail:(void (^)(NSString*))fail {
  if (!url.length) return fail(@"open --peek <url>");
  url = WithScheme(url);
  TsubasaCore* core = self.host.core;
  std::vector<TsubasaPageInfo> before = [self pages];
  id<TsubasaWindowDelegate> d = self.delegate();
  if ([d respondsToSelector:@selector(tsubasaRestoreURL:partition:)]) {
    [d tsubasaRestoreURL:url partition:0];
  } else {
    [d tsubasaRestoreURL:url];
  }
  TsubasaTab tab = 0;
  for (const TsubasaPageInfo& p : [self pages]) {
    BOOL known = NO;
    for (const TsubasaPageInfo& q : before) known |= q.id == p.id;
    if (!known) tab = p.id;
  }
  if (!tab) return fail(@"the browser didn't open it");
  tsubasa_core_tab_float(core, tab, 1);
  [_own addObject:@(tab)];
  [self.host wake];
  NSString* name = [self name:tab];
  _last = name;
  [self loaded:tab reply:^(NSString* out) { ok([NSString stringWithFormat:@"%@ (in Peek, in front of the person) %@", name, out]); }];
}

// Opens `url` in the Agents space, in the background (an agent's own page, running as if seen).
- (TsubasaTab)newPage:(NSString*)url {
  TsubasaCore* core = self.host.core;
  const uint32_t space = tsubasa_core_agent_space(core);
  std::vector<TsubasaPageInfo> before = [self pages];
  tsubasa_core_next_tab_in(core, space);
  id<TsubasaWindowDelegate> d = self.delegate();
  if ([d respondsToSelector:@selector(tsubasaRestoreURL:partition:)]) {
    [d tsubasaRestoreURL:url partition:0];
  } else {
    [d tsubasaRestoreURL:url];
  }
  TsubasaTab tab = 0;
  for (const TsubasaPageInfo& p : [self pages]) {
    BOOL known = NO;
    for (const TsubasaPageInfo& q : before) known |= q.id == p.id;
    if (!known && p.space == space) tab = p.id;
  }
  // No tab yet: the next one the browser adds mustn't go to the Agents space in its place (an
  // index past the last space is dropped).
  if (!tab) {
    tsubasa_core_next_tab_in(core, UINT32_MAX);
    return 0;
  }
  [_own addObject:@(tab)];
  if ([d respondsToSelector:@selector(tsubasaAgentTab:working:)]) [d tsubasaAgentTab:tab working:YES];
  [self.host wake];
  return tab;
}

// --- Watches (tsubasa_watches.mm keeps them; checks run here) ---

// A watch's rule is a JavaScript expression over `d`, a Document; its value, as text.
static NSString* RuleScript(NSString* rule, NSString* doc) {
  return [NSString stringWithFormat:@"(() => { try { const d = %@; const v = (%@); "
                                    @"return {v: v == null ? '' : String(v).replace(/\\s+/g, ' ').trim().slice(0, 2000)}; } "
                                    @"catch (e) { return {e: String(e && e.message || e)}; } })()",
                                    doc, rule];
}

// The rule on the page as it is now.
- (void)rule:(NSString*)rule onPage:(TsubasaTab)tab done:(void (^)(NSString* value, NSString* error))done {
  [self script:RuleScript(rule, @"document") tab:tab done:^(id r) {
    NSDictionary* o = [r isKindOfClass:NSDictionary.class] ? r : nil;
    if (!o) return done(nil, @"no page");
    if (o[@"e"]) return done(nil, o[@"e"]);
    done(o[@"v"], nil);
  }];
}

// The rule on `url` fetched from `tab` (same site: the person's cookies go with it), parsed but not
// run: no scripts, images or styles. Page scripts here don't wait for promises, so the answer is
// left in the isolated world and read back.
- (void)rule:(NSString*)rule fetch:(NSString*)url from:(TsubasaTab)tab done:(void (^)(NSString* value, NSString* error))done {
  NSString* key = [NSString stringWithFormat:@"__tsW%u", arc4random()];
  NSString* start = [NSString stringWithFormat:
      @"(() => { window.%@ = null; fetch(%@, {credentials: 'include', cache: 'no-store'})"
      @".then(r => r.ok ? r.text() : Promise.reject(new Error('the site answered ' + r.status)))"
      @".then(html => { const parsed = new DOMParser().parseFromString(html, 'text/html'); window.%@ = %@; })"
      @".catch(e => { window.%@ = {e: String(e && e.message || e)}; }); return 1; })()",
      key, JSONString(url), key, RuleScript(rule, @"parsed"), key];
  __weak TsubasaAgent* weak = self;
  [self script:start tab:tab done:^(id started) {
    if (!started) return done(nil, @"no page");
    __block int tries = 0;
    __block void (^poll)(void);
    void (^step)(void) = ^{
      TsubasaAgent* me = weak;
      if (!me) return;
      [me script:[NSString stringWithFormat:@"window.%@", key] tab:tab done:^(id r) {
        NSDictionary* o = [r isKindOfClass:NSDictionary.class] ? r : nil;
        if (!o && ++tries < 150) {
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
          return;
        }
        poll = nil;
        [me script:[NSString stringWithFormat:@"delete window.%@", key] tab:tab done:^(id) {}];
        if (!o) return done(nil, @"the site didn't answer");
        if (o[@"e"]) return done(nil, o[@"e"]);
        done(o[@"v"], nil);
      }];
    };
    poll = [step copy];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
  }];
}

// An awake page from `url`'s site that's open anyway (the person's or an agent's): a fetch from it
// costs no page at all.
- (TsubasaTab)pageOnSiteOf:(NSString*)url {
  NSURL* u = [NSURL URLWithString:url];
  if (!u.host) return 0;
  for (const TsubasaPageInfo& p : [self pages]) {
    if (p.flags & (kTsubasaPageAsleep | kTsubasaPageClosing) || !p.url) continue;
    NSURL* o = [NSURL URLWithString:@(p.url)];
    if ([o.scheme isEqualToString:u.scheme] && [o.host isEqualToString:u.host] && [o.port isEqual:u.port]) return p.id;
  }
  return 0;
}

// One check, out of sight. "fetch": from a page of the site already open, else a tiny page of the
// site (its robots.txt: no scripts, nothing to render) opened, used and closed. "page": the page
// itself loaded in the background (sites that fill in with JavaScript), read, closed.
- (void)check:(NSString*)url rule:(NSString*)rule mode:(NSString*)mode done:(void (^)(NSString* value, NSString* error))done {
  __weak TsubasaAgent* weak = self;
  void (^finish)(TsubasaTab, NSString*, NSString*) = ^(TsubasaTab opened, NSString* v, NSString* e) {
    TsubasaAgent* me = weak;
    if (me && opened) {
      id<TsubasaWindowDelegate> d = me.delegate();
      if ([d respondsToSelector:@selector(tsubasaAgentTab:working:)]) [d tsubasaAgentTab:opened working:NO];
      [d tsubasaCloseTab:opened];
      [me->_own removeObject:@(opened)];
      [me.host wake];
    }
    done(v, e);
  };
  if ([mode isEqualToString:@"fetch"]) {
    if (TsubasaTab tab = [self pageOnSiteOf:url]) {
      return [self rule:rule fetch:url from:tab done:^(NSString* v, NSString* e) { finish(0, v, e); }];
    }
    NSURL* u = [NSURL URLWithString:url];
    NSURLComponents* c = [[NSURLComponents alloc] init];
    c.scheme = u.scheme;
    c.host = u.host;
    c.port = u.port;
    c.path = @"/robots.txt";
    const TsubasaTab helper = [self newPage:c.URL.absoluteString ?: url];
    if (!helper) return done(nil, @"the browser didn't open a page");
    return [self ready:helper done:^{
      TsubasaAgent* me = weak;
      if (!me) return;
      [me rule:rule fetch:url from:helper done:^(NSString* v, NSString* e) { finish(helper, v, e); }];
    }];
  }
  const TsubasaTab page = [self newPage:url];
  if (!page) return done(nil, @"the browser didn't open the page");
  [self ready:page done:^{
    TsubasaAgent* me = weak;
    if (!me) return;
    [me settle:page done:^{
      [me rule:rule onPage:page done:^(NSString* v, NSString* e) { finish(page, v, e); }];
    }];
  }];
}

// The `watch` command: the rule tried on the page now, then on the page fetched (the cheap way);
// the watch is kept with whichever works.
- (void)watch:(TsubasaTab)tab args:(NSArray<NSString*>*)args reply:(void (^)(NSString*))ok fail:(void (^)(NSString*))fail {
  NSString* what = args.count > 0 ? args[0] : nil;
  NSString* rule = args.count > 1 ? args[1] : nil;
  NSString* when = args.count > 2 ? args[2] : @"changes";
  NSString* every = args.count > 3 ? args[3] : @"30m";
  if (!what.length || !rule.length) {
    return fail(@"watch \"<what the person wants to know>\" '<js expression over d, the page's document>' [changes|is <text>|isnt <text>|"
                @"contains <text>|lacks <text>|below <n>|above <n>|judge] [every: 30m]");
  }
  NSString* problem = TsubasaWatchProblem(when, every);
  if (problem) return fail(problem);
  __weak TsubasaAgent* weak = self;
  [self currentURL:tab done:^(NSString* url) {
    if (![url hasPrefix:@"http"]) return fail(@"only web pages can be watched");
    [self rule:rule onPage:tab done:^(NSString* now, NSString* error) {
      if (error) return fail([@"the rule failed on the page: " stringByAppendingString:error]);
      if (!now.length) return fail(@"the rule finds nothing on the page now: it must give the text or number to watch");
      [self rule:rule fetch:url from:tab done:^(NSString* fetched, NSString*) {
        TsubasaAgent* me = weak;
        if (!me) return;
        NSString* mode = [fetched isEqualToString:now] ? @"fetch" : @"page";
        NSString* title = @"";
        for (const TsubasaPageInfo& p : [me pages]) {
          if (p.id == tab && p.title) title = @(p.title);
        }
        NSString* answer = nil;
        NSString* id_ = TsubasaWatchAdd(@{@"url" : url, @"title" : title, @"what" : what, @"rule" : rule, @"when" : when, @"every" : every,
                                          @"mode" : mode, @"value" : now, @"agent" : me->_agentName ?: @"Agent"},
                                        &answer);
        if (!id_) return fail(answer ?: @"couldn't keep the watch");
        ok(answer);
      }];
    }];
  }];
}

// Loaded (past "loading", not about:blank), without a snapshot.
- (void)ready:(TsubasaTab)tab done:(void (^)(void))done {
  __block int tries = 0;
  __weak TsubasaAgent* weak = self;
  __block void (^poll)(void);
  void (^step)(void) = ^{
    TsubasaAgent* me = weak;
    if (!me) return;
    [me script:@"[document.readyState, location.href]"
           tab:tab
          done:^(id r) {
            NSArray* a = [r isKindOfClass:NSArray.class] ? r : nil;
            const BOOL ready = a.count == 2 && ![a[0] isEqual:@"loading"] && ![a[1] isEqual:@"about:blank"];
            if (!ready && ++tries < 300) {
              dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
              return;
            }
            poll = nil;
            done();
          }];
  };
  poll = [step copy];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
}

// Once the page has loaded and settled: its snapshot. Asks the page itself (its document past
// "loading", no longer about:blank), not the strip's loading ring.
- (void)loaded:(TsubasaTab)tab reply:(void (^)(NSString*))reply {
  __block int tries = 0;
  __weak TsubasaAgent* weak = self;
  __block void (^poll)(void);
  void (^step)(void) = ^{
    TsubasaAgent* me = weak;
    if (!me) return;
    [me script:@"[document.readyState, location.href]"
           tab:tab
          done:^(id r) {
            NSArray* a = [r isKindOfClass:NSArray.class] ? r : nil;
            const BOOL ready = a.count == 2 && ![a[0] isEqual:@"loading"] && ![a[1] isEqual:@"about:blank"];
            if (!ready && ++tries < 300) {
              dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
              return;
            }
            poll = nil;
            [me settle:tab
                  done:^{
                    [me fullSnapshot:tab all:NO done:^(NSString* s) { reply(s ?: @"(still loading)"); }];
                  }];
          }];
  };
  poll = [step copy];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), poll);
}

@end

// --- The socket ---

namespace {

struct Server {
  int fd = -1;
  dispatch_source_t accept_source = nil;
  TsubasaAgent* agent = nil;
  NSString* path = nil;
  NSString* dir = nil;  // the profile's folder (Tsubasa's user data)
};
Server* g_server;

// Which agent runs the `tsubasa` that connected: its processes' parents, looked at for a name the
// person would know (Claude Code runs a shell that runs tsubasa); that process and its folder (a
// chat in a terminal is found by them); and whether it's Tsubasa's own chat (a child of this
// process).
struct Caller {
  NSString* name = nil;
  pid_t pid = 0;
  NSString* cwd = nil;
  bool ours = false;
};

Caller CallerOf(int client) {
  Caller c;
  pid_t pid = 0;
  socklen_t len = sizeof pid;
  if (getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) != 0) return c;
  const struct { const char* part; NSString* name; } kKnown[] = {
      {"claude", @"Claude"}, {"codex", @"Codex"}, {"opencode", @"OpenCode"}, {"antigravity", @"Antigravity"},
      {"gemini", @"Gemini"}, {"cursor", @"Cursor"}, {"goose", @"Goose"}, {"aider", @"Aider"},
  };
  const pid_t self = getpid();
  for (int depth = 0; depth < 10 && pid > 1; ++depth) {
    if (pid == self) {
      c.ours = true;
      break;
    }
    if (!c.name) {
      char path[PROC_PIDPATHINFO_MAXSIZE] = {};
      if (proc_pidpath(pid, path, sizeof path) > 0) {
        NSString* lower = @(path).lowercaseString;
        // Tsubasa's own `tsubasa` is in the app (or a dev build); the rest of the path names the agent.
        for (const auto& k : kKnown) {
          if ([lower containsString:@(k.part)]) {
            c.name = k.name;
            c.pid = pid;
            struct proc_vnodepathinfo vpi = {};
            if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, sizeof vpi) == sizeof vpi) c.cwd = @(vpi.pvi_cdir.vip_path);
            break;
          }
        }
      }
    }
    struct proc_bsdinfo info = {};
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info) break;
    pid = static_cast<pid_t>(info.pbi_ppid);
  }
  return c;
}

void Serve(int client) {
  // Only this user's processes.
  uid_t uid;
  gid_t gid;
  if (getpeereid(client, &uid, &gid) != 0 || uid != getuid()) {
    close(client);
    return;
  }
  const Caller caller = CallerOf(client);
  NSString* agentName = caller.name;
  // An agent in a terminal using the browser: its chat goes in Tsubasa's list of agent chats.
  if (caller.name && !caller.ours && caller.cwd) {
    NSString* name = caller.name;
    NSString* cwd = caller.cwd;
    const pid_t agentPid = caller.pid;
    dispatch_async(dispatch_get_main_queue(), ^{ TsubasaAgentChatsNoteTerminal(name, agentPid, cwd); });
  }
  dispatch_queue_t q = dispatch_queue_create("tsubasa.agent.client", DISPATCH_QUEUE_SERIAL);
  dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, client, 0, q);
  NSMutableData* buffer = [NSMutableData data];
  dispatch_source_set_event_handler(src, ^{
    char chunk[16384];
    const ssize_t n = read(client, chunk, sizeof chunk);
    if (n <= 0) {
      dispatch_source_cancel(src);
      return;
    }
    [buffer appendBytes:chunk length:n];
    for (;;) {
      const char* bytes = static_cast<const char*>(buffer.bytes);
      const void* nl = memchr(bytes, '\n', buffer.length);
      if (!nl) break;
      const NSUInteger len = static_cast<const char*>(nl) - bytes;
      NSData* line = [buffer subdataWithRange:NSMakeRange(0, len)];
      [buffer replaceBytesInRange:NSMakeRange(0, len + 1) withBytes:nullptr length:0];
      NSDictionary* req = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
      id rid = [req isKindOfClass:NSDictionary.class] ? req[@"id"] : nil;
      void (^send)(NSDictionary*) = ^(NSDictionary* reply) {
        NSMutableDictionary* r = [reply mutableCopy];
        if (rid) r[@"id"] = rid;
        NSMutableData* out = [[NSJSONSerialization dataWithJSONObject:r options:0 error:nil] mutableCopy];
        [out appendBytes:"\n" length:1];
        dispatch_async(q, ^{ (void)write(client, out.bytes, out.length); });
      };
      if (![req isKindOfClass:NSDictionary.class]) {
        send(@{@"ok" : @NO, @"error" : @"not JSON"});
        continue;
      }
      if (agentName) {
        NSMutableDictionary* named = [req mutableCopy];
        named[@"_agent"] = agentName;
        req = named;
      }
      dispatch_async(dispatch_get_main_queue(), ^{
        if (g_server) [g_server->agent run:req reply:send];
      });
    }
  });
  dispatch_source_set_cancel_handler(src, ^{ close(client); });
  dispatch_resume(src);
}

}  // namespace

NSString* TsubasaAgentGrant(TsubasaTab tab) {
  if (!g_server) return nil;
  [g_server->agent grant:tab];
  return [g_server->agent name:tab];
}

void TsubasaAgentWatchCheck(NSString* url, NSString* rule, NSString* mode, void (^done)(NSString* _Nullable value, NSString* _Nullable error)) {
  if (!g_server) return done(nil, @"agents aren't running");
  [g_server->agent check:url rule:rule mode:mode done:done];
}

TsubasaTab TsubasaAgentAdopt(TsubasaTab tab, TsubasaTab opener) {
  return g_server ? [g_server->agent adopt:tab opener:opener] : 0;
}

void TsubasaAgentProtocolEvent(TsubasaTab tab, NSString* method, NSDictionary* params) {
  if (g_server) [g_server->agent protocolEvent:method params:params tab:tab];
}

NSString* TsubasaAgentName(TsubasaTab tab) {
  return g_server ? [g_server->agent name:tab] : nil;
}

void TsubasaAgentRevoke(TsubasaTab tab) {
  if (g_server) [g_server->agent revoke:tab];
}

NSString* TsubasaAgentDataDir(void) {
  return g_server ? g_server->dir : nil;
}

NSString* TsubasaAgentSocketPath(void) {
  return g_server ? g_server->path : nil;
}

void TsubasaStartAgents(NSString* dir, id<TsubasaViewsHost> host, id<TsubasaWindowDelegate> (^delegate)(void), NSWindow* (^window)(void)) {
  if (g_server) return;
  // TSUBASA_AGENT_SOCKET: somewhere else (a socket's path is at most 103 bytes).
  const char* env = getenv("TSUBASA_AGENT_SOCKET");
  NSString* path = env ? @(env) : [dir stringByAppendingPathComponent:@"agent.sock"];
  sockaddr_un addr = {};
  addr.sun_family = AF_UNIX;
  if (path.length >= sizeof addr.sun_path) return;
  strlcpy(addr.sun_path, path.fileSystemRepresentation, sizeof addr.sun_path);
  unlink(addr.sun_path);
  const int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) return;
  const mode_t old = umask(077);  // owner-only from the start
  const int bound = bind(fd, reinterpret_cast<sockaddr*>(&addr), sizeof addr);
  umask(old);
  if (bound != 0 || listen(fd, 8) != 0) {
    close(fd);
    return;
  }
  chmod(addr.sun_path, 0600);
  g_server = new Server();
  g_server->fd = fd;
  g_server->path = path;
  g_server->dir = dir;
  g_server->agent = [[TsubasaAgent alloc] init];
  g_server->agent.host = host;
  g_server->agent.delegate = delegate;
  g_server->agent.window = window;
  g_server->accept_source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
  dispatch_source_set_event_handler(g_server->accept_source, ^{
    const int client = accept(fd, nullptr, nullptr);
    if (client >= 0) Serve(client);
  });
  dispatch_resume(g_server->accept_source);
  if (getenv("TSUBASA_DEBUG_AGENT")) fprintf(stderr, "tsubasa: agents at %s\n", path.fileSystemRepresentation);
}
