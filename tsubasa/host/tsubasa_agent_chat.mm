// ⌘T's Ask an agent: a chat in the command panel's place, in its glass. The person's own coding
// agent (Claude Code, on their own sign-in) runs in the background with only what Settings › Agents
// allows, driving the browser through `tsubasa`.
//
//  - The question field takes pages as chips (favicon and title): ⌘L's page is already in it; @
//    finds any other page, and asks right there before a page that isn't shared goes in. ⌫ takes a
//    chip out like a character.
//  - The answer is rendered Markdown. The agent's steps stay folded away (a "6 steps" line opens
//    them; Show steps in the footer keeps them open).
//  - Once the agent is on a page the chat gets out of the way (it fades); its capsule left of the
//    bar's right group says what it's doing, turns orange when it needs the person and shows Done;
//    a click opens the chat again.
//  - Follow-ups go to the same conversation (resumed); each message names its pages again, so the
//    agent never guesses which of the person's pages is meant.

#import <AppKit/AppKit.h>

#include <algorithm>
#include <vector>

#include "tsubasa_core.h"
#include "tsubasa_style.h"
#include "tsubasa_views.h"

namespace {

const CGFloat kRadius = 34, kRowMin = 62, kFooterH = 34, kTextX = 58, kPickRowH = 44;
NSString* const kName = @"Claude";

NSColor* White(CGFloat a) {
  return [NSColor colorWithWhite:1 alpha:a];
}
NSColor* Violet(CGFloat a) {
  return [NSColor colorWithSRGBRed:0.68 green:0.58 blue:1 alpha:a];
}
NSColor* Orange(CGFloat a) {
  return [NSColor colorWithSRGBRed:1 green:0.64 blue:0.24 alpha:a];
}

NSString* ClaudePath() {
  // Tests: a stand-in that answers as Claude Code does.
  if (const char* stand_in = getenv("TSUBASA_AGENT_CLAUDE")) return @(stand_in);
  for (NSString* p in @[ [NSHomeDirectory() stringByAppendingPathComponent:@".local/bin/claude"], @"/opt/homebrew/bin/claude",
                          @"/usr/local/bin/claude" ]) {
    if ([NSFileManager.defaultManager isExecutableFileAtPath:p]) return p;
  }
  return nil;
}

NSString* Str(const char* s) {
  return s ? @(s) : @"";
}

// --- What the agent is doing, in words ---

NSString* Unquote(NSString* s) {
  s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if (s.length >= 2 && ([s hasPrefix:@"'"] || [s hasPrefix:@"\""]) && [s characterAtIndex:s.length - 1] == [s characterAtIndex:0]) {
    return [s substringWithRange:NSMakeRange(1, s.length - 2)];
  }
  return s;
}

NSString* HostOf(NSString* url) {
  NSString* u = Unquote(url);
  if (![u containsString:@"://"]) u = [@"https://" stringByAppendingString:u];
  NSString* host = [NSURL URLWithString:u].host;
  if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
  return host.length ? host : Unquote(url);
}

// One `tsubasa` command ("click e12", "-t t3 open https://…") as a person would say it.
NSString* CommandWords(NSString* command) {
  NSMutableArray<NSString*>* words = [[command componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] mutableCopy];
  [words removeObject:@""];
  // Flags (-t t3, --json) aren't the verb.
  while (words.count && [words[0] hasPrefix:@"-"]) {
    [words removeObjectAtIndex:0];
    if (words.count && ![words[0] hasPrefix:@"-"] && words.count > 1) [words removeObjectAtIndex:0];
  }
  if (!words.count) return @"Working";
  NSString* verb = words[0].lowercaseString;
  NSString* rest = words.count > 1 ? [[words subarrayWithRange:NSMakeRange(1, words.count - 1)] componentsJoinedByString:@" "] : @"";
  if ([verb isEqualToString:@"open"] || [verb isEqualToString:@"go"]) {
    return rest.length ? [NSString stringWithFormat:@"Opening %@", HostOf(words[1])] : @"Opening a page";
  }
  NSDictionary* plain = @{
    @"snapshot" : @"Reading the page", @"click" : @"Clicking", @"dblclick" : @"Double-clicking", @"hover" : @"Pointing",
    @"fill" : @"Filling in a field", @"type" : @"Typing", @"select" : @"Choosing an option", @"scroll" : @"Scrolling",
    @"text" : @"Reading", @"eval" : @"Running a script on the page", @"back" : @"Going back", @"forward" : @"Going forward",
    @"reload" : @"Reloading", @"shot" : @"Looking at the page", @"screenshot" : @"Looking at the page",
    @"tabs" : @"Looking at the pages it may use", @"close" : @"Closing its page", @"handoff" : @"Waiting for you",
    @"mine" : @"Asking for your page", @"wait" : @"Waiting for the page", @"show" : @"Showing you its page",
  };
  if ([verb isEqualToString:@"press"]) return rest.length ? [NSString stringWithFormat:@"Pressing %@", Unquote(rest)] : @"Pressing a key";
  if ([verb isEqualToString:@"run"]) {
    NSArray* parts = [Unquote(rest) componentsSeparatedByString:@";"];
    NSMutableArray* real = [NSMutableArray array];
    for (NSString* p in parts) {
      if ([p stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) [real addObject:p];
    }
    if (!real.count) return @"Working";
    NSString* first = CommandWords(real[0]);
    return real.count > 1 ? [NSString stringWithFormat:@"%@, then %lu more", first, static_cast<unsigned long>(real.count - 1)] : first;
  }
  return plain[verb] ?: [verb.capitalizedString stringByAppendingString:@"…"];
}

// A tool call from the stream, in words (a Bash call running `tsubasa`, or another tool).
NSString* StepWords(NSDictionary* block) {
  NSString* tool = block[@"name"];
  NSString* cmd = block[@"input"][@"command"];
  if ([cmd isKindOfClass:NSString.class]) {
    NSString* c = [cmd stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([c hasPrefix:@"tsubasa "]) return CommandWords([c substringFromIndex:8]);
    return @"Running a command";
  }
  if ([tool isEqualToString:@"Read"]) return @"Reading a file";
  if ([tool isEqualToString:@"Grep"] || [tool isEqualToString:@"Glob"]) return @"Looking through files";
  if ([tool isEqualToString:@"Write"] || [tool isEqualToString:@"Edit"]) return @"Changing a file";
  return tool.length ? tool : @"Working";
}

// Whether a step is the agent on a page (the chat gets out of the way then).
BOOL StepUsesPage(NSDictionary* block) {
  NSString* cmd = block[@"input"][@"command"];
  if (![cmd isKindOfClass:NSString.class]) return NO;
  NSString* c = [cmd stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (![c hasPrefix:@"tsubasa "]) return NO;
  for (NSString* quiet in @[ @"tsubasa tabs", @"tsubasa skill", @"tsubasa mine", @"tsubasa --help", @"tsubasa help" ]) {
    if ([c hasPrefix:quiet]) return NO;
  }
  return YES;
}

// --- Markdown ---

NSFont* Bold(NSFont* f, NSFontWeight w) {
  NSFontDescriptor* d = [f.fontDescriptor fontDescriptorByAddingAttributes:@{NSFontTraitsAttribute : @{NSFontWeightTrait : @(w)}}];
  return [NSFont fontWithDescriptor:d size:f.pointSize] ?: f;
}

NSFont* Italic(NSFont* f) {
  return [NSFontManager.sharedFontManager convertFont:f toHaveTrait:NSItalicFontMask] ?: f;
}

// The agent's Markdown as text to show: headings, lists (nested, numbered), quotes, code blocks,
// tables (a row a line), rules, and inline bold, italic, code, strikethrough and links.
NSAttributedString* RenderMarkdown(NSString* md, CGFloat size) {
  NSFont* body = [NSFont systemFontOfSize:size];
  NSColor* ink = White(0.9);
  NSMutableParagraphStyle* plainPara = [[NSMutableParagraphStyle alloc] init];
  plainPara.lineSpacing = 2;
  plainPara.paragraphSpacing = 8;
  NSDictionary* base = @{NSFontAttributeName : body, NSForegroundColorAttributeName : ink, NSParagraphStyleAttributeName : plainPara};
  NSAttributedStringMarkdownParsingOptions* o = [[NSAttributedStringMarkdownParsingOptions alloc] init];
  o.interpretedSyntax = NSAttributedStringMarkdownInterpretedSyntaxFull;
  o.failurePolicy = NSAttributedStringMarkdownParsingFailureReturnPartiallyParsedIfPossible;
  NSAttributedString* src = [[NSAttributedString alloc] initWithMarkdownString:md options:o baseURL:nil error:nil];
  if (!src.length) return [[NSAttributedString alloc] initWithString:md attributes:base];
  NSMutableAttributedString* out = [[NSMutableAttributedString alloc] init];
  __block NSInteger lastBlock = NSIntegerMin, lastItem = NSIntegerMin, lastRow = NSIntegerMin;
  [src enumerateAttribute:NSPresentationIntentAttributeName
                  inRange:NSMakeRange(0, src.length)
                  options:0
               usingBlock:^(NSPresentationIntent* intent, NSRange range, BOOL*) {
                 NSInteger header = 0, depth = 0, row = NSIntegerMin;
                 BOOL code = NO, quote = NO, rule = NO, cell = NO, ordered = NO;
                 NSPresentationIntent* item = nil;
                 for (NSPresentationIntent* i = intent; i; i = i.parentIntent) {
                   switch (i.intentKind) {
                     case NSPresentationIntentKindHeader: header = i.headerLevel; break;
                     case NSPresentationIntentKindCodeBlock: code = YES; break;
                     case NSPresentationIntentKindBlockQuote: quote = YES; break;
                     case NSPresentationIntentKindThematicBreak: rule = YES; break;
                     case NSPresentationIntentKindTableCell: cell = YES; break;
                     case NSPresentationIntentKindTableRow:
                     case NSPresentationIntentKindTableHeaderRow: row = i.identity; break;
                     case NSPresentationIntentKindListItem:
                       if (!item) item = i;
                       break;
                     case NSPresentationIntentKindOrderedList:
                       ++depth;
                       if (item && item.parentIntent == i) ordered = YES;
                       break;
                     case NSPresentationIntentKindUnorderedList: ++depth; break;
                     default: break;
                   }
                 }
                 const NSInteger block = intent ? intent.identity : NSIntegerMin + 1;
                 NSMutableParagraphStyle* para = [plainPara mutableCopy];
                 NSFont* font = body;
                 NSColor* color = ink;
                 if (header) {
                   font = [NSFont systemFontOfSize:size + std::max<CGFloat>(0, 7 - 2 * header) weight:header <= 2 ? NSFontWeightBold : NSFontWeightSemibold];
                   para.paragraphSpacingBefore = 4;
                   para.paragraphSpacing = 6;
                   color = White(0.97);
                 }
                 if (code) {
                   font = [NSFont monospacedSystemFontOfSize:size - 1.5 weight:NSFontWeightRegular];
                   color = White(0.86);
                   NSTextBlock* box = [[NSTextBlock alloc] init];
                   box.backgroundColor = White(0.1);
                   [box setWidth:10 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding];
                   [box setWidth:2 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin edge:NSMinYEdge];
                   [box setWidth:6 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockMargin edge:NSMaxYEdge];
                   para.textBlocks = @[ box ];
                   para.lineSpacing = 1;
                   para.paragraphSpacing = 0;
                 }
                 if (quote) {
                   color = White(0.62);
                   para.firstLineHeadIndent = para.headIndent = 14;
                 }
                 if (depth) {
                   const CGFloat indent = 20 * depth;
                   para.headIndent = indent;
                   para.firstLineHeadIndent = indent;
                   para.tabStops = @[ [[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:indent options:@{}] ];
                   para.defaultTabInterval = indent;
                   para.paragraphSpacing = 4;
                 }
                 if (block != lastBlock) {
                   if (out.length) {
                     // Cells of one row share a line.
                     NSString* sep = cell && row == lastRow ? @"   " : @"\n";
                     [out appendAttributedString:[[NSAttributedString alloc] initWithString:sep attributes:base]];
                   }
                   if (item && item.identity != lastItem) {
                     para.firstLineHeadIndent = 20 * depth - (ordered ? 20 : 14);
                     NSString* mark = ordered ? [NSString stringWithFormat:@"%ld.\t", static_cast<long>(item.ordinal)] : @"•\t";
                     [out appendAttributedString:[[NSAttributedString alloc]
                                                     initWithString:mark
                                                         attributes:@{NSFontAttributeName : body,
                                                                      NSForegroundColorAttributeName : ordered ? White(0.6) : Violet(0.95),
                                                                      NSParagraphStyleAttributeName : para}]];
                     lastItem = item.identity;
                   }
                   lastBlock = block;
                   lastRow = row;
                 }
                 if (rule) {
                   NSMutableParagraphStyle* centred = [para mutableCopy];
                   centred.alignment = NSTextAlignmentCenter;
                   [out appendAttributedString:[[NSAttributedString alloc]
                                                   initWithString:@"· · ·"
                                                       attributes:@{NSFontAttributeName : body, NSForegroundColorAttributeName : White(0.35),
                                                                    NSParagraphStyleAttributeName : centred}]];
                   return;
                 }
                 NSString* text = [src.string substringWithRange:range];
                 // A code block's text ends with its newline (the next block adds one).
                 NSUInteger len = range.length;
                 if (code) {
                   while (len && [text characterAtIndex:len - 1] == '\n') --len;
                 }
                 [src enumerateAttributesInRange:NSMakeRange(range.location, len)
                                         options:0
                                      usingBlock:^(NSDictionary* attrs, NSRange r, BOOL*) {
                                        NSFont* f = font;
                                        NSMutableDictionary* a = [@{NSForegroundColorAttributeName : color, NSParagraphStyleAttributeName : para} mutableCopy];
                                        const NSUInteger inl = [attrs[NSInlinePresentationIntentAttributeName] unsignedIntegerValue];
                                        if (inl & NSInlinePresentationIntentStronglyEmphasized) f = Bold(f, NSFontWeightSemibold);
                                        if (inl & NSInlinePresentationIntentEmphasized) f = Italic(f);
                                        if (inl & NSInlinePresentationIntentCode) {
                                          f = [NSFont monospacedSystemFontOfSize:f.pointSize - 1 weight:NSFontWeightRegular];
                                          a[NSBackgroundColorAttributeName] = White(0.1);
                                          a[NSForegroundColorAttributeName] = White(0.95);
                                        }
                                        if (inl & NSInlinePresentationIntentStrikethrough) a[NSStrikethroughStyleAttributeName] = @(NSUnderlineStyleSingle);
                                        if (id link = attrs[NSLinkAttributeName]) a[NSLinkAttributeName] = link;
                                        a[NSFontAttributeName] = f;
                                        [out appendAttributedString:[[NSAttributedString alloc] initWithString:[src.string substringWithRange:r] attributes:a]];
                                      }];
               }];
  return out;
}

// --- Saved chats ---

// Where the chats are kept: <Tsubasa's user data>/Agent chats (one JSON file a chat made in Tsubasa,
// and terminal.json: agents in a terminal that used the browser, by process and folder).
NSString* ChatsDir() {
  NSString* base = TsubasaAgentDataDir() ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Tsubasa"];
  NSString* dir = [base stringByAppendingPathComponent:@"Agent chats"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  return dir;
}

id ReadJSONFile(NSString* path) {
  NSData* d = [NSData dataWithContentsOfFile:path];
  return d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
}

void WriteJSONFile(NSString* path, id json) {
  NSData* d = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
  if (d) [d writeToFile:path atomically:YES];
}

// Claude Code's folder for a project's transcripts: its path with everything but letters and
// digits made "-".
NSString* ClaudeProjectDir(NSString* cwd) {
  NSMutableString* enc = [NSMutableString string];
  for (NSUInteger i = 0; i < cwd.length; ++i) {
    const unichar c = [cwd characterAtIndex:i];
    [enc appendString:(c < 128 && isalnum(c)) ? [NSString stringWithCharacters:&c length:1] : @"-"];
  }
  return [[NSHomeDirectory() stringByAppendingPathComponent:@".claude/projects"] stringByAppendingPathComponent:enc];
}

// The person's words from a transcript's user line (nil: a tool's result, a command's output, a
// reminder, not something they typed).
NSString* PersonText(NSDictionary* message) {
  id content = message[@"content"];
  NSString* text = nil;
  if ([content isKindOfClass:NSString.class]) {
    text = content;
  } else if ([content isKindOfClass:NSArray.class]) {
    NSMutableArray* parts = [NSMutableArray array];
    for (NSDictionary* b in content) {
      if (![b isKindOfClass:NSDictionary.class]) continue;
      if ([b[@"type"] isEqualToString:@"tool_result"]) return nil;
      if ([b[@"type"] isEqualToString:@"text"] && [b[@"text"] isKindOfClass:NSString.class]) [parts addObject:b[@"text"]];
    }
    text = [parts componentsJoinedByString:@"\n"];
  }
  text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (!text.length || [text hasPrefix:@"<"] || [text hasPrefix:@"Caveat:"] || [text hasPrefix:@"[Request interrupted"]) return nil;
  // A message from Tsubasa's chat: its pages' note isn't the person's words.
  for (NSString* note in @[ @"[The person is in their space", @"[This message is about", @"[Pages for this message", @"[No page given" ]) {
    if (![text hasPrefix:note]) continue;
    const NSRange end = [text rangeOfString:@"]\n\n"];
    if (end.location != NSNotFound) text = [text substringFromIndex:NSMaxRange(end)];
  }
  return text;
}

// A Claude Code transcript (JSON lines) as the chat's turns: the person's messages, each with the
// agent's steps and words after it. `title`: its summary, else the first message.
NSArray<NSMutableDictionary*>* TurnsFromTranscript(NSString* path, NSString** title) {
  NSString* all = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  NSMutableArray* turns = [NSMutableArray array];
  NSString* summary = nil;
  for (NSString* line in [all componentsSeparatedByString:@"\n"]) {
    if (!line.length) continue;
    NSDictionary* d = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![d isKindOfClass:NSDictionary.class] || [d[@"isSidechain"] boolValue] || [d[@"isMeta"] boolValue]) continue;
    NSString* type = d[@"type"];
    if ([type isEqualToString:@"summary"] && [d[@"summary"] isKindOfClass:NSString.class]) {
      summary = d[@"summary"];
    } else if ([type isEqualToString:@"user"] && [d[@"message"] isKindOfClass:NSDictionary.class]) {
      NSString* text = PersonText(d[@"message"]);
      if (!text) {
        // A step that failed: noted on it.
        id content = d[@"message"][@"content"];
        if ([content isKindOfClass:NSArray.class] && turns.count) {
          for (NSDictionary* b in content) {
            if (![b isKindOfClass:NSDictionary.class] || ![b[@"is_error"] boolValue]) continue;
            for (NSMutableDictionary* it in [turns.lastObject objectForKey:@"items"]) {
              if ([it[@"id"] isEqual:b[@"tool_use_id"]]) it[@"failed"] = @"didn't work";
            }
          }
        }
        continue;
      }
      [turns addObject:[@{@"q" : [[NSAttributedString alloc] initWithString:text], @"items" : [NSMutableArray array], @"state" : @"done"} mutableCopy]];
    } else if ([type isEqualToString:@"assistant"] && turns.count) {
      NSMutableArray* items = [turns.lastObject objectForKey:@"items"];
      id content = d[@"message"][@"content"];
      if (![content isKindOfClass:NSArray.class]) continue;
      for (NSDictionary* b in content) {
        if (![b isKindOfClass:NSDictionary.class]) continue;
        if ([b[@"type"] isEqualToString:@"text"] && [b[@"text"] length]) {
          [items addObject:[@{@"kind" : @"text", @"text" : b[@"text"]} mutableCopy]];
        } else if ([b[@"type"] isEqualToString:@"tool_use"]) {
          NSString* cmd = [b[@"input"] isKindOfClass:NSDictionary.class] ? b[@"input"][@"command"] : nil;
          if (![cmd isKindOfClass:NSString.class]) cmd = b[@"name"] ?: @"";
          if ([cmd hasPrefix:@"tsubasa "]) cmd = [cmd substringFromIndex:8];
          if (cmd.length > 200) cmd = [[cmd substringToIndex:199] stringByAppendingString:@"…"];
          [items addObject:[@{@"kind" : @"step", @"text" : cmd, @"words" : StepWords(b), @"id" : b[@"id"] ?: @""} mutableCopy]];
        }
      }
    }
  }
  if (title) {
    NSString* first = turns.count ? [turns.firstObject[@"q"] string] : nil;
    *title = summary ?: first ?: @"A chat";
  }
  return turns;
}

// "2 min ago", "yesterday"…
NSString* WhenText(double seconds) {
  static NSRelativeDateTimeFormatter* f;
  if (!f) {
    f = [[NSRelativeDateTimeFormatter alloc] init];
    f.unitsStyle = NSRelativeDateTimeFormatterUnitsStyleShort;
    f.dateTimeStyle = NSRelativeDateTimeFormatterStyleNamed;
  }
  if (NSDate.date.timeIntervalSince1970 - seconds < 60) return @"just now";
  return [f localizedStringForDate:[NSDate dateWithTimeIntervalSince1970:seconds] relativeToDate:NSDate.date];
}

// --- Chips ---

void DrawFavicon(NSImage* icon, NSString* letter, NSColor* tint, NSRect r) {
  if (icon) {
    [icon drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    return;
  }
  NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4];
  [(tint ?: White(0.3)) setFill];
  [p fill];
  NSDictionary* a = @{NSFontAttributeName : [NSFont systemFontOfSize:r.size.height * 0.62 weight:NSFontWeightBold],
                      NSForegroundColorAttributeName : NSColor.whiteColor};
  const NSSize s = [letter sizeWithAttributes:a];
  [letter drawAtPoint:NSMakePoint(NSMidX(r) - s.width / 2, NSMidY(r) - s.height / 2) withAttributes:a];
}

}  // namespace

// A page in the question field (or in a question already asked): a rounded violet chip with the
// page's favicon and title. It's one character of the text, so ⌫ takes it out.
@interface TsubasaChipCell : NSTextAttachmentCell
@property TsubasaTab tab;
@property(copy) NSString* chipTitle;
@property(strong, nullable) NSImage* icon;
@property(copy) NSString* letter;
@property(strong, nullable) NSColor* tint;
@property(strong) NSFont* chipFont;  // the text it sits in
@end

@implementation TsubasaChipCell
- (NSDictionary*)titleAttributes {
  return @{NSFontAttributeName : [NSFont systemFontOfSize:std::min<CGFloat>(14, self.chipFont.pointSize - 1) weight:NSFontWeightMedium],
           NSForegroundColorAttributeName : White(0.95)};
}
- (CGFloat)height {
  return std::round(self.chipFont.pointSize * 1.3);
}
- (NSSize)cellSize {
  const CGFloat tw = std::min<CGFloat>(220, std::ceil([self.chipTitle sizeWithAttributes:[self titleAttributes]].width));
  return NSMakeSize(8 + 15 + 6 + tw + 10 + 3, [self height]);
}
- (NSPoint)cellBaselineOffset {
  // Centred on the text's capitals.
  return NSMakePoint(0, -std::round(([self height] - self.chipFont.capHeight) / 2));
}
- (BOOL)wantsToTrackMouse {
  return NO;
}
- (void)drawWithFrame:(NSRect)frame inView:(NSView*)view {
  const NSRect r = NSMakeRect(NSMinX(frame) + 1.5, NSMinY(frame), frame.size.width - 3, frame.size.height);
  NSBezierPath* p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:r.size.height * 0.3 yRadius:r.size.height * 0.3];
  [Violet(0.24) setFill];
  [p fill];
  p.lineWidth = 0.75;
  [Violet(0.6) setStroke];
  [p stroke];
  const NSRect icon = NSMakeRect(NSMinX(r) + 7, NSMidY(r) - 7.5, 15, 15);
  DrawFavicon(self.icon, self.letter ?: @"", self.tint, icon);
  NSDictionary* a = [self titleAttributes];
  const CGFloat th = [@"A" sizeWithAttributes:a].height;
  NSMutableParagraphStyle* para = [[NSMutableParagraphStyle alloc] init];
  para.lineBreakMode = NSLineBreakByTruncatingTail;
  NSMutableDictionary* ta = [a mutableCopy];
  ta[NSParagraphStyleAttributeName] = para;
  [self.chipTitle drawWithRect:NSMakeRect(NSMaxX(icon) + 6, NSMidY(r) - th / 2, NSMaxX(r) - NSMaxX(icon) - 6 - 8, th)
                   options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
                attributes:ta];
}
- (void)drawWithFrame:(NSRect)frame inView:(NSView*)view characterIndex:(NSUInteger)i layoutManager:(NSLayoutManager*)lm {
  [self drawWithFrame:frame inView:view];
}
@end

// The question field: chips and text; pastes plain text only; its own placeholder.
@interface TsubasaChatInput : NSTextView
@property(copy) NSString* placeholder;
@end

@implementation TsubasaChatInput
- (NSArray<NSPasteboardType>*)readablePasteboardTypes {
  return @[ NSPasteboardTypeString ];
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (void)drawRect:(NSRect)dirty {
  [super drawRect:dirty];
  if (self.textStorage.length || !self.placeholder) return;
  NSDictionary* a = @{NSFontAttributeName : self.font ?: [NSFont systemFontOfSize:19], NSForegroundColorAttributeName : White(0.36)};
  [self.placeholder drawAtPoint:NSMakePoint(self.textContainerInset.width + self.textContainer.lineFragmentPadding, self.textContainerInset.height)
                 withAttributes:a];
}
@end

@interface TsubasaChatScrim : NSView
@property(copy) void (^onClick)(void);
@end

@implementation TsubasaChatScrim
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent*)event {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (void)drawRect:(NSRect)dirty {
  NSGradient* g = [[NSGradient alloc] initWithColorsAndLocations:[NSColor colorWithWhite:0 alpha:0.10], 0.0,
                                                                 [NSColor colorWithWhite:0 alpha:0.28], 0.6,
                                                                 [NSColor colorWithWhite:0 alpha:0.42], 1.0, nil];
  [g drawInRect:self.bounds relativeCenterPosition:NSMakePoint(0, 0.25)];
}
- (void)mouseDown:(NSEvent*)event {
  if (self.onClick) self.onClick();
}
@end

@interface TsubasaChatFlipped : TsubasaPassView
@end
@implementation TsubasaChatFlipped
@end

NSImage* TsubasaAgentStarImage(CGFloat size) {
  NSImage* image = [NSImage imageWithSize:NSMakeSize(size, size)
                                  flipped:NO
                           drawingHandler:^BOOL(NSRect rect) {
                             const CGFloat c = size / 2, R = size / 2 * 0.98, k = R * 0.13;
                             const NSPoint tips[4] = {{c, c + R}, {c + R, c}, {c, c - R}, {c - R, c}};
                             const NSPoint waists[4] = {{c + k, c + k}, {c + k, c - k}, {c - k, c - k}, {c - k, c + k}};
                             NSBezierPath* p = [NSBezierPath bezierPath];
                             [p moveToPoint:tips[0]];
                             for (int i = 0; i < 4; ++i) {
                               const NSPoint a = tips[i], b = tips[(i + 1) % 4], q = waists[i];
                               // The quadratic through the waist, as a cubic.
                               [p curveToPoint:b
                                 controlPoint1:NSMakePoint(a.x + 2.0 / 3 * (q.x - a.x), a.y + 2.0 / 3 * (q.y - a.y))
                                 controlPoint2:NSMakePoint(b.x + 2.0 / 3 * (q.x - b.x), b.y + 2.0 / 3 * (q.y - b.y))];
                             }
                             [p closePath];
                             [NSColor.blackColor setFill];
                             [p fill];
                             return YES;
                           }];
  [image setTemplate:YES];
  return image;
}

NSImageView* TsubasaAgentStarView(CGFloat size, NSColor* tint) {
  NSImageView* v = [NSImageView imageViewWithImage:TsubasaAgentStarImage(size)];
  v.frame = NSMakeRect(0, 0, size, size);
  v.imageScaling = NSImageScaleNone;
  v.contentTintColor = tint;
  return v;
}

// --- The chat ---

@interface TsubasaAgentChat : NSObject <NSTextViewDelegate>
@property(readonly) BOOL shown;
@property(readonly) BOOL running;
@property(readonly) BOOL minimized;
- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host;
@end

@implementation TsubasaAgentChat {
  __weak NSView* _root;
  __weak id<TsubasaViewsHost> _host;
  NSVisualEffectView* _blur;
  TsubasaChatScrim* _scrim;
  NSView* _panel;
  TsubasaPassView* _content;
  CAGradientLayer* _shade;
  NSImageView* _star;
  NSScrollView* _inputScroll;
  TsubasaChatInput* _input;
  NSBox* _rule;
  NSScrollView* _scroll;
  TsubasaChatFlipped* _doc;
  TsubasaPassView* _footer;
  TsubasaChatFlipped* _picker;
  // The picker: pages matching what follows @, the one chosen, and a page waiting for a yes.
  NSArray<NSDictionary*>* _matches;
  NSUInteger _pick;
  NSRange _atRange;
  NSDictionary* _asking;
  // The conversation.
  NSMutableArray<NSMutableDictionary*>* _turns;
  NSString* _session;
  NSMutableOrderedSet<NSNumber*>* _pages;  // every page given in this chat (granted while it runs)
  NSMutableSet<NSNumber*>* _allowed;       // pages the person said yes to here
  BOOL _showSteps;
  NSDate* _lastActivity;
  // The run.
  NSTask* _task;
  NSMutableData* _buffer;
  NSString* _step;          // what it's doing now, in words
  BOOL _movedAside;         // this turn already got out of the way once
  void (^_needsAnswer)(uint32_t);
  BOOL _unseen;             // finished while minimized
  NSView* _note;            // a card over the capsule: the answer is ready, or the agent needs the person
  NSUInteger _noteToken;
  // Saved: this chat's file name, where it runs (a terminal chat carries on in its own folder), and
  // where it began (@"tsubasa" or @"terminal").
  NSString* _chatId;
  NSString* _cwd;
  NSString* _origin;
  // The list of chats (instead of the conversation): the chats, the one chosen, what the field
  // held before (back on Esc).
  BOOL _listing;
  NSArray<NSDictionary*>* _list;
  NSUInteger _listSel;
  NSAttributedString* _draft;
  NSUInteger _listToken;
  NSUInteger _token;
  BOOL _watching;
  __weak NSWindow* _watched;
}

- (instancetype)initWithRoot:(NSView*)root host:(id<TsubasaViewsHost>)host {
  if (!(self = [super init])) return nil;
  _root = root;
  _host = host;
  _turns = [NSMutableArray array];
  _pages = [NSMutableOrderedSet orderedSet];
  _allowed = [NSMutableSet set];
  __weak TsubasaAgentChat* weak = self;

  _blur = [[NSVisualEffectView alloc] initWithFrame:root.bounds];
  _blur.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  _blur.material = NSVisualEffectMaterialFullScreenUI;
  _blur.state = NSVisualEffectStateActive;
  _blur.wantsLayer = YES;
  _blur.alphaValue = 0;
  _blur.hidden = YES;
  _scrim = [[TsubasaChatScrim alloc] initWithFrame:root.bounds];
  _scrim.wantsLayer = YES;
  _scrim.alphaValue = 0;
  _scrim.hidden = YES;
  _scrim.onClick = ^{ [weak dismiss]; };

  _panel = TsubasaMakeGlass(kRadius, YES);
  if (@available(macOS 26, *)) {
    if ([_panel isKindOfClass:NSGlassEffectView.class]) static_cast<NSGlassEffectView*>(_panel).style = NSGlassEffectViewStyleClear;
  }
  _panel.wantsLayer = YES;
  _panel.hidden = YES;
  _panel.alphaValue = 0;
  _panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  _content = static_cast<TsubasaPassView*>(TsubasaGlassContent(_panel));
  _content.wantsLayer = YES;
  _shade = [CAGradientLayer layer];
  _shade.colors = @[
    (id)[NSColor colorWithWhite:0.03 alpha:0.88].CGColor, (id)[NSColor colorWithWhite:0.03 alpha:0.78].CGColor,
    (id)[NSColor colorWithWhite:0.03 alpha:0.5].CGColor
  ];
  _shade.locations = @[ @0, @0.6, @1 ];
  _shade.cornerRadius = kRadius;
  _shade.cornerCurve = kCACornerCurveContinuous;
  _shade.actions = @{@"bounds" : NSNull.null, @"position" : NSNull.null};
  [_content.layer insertSublayer:_shade atIndex:0];

  _star = TsubasaAgentStarView(22, Violet(1));
  [_content addSubview:_star];

  // The question field (TextKit 1: chips are attachment cells).
  NSTextStorage* storage = [[NSTextStorage alloc] init];
  NSLayoutManager* lm = [[NSLayoutManager alloc] init];
  [storage addLayoutManager:lm];
  NSTextContainer* tc = [[NSTextContainer alloc] initWithContainerSize:NSMakeSize(600, CGFLOAT_MAX)];
  tc.widthTracksTextView = YES;
  [lm addTextContainer:tc];
  _input = [[TsubasaChatInput alloc] initWithFrame:NSMakeRect(0, 0, 600, 30) textContainer:tc];
  _input.richText = YES;
  _input.importsGraphics = NO;
  _input.allowsUndo = YES;
  _input.drawsBackground = NO;
  _input.font = [NSFont systemFontOfSize:19];
  _input.textColor = White(0.96);
  _input.insertionPointColor = Violet(1);
  _input.typingAttributes = @{NSFontAttributeName : [NSFont systemFontOfSize:19], NSForegroundColorAttributeName : White(0.96)};
  _input.textContainerInset = NSMakeSize(0, 2);
  _input.verticallyResizable = YES;
  _input.minSize = NSMakeSize(0, 26);
  _input.maxSize = NSMakeSize(FLT_MAX, FLT_MAX);
  _input.horizontallyResizable = NO;
  _input.automaticQuoteSubstitutionEnabled = NO;
  _input.automaticDashSubstitutionEnabled = NO;
  _input.automaticTextReplacementEnabled = NO;
  _input.continuousSpellCheckingEnabled = NO;
  _input.delegate = self;
  _input.placeholder = [NSString stringWithFormat:@"Ask %@…   @ adds a page", kName];
  _inputScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _inputScroll.drawsBackground = NO;
  _inputScroll.hasVerticalScroller = NO;
  _inputScroll.documentView = _input;
  [_content addSubview:_inputScroll];

  _rule = [[NSBox alloc] initWithFrame:NSZeroRect];
  _rule.boxType = NSBoxCustom;
  _rule.borderWidth = 0;
  _rule.fillColor = White(0.08);
  [_content addSubview:_rule];

  _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
  _scroll.drawsBackground = NO;
  _scroll.hasVerticalScroller = YES;
  _scroll.autohidesScrollers = YES;
  _scroll.scrollerStyle = NSScrollerStyleOverlay;
  _doc = [[TsubasaChatFlipped alloc] initWithFrame:NSZeroRect];
  _scroll.documentView = _doc;
  [_content addSubview:_scroll];

  _footer = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  [_content addSubview:_footer];

  _picker = [[TsubasaChatFlipped alloc] initWithFrame:NSZeroRect];
  _picker.wantsLayer = YES;
  _picker.layer.cornerRadius = 18;
  _picker.layer.cornerCurve = kCACornerCurveContinuous;
  _picker.layer.backgroundColor = [NSColor colorWithWhite:0.08 alpha:0.97].CGColor;
  _picker.layer.borderColor = White(0.1).CGColor;
  _picker.layer.borderWidth = 0.5;
  _picker.hidden = YES;
  [_content addSubview:_picker];
  return self;
}

- (BOOL)running {
  return _task != nil;
}

- (BOOL)contains:(NSView*)view {
  return _shown && view && ([view isDescendantOf:_panel] || view == _scrim);
}

- (BOOL)hasTurns {
  return _turns.count > 0;
}

// --- Showing, hiding, getting out of the way ---

- (CGFloat)panelWidth {
  return std::min<CGFloat>(_root.bounds.size.width - 24, 840);
}

- (NSRect)panelFrame {
  const NSSize b = _root.bounds.size;
  const CGFloat pw = [self panelWidth];
  const CGFloat top = std::min<CGFloat>(b.height * 0.13, 116);
  const CGFloat row = [self inputRowHeight];
  const CGFloat maxBody = std::max<CGFloat>(120, b.height - top - 24 - row - 1 - kFooterH);
  CGFloat body = std::min(maxBody, std::max<CGFloat>(_doc.frame.size.height, _turns.count ? 120 : 96));
  if (!_picker.hidden) body = std::max(body, std::min(maxBody, _picker.frame.size.height + 20));
  return NSMakeRect(round((b.width - pw) / 2), top, pw, row + 1 + body + kFooterH);
}

- (CGFloat)inputRowHeight {
  [_input.layoutManager ensureLayoutForTextContainer:_input.textContainer];
  const CGFloat used = std::max<CGFloat>(26, [_input.layoutManager usedRectForTextContainer:_input.textContainer].size.height);
  return std::max<CGFloat>(kRowMin, std::min<CGFloat>(used, 5 * 26) + 4 + 32);
}

- (void)layout {
  if (!_root) return;
  const NSRect frame = [self panelFrame];
  _blur.frame = _root.bounds;
  _scrim.frame = _root.bounds;
  if (!NSEqualRects(_panel.frame, frame)) _panel.frame = frame;
  const CGFloat w = frame.size.width, h = frame.size.height, row = [self inputRowHeight];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _shade.frame = CGRectMake(0, 0, w, h);
  [CATransaction commit];
  _star.frame = NSMakeRect(24, 20, 22, 22);
  const CGFloat textH = row - 32;
  _inputScroll.frame = NSMakeRect(kTextX, 16, w - kTextX - 26, textH + 4);
  const CGFloat used = [_input.layoutManager usedRectForTextContainer:_input.textContainer].size.height;
  _input.frame = NSMakeRect(0, 0, _inputScroll.contentSize.width, std::max(textH + 4, used + 4));
  _rule.frame = NSMakeRect(20, row, w - 40, 1);
  _scroll.frame = NSMakeRect(0, row + 1, w, h - row - 1 - kFooterH);
  _footer.frame = NSMakeRect(0, h - kFooterH, w, kFooterH);
  if (!_picker.hidden) _picker.frameOrigin = NSMakePoint(14, row + 6);
  // The list of pages covers the conversation (it shouldn't show through).
  _scroll.hidden = !_picker.hidden;
}

- (void)watchKeys {
  // While the chat is up its field keeps the keyboard: a page loading behind it mustn't take it.
  if (_watching || !_input.window) return;
  _watched = _input.window;
  [_watched addObserver:self forKeyPath:@"firstResponder" options:0 context:nullptr];
  _watching = YES;
}

- (void)stopWatching {
  if (!_watching) return;
  [_watched removeObserver:self forKeyPath:@"firstResponder"];
  _watched = nil;
  _watching = NO;
}

- (void)dealloc {
  [self stopWatching];
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(id)object change:(NSDictionary*)change context:(void*)context {
  if (object != _watched) {
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    return;
  }
  __weak TsubasaAgentChat* weak = self;
  dispatch_async(dispatch_get_main_queue(), ^{
    TsubasaAgentChat* me = weak;
    if (!me || !me->_shown || !me->_input.window) return;
    NSResponder* r = me->_input.window.firstResponder;
    if ([r isKindOfClass:NSView.class] && [static_cast<NSView*>(r) isDescendantOf:me->_panel]) return;
    if ([r isKindOfClass:NSWindow.class] || (NSApp.keyWindow && NSApp.keyWindow != me->_input.window)) return;
    [me->_input.window makeFirstResponder:me->_input];
  });
}

- (void)frontViews {
  for (NSView* v in @[ _blur, _scrim, _panel ]) {
    if (v.superview != _root || _root.subviews.lastObject != _panel) {
      [v removeFromSuperview];
      [_root addSubview:v];
    }
  }
}

// Shows the chat (from ⌘T, ⌘L or the capsule).
- (void)showFrom:(NSRect)capsule {
  if (_shown) {
    [_input.window makeFirstResponder:_input];
    return;
  }
  _shown = YES;
  _minimized = NO;
  _unseen = NO;
  [self dismissNote:NO];
  ++_token;
  [self reloadTranscript];
  [self buildFooter];
  [self frontViews];
  for (NSView* v in @[ _blur, _scrim, _panel ]) v.hidden = NO;
  [self layout];
  const NSRect to = _panel.frame;
  [_host agentChatChanged];
  // In place, as ⌘T's panel appears (the capsule stays where it is: nothing flies from it).
  {
    _content.alphaValue = 1;
    TsubasaSetGlassRadius(_panel, kRadius);
    CALayer* layer = _panel.layer;
    CASpringAnimation* t = [CASpringAnimation animationWithKeyPath:@"transform"];
    t.fromValue = [NSValue valueWithCATransform3D:TsubasaScaleAboutCentre(layer.bounds.size, 0.985, -4)];
    t.toValue = [NSValue valueWithCATransform3D:CATransform3DIdentity];
    t.stiffness = 420;
    t.damping = 34;
    t.duration = t.settlingDuration;
    layer.transform = CATransform3DIdentity;
    [layer addAnimation:t forKey:@"appear"];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.2;
      self->_panel.animator.alphaValue = 1;
      self->_scrim.animator.alphaValue = 1;
      self->_blur.animator.alphaValue = 1;
    }];
  }
  [_input.window makeFirstResponder:_input];
  [self watchKeys];
  if (getenv("TSUBASA_TEST_ASK")) {
    fprintf(stderr, "tsubasa: chat at %s in %s\n", NSStringFromRect(to).UTF8String, NSStringFromRect(_root.bounds).UTF8String);
  }
}

// Hides it (Esc with nothing running, a click outside): it fades as ⌘T does. The conversation
// stays for next time.
- (void)hide {
  if (!_shown) return;
  _shown = NO;
  _minimized = NO;
  _unseen = NO;
  [self stopWatching];
  [self closePicker];
  const NSUInteger token = ++_token;
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.16;
        self->_panel.animator.alphaValue = 0;
        self->_scrim.animator.alphaValue = 0;
        self->_blur.animator.alphaValue = 0;
      }
      completionHandler:^{
        if (token != self->_token) return;
        for (NSView* v in @[ self->_panel, self->_scrim, self->_blur ]) v.hidden = YES;
      }];
  [self giveBackKeys];
  [_host agentChatChanged];
}

- (void)giveBackKeys {
  NSResponder* r = _input.window.firstResponder;
  if ([r isKindOfClass:NSView.class] && [static_cast<NSView*>(r) isDescendantOf:_panel]) {
    [_input.window makeFirstResponder:nil];
    [_host focusPageBeforeKey];
  }
}

// Gets out of the way while the agent works: it fades as ⌘T does; the capsule by the bar (there
// all along) says what it's doing.
- (void)minimize {
  if (!_shown) return;
  _shown = NO;
  _minimized = YES;
  [self stopWatching];
  [self closePicker];
  const NSUInteger token = ++_token;
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.16;
        self->_panel.animator.alphaValue = 0;
        self->_scrim.animator.alphaValue = 0;
        self->_blur.animator.alphaValue = 0;
      }
      completionHandler:^{
        if (token != self->_token) return;
        for (NSView* v in @[ self->_panel, self->_scrim, self->_blur ]) v.hidden = YES;
      }];
  [self giveBackKeys];
  [_host agentChatChanged];
}

- (NSRect)capsuleRect {
  const NSRect w = [_host agentCapsuleWindowFrame];
  return NSIsEmptyRect(w) ? NSZeroRect : [_root convertRect:w fromView:nil];
}

- (void)restore {
  if (_shown) return;
  const NSRect from = _minimized ? [self capsuleRect] : NSZeroRect;
  [self showFrom:from];
}

// Esc, or a click outside: out of the way while it works, else closed.
- (void)dismiss {
  if (_asking || !_picker.hidden) {
    [self closePicker];
    return;
  }
  if (_task || _needsAnswer) {
    [self minimize];
  } else {
    [self hide];
  }
}

// --- The capsule ---

- (NSDictionary*)capsule {
  if (_shown) return nil;
  if (!_minimized) return nil;
  if (!_task && !_needsAnswer && !_unseen) return nil;
  NSMutableDictionary* d = [@{@"name" : kName} mutableCopy];
  if (_needsAnswer) {
    d[@"needs"] = @YES;
    d[@"text"] = @"Needs you";
  } else if (_task) {
    d[@"busy"] = @YES;
    d[@"text"] = _step ?: @"Thinking";
  } else {
    NSString* state = _turns.lastObject[@"state"];
    d[@"done"] = @YES;
    d[@"text"] = [state isEqualToString:@"stopped"] ? @"Stopped" : [state isEqualToString:@"error"] ? @"Couldn't finish" : @"Answer ready";
  }
  return d;
}

// --- The question field ---

- (void)startNewChatIfStale {
  if (_task || !_turns.count) return;
  if (_lastActivity && -_lastActivity.timeIntervalSinceNow > 15 * 60) [self newChat];
}

- (void)newChat {
  if (_task) return;
  [_turns removeAllObjects];
  _session = nil;
  _chatId = nil;
  _cwd = nil;
  _origin = nil;
  _listing = NO;
  [_pages removeAllObjects];
  [_allowed removeAllObjects];
  _unseen = NO;
  [_input.textStorage setAttributedString:[[NSAttributedString alloc] init]];
  [self reloadTranscript];
  [self buildFooter];
  [self layout];
  [_host agentChatChanged];
}

- (NSDictionary*)pageInfo:(TsubasaTab)tab {
  for (NSDictionary* p in [self allPages]) {
    if ([p[@"tab"] unsignedLongLongValue] == tab) return p;
  }
  return nil;
}

// Every open page (all spaces): @"tab", @"title", @"domain", @"url", @"space", @"spaceName",
// @"letter", @"rgb", @"focused", @"agents" (in the Agents space).
- (NSArray<NSDictionary*>*)allPages {
  TsubasaCore* core = _host.core;
  std::vector<TsubasaSpaceInfo> spaces(64);
  spaces.resize(tsubasa_core_spaces(core, spaces.data(), 64));
  NSMutableArray* names = [NSMutableArray array];
  for (const TsubasaSpaceInfo& s : spaces) [names addObject:Str(s.name)];
  std::vector<TsubasaPageInfo> pages(1024);
  pages.resize(tsubasa_core_pages(core, 1, pages.data(), 1024));
  NSMutableArray* out = [NSMutableArray array];
  for (const TsubasaPageInfo& p : pages) {
    NSString* url = Str(p.url);
    if (!url.length || [url hasPrefix:@"chrome"] || [url hasPrefix:@"about:"]) continue;
    NSString* spaceName = p.space < names.count ? names[p.space] : @"";
    [out addObject:@{
      @"tab" : @(p.id), @"title" : Str(p.title).length ? Str(p.title) : Str(p.domain), @"domain" : Str(p.domain), @"url" : url,
      @"space" : @(p.space), @"spaceName" : spaceName, @"letter" : Str(p.fav_letter),
      @"rgb" : [NSColor colorWithSRGBRed:p.fav_rgb.r green:p.fav_rgb.g blue:p.fav_rgb.b alpha:1],
      @"focused" : @((p.flags & kTsubasaPageFocused) != 0), @"agents" : @([spaceName isEqualToString:@"Agents"]),
    }];
  }
  return out;
}

- (NSAttributedString*)chipFor:(NSDictionary*)page font:(NSFont*)font {
  TsubasaChipCell* cell = [[TsubasaChipCell alloc] init];
  cell.tab = [page[@"tab"] unsignedLongLongValue];
  NSString* title = page[@"title"];
  cell.chipTitle = title.length > 40 ? [[title substringToIndex:39] stringByAppendingString:@"…"] : title;
  cell.icon = [_host faviconForTab:cell.tab];
  cell.letter = page[@"letter"];
  cell.tint = page[@"rgb"];
  cell.chipFont = font;
  NSTextAttachment* a = [[NSTextAttachment alloc] init];
  a.attachmentCell = cell;
  NSMutableAttributedString* s = [[NSAttributedString attributedStringWithAttachment:a] mutableCopy];
  [s addAttributes:@{NSFontAttributeName : font, NSForegroundColorAttributeName : White(0.96)} range:NSMakeRange(0, s.length)];
  return s;
}

// Puts a page in the field (at `range`, or at the end), a space after it.
- (void)insertPage:(NSDictionary*)page replacing:(NSRange)range {
  NSMutableAttributedString* s = [[self chipFor:page font:_input.font] mutableCopy];
  [s appendAttributedString:[[NSAttributedString alloc] initWithString:@" " attributes:_input.typingAttributes]];
  if (range.location == NSNotFound) range = NSMakeRange(_input.textStorage.length, 0);
  if ([_input shouldChangeTextInRange:range replacementString:s.string]) {
    [_input.textStorage replaceCharactersInRange:range withAttributedString:s];
    [_input didChangeText];
  }
  _input.selectedRange = NSMakeRange(range.location + s.length, 0);
  _input.typingAttributes = @{NSFontAttributeName : _input.font, NSForegroundColorAttributeName : White(0.96)};
  [_pages addObject:page[@"tab"]];
  [self layout];
}

- (void)openWithPage:(TsubasaTab)tab {
  [self startNewChatIfStale];
  if (tab && !_task) {
    // ⌘L's page: in the field already (asking from it is the person's yes for this chat).
    BOOL there = NO;
    for (TsubasaChipCell* c in [self chipsIn:_input.textStorage]) there |= c.tab == tab;
    NSDictionary* page = [self pageInfo:tab];
    if (page && !there) {
      [_allowed addObject:@(tab)];
      [self insertPage:page replacing:NSMakeRange(0, 0)];
    }
  }
  [self restore];
  _input.selectedRange = NSMakeRange(_input.textStorage.length, 0);
}

- (NSArray<TsubasaChipCell*>*)chipsIn:(NSAttributedString*)s {
  NSMutableArray* out = [NSMutableArray array];
  [s enumerateAttribute:NSAttachmentAttributeName
                inRange:NSMakeRange(0, s.length)
                options:0
             usingBlock:^(NSTextAttachment* a, NSRange, BOOL*) {
               if ([a.attachmentCell isKindOfClass:TsubasaChipCell.class]) [out addObject:a.attachmentCell];
             }];
  return out;
}

- (void)textDidChange:(NSNotification*)note {
  if (_listing) {
    _listSel = 0;
    [self reloadTranscript];
    [_input setNeedsDisplay:YES];
    return;
  }
  [self updatePicker];
  [self layout];
  [_input setNeedsDisplay:YES];
}

- (BOOL)textView:(NSTextView*)tv doCommandBySelector:(SEL)sel {
  if (tv != _input) return NO;
  if (_listing) {
    NSArray* shown = [self listShown];
    if (sel == @selector(insertNewline:)) {
      if (_listSel < shown.count) [self openListed:shown[_listSel]];
      return YES;
    }
    if ((sel == @selector(moveUp:) || sel == @selector(moveDown:)) && shown.count) {
      const NSInteger n = static_cast<NSInteger>(shown.count);
      _listSel = static_cast<NSUInteger>(((static_cast<NSInteger>(_listSel) + (sel == @selector(moveUp:) ? -1 : 1)) % n + n) % n);
      [self reloadTranscript];
      return YES;
    }
    if (sel == @selector(cancelOperation:)) {
      [self leaveList];
      return YES;
    }
    return NO;
  }
  const BOOL picking = !_picker.hidden;
  if (sel == @selector(insertNewline:)) {
    if (_asking) {
      [self answerAsk:1];
    } else if (picking) {
      [self choosePick];
    } else {
      [self send];
    }
    return YES;
  }
  if (sel == @selector(insertNewlineIgnoringFieldEditor:) || sel == @selector(insertLineBreak:)) {
    [tv insertText:@"\n" replacementRange:tv.selectedRange];
    return YES;
  }
  if (sel == @selector(insertTab:) && picking && !_asking) {
    [self choosePick];
    return YES;
  }
  if ((sel == @selector(moveUp:) || sel == @selector(moveDown:)) && picking && !_asking && _matches.count) {
    const NSInteger n = static_cast<NSInteger>(_matches.count);
    _pick = static_cast<NSUInteger>(((static_cast<NSInteger>(_pick) + (sel == @selector(moveUp:) ? -1 : 1)) % n + n) % n);
    [self buildPicker];
    return YES;
  }
  if (sel == @selector(cancelOperation:)) {
    [self dismiss];
    return YES;
  }
  return NO;
}

// --- @: finding a page ---

- (void)updatePicker {
  if (_asking || _listing) return;
  NSString* text = _input.textStorage.string;
  const NSUInteger caret = _input.selectedRange.location;
  // The @ before the caret, at the start or after a space, with no newline between.
  NSUInteger at = NSNotFound;
  for (NSUInteger i = caret; i > 0 && caret - i < 40; --i) {
    const unichar c = [text characterAtIndex:i - 1];
    if (c == '\n' || c == NSAttachmentCharacter) break;
    if (c == '@') {
      if (i == 1 || [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[text characterAtIndex:i - 2]]) at = i - 1;
      break;
    }
  }
  if (at == NSNotFound) {
    [self closePicker];
    return;
  }
  NSString* q = [[text substringWithRange:NSMakeRange(at + 1, caret - at - 1)] lowercaseString];
  NSMutableArray* found = [NSMutableArray array];
  NSArray* pages = [self allPages];
  // The page in front first, then its space, then the rest.
  NSArray* sorted = [pages sortedArrayUsingComparator:^NSComparisonResult(NSDictionary* a, NSDictionary* b) {
    const int ka = [a[@"focused"] boolValue] ? 0 : [a[@"agents"] boolValue] ? 2 : 1;
    const int kb = [b[@"focused"] boolValue] ? 0 : [b[@"agents"] boolValue] ? 2 : 1;
    return ka < kb ? NSOrderedAscending : ka > kb ? NSOrderedDescending : NSOrderedSame;
  }];
  NSSet* inField = [NSSet setWithArray:[[self chipsIn:_input.textStorage] valueForKey:@"tab"]];
  for (NSDictionary* p in sorted) {
    if ([inField containsObject:p[@"tab"]]) continue;
    if (q.length && ![[p[@"title"] lowercaseString] containsString:q] && ![[p[@"domain"] lowercaseString] containsString:q] &&
        ![[p[@"spaceName"] lowercaseString] hasPrefix:q]) {
      continue;
    }
    [found addObject:p];
    if (found.count == 7) break;
  }
  // A space typed after a word nothing matches: it was an @ in the text, not a page.
  if (!found.count && [q containsString:@" "]) {
    [self closePicker];
    return;
  }
  _atRange = NSMakeRange(at, caret - at);
  if (![[_matches valueForKey:@"tab"] isEqualToArray:[found valueForKey:@"tab"]]) _pick = 0;
  _matches = found;
  _picker.hidden = NO;
  [self buildPicker];
}

- (void)closePicker {
  _asking = nil;
  _matches = nil;
  if (!_picker.hidden) {
    _picker.hidden = YES;
    [self layout];
  }
}

// Whether a page may go in without asking: the agent's own, shared, allowed here, or the
// person's setting lets agents use every page.
- (BOOL)mayUse:(NSDictionary*)page {
  TsubasaSettings st;
  tsubasa_core_settings(_host.core, &st);
  return st.agent_pages == 2 || [page[@"agents"] boolValue] || [_allowed containsObject:page[@"tab"]] ||
         [_host tabSharedWithAgents:[page[@"tab"] unsignedLongLongValue]];
}

- (void)choosePick {
  if (_pick >= _matches.count) {
    [self closePicker];
    return;
  }
  NSDictionary* page = _matches[_pick];
  if ([self mayUse:page]) {
    [self addPicked:page];
    return;
  }
  _asking = page;
  [self buildPicker];
}

- (void)addPicked:(NSDictionary*)page {
  const NSRange r = _atRange;
  _asking = nil;
  _picker.hidden = YES;
  _matches = nil;
  [self insertPage:page replacing:r];
}

// The yes asked for a page that isn't shared: 1 for this chat, 2 shared from now on, 0 no.
- (void)answerAsk:(int)answer {
  NSDictionary* page = _asking;
  if (!page) return;
  if (answer == 0) {
    _asking = nil;
    [self buildPicker];
    return;
  }
  [_allowed addObject:page[@"tab"]];
  if (answer == 2) [_host shareTab:[page[@"tab"] unsignedLongLongValue] withAgents:YES];
  [self addPicked:page];
}

- (TsubasaControl*)button:(NSString*)title keys:(NSString*)keys primary:(BOOL)primary action:(void (^)(void))action {
  TsubasaControl* b = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
  b.cornerRadius = 9;
  b.fill = primary ? Violet(0.5) : White(0.1);
  b.hoverFill = primary ? Violet(0.62) : White(0.16);
  NSTextField* l = TsubasaLabel(title, TsubasaFont(12.5, NSFontWeightSemibold), White(0.96));
  const CGFloat lw = TsubasaTextWidth(l), lh = l.intrinsicContentSize.height;
  l.frame = NSMakeRect(12, (28 - lh) / 2, lw, lh);
  [b addSubview:l];
  CGFloat w = lw + 24;
  if (keys.length) {
    NSTextField* k = TsubasaLabel(keys, TsubasaFont(11.5, NSFontWeightMedium), White(0.5));
    const CGFloat kw = TsubasaTextWidth(k), kh = k.intrinsicContentSize.height;
    k.frame = NSMakeRect(NSMaxX(l.frame) + 6, (28 - kh) / 2, kw, kh);
    [b addSubview:k];
    w = NSMaxX(k.frame) + 12;
  }
  b.frame = NSMakeRect(0, 0, w, 28);
  b.action = ^(TsubasaControl*) { action(); };
  return b;
}

- (void)buildPicker {
  for (NSView* v in [_picker.subviews copy]) [v removeFromSuperview];
  const CGFloat w = [self panelWidth] - 28;
  __weak TsubasaAgentChat* weak = self;
  CGFloat y = 6;
  if (!_matches.count) {
    NSTextField* none = TsubasaLabel(@"No open page matches", TsubasaFont(13, NSFontWeightRegular), White(0.45));
    none.frame = NSMakeRect(16, 12, w - 32, 18);
    [_picker addSubview:none];
    y = 42;
  }
  for (NSUInteger i = 0; i < _matches.count; ++i) {
    NSDictionary* p = _matches[i];
    const BOOL asking = _asking && [_asking[@"tab"] isEqual:p[@"tab"]];
    const CGFloat rh = asking ? 112 : kPickRowH;
    TsubasaControl* row = [[TsubasaControl alloc] initWithFrame:NSMakeRect(6, y, w - 12, rh)];
    row.cornerRadius = 12;
    row.pressScale = 0.99;
    row.fill = i == _pick ? White(asking ? 0.07 : 0.11) : nil;
    row.hoverFill = asking ? nil : White(0.08);
    TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(12, 12, 20, 20)];
    NSColor* rgb = p[@"rgb"];
    [fav setImage:[_host faviconForTab:[p[@"tab"] unsignedLongLongValue]]
           letter:p[@"letter"]
              rgb:TsubasaRgb{static_cast<float>(rgb.redComponent), static_cast<float>(rgb.greenComponent), static_cast<float>(rgb.blueComponent)}];
    [row addSubview:fav];
    NSTextField* title = TsubasaLabel(p[@"title"], TsubasaFont(13.5, NSFontWeightMedium), White(0.94));
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    const CGFloat th = title.intrinsicContentSize.height;
    const BOOL may = [self mayUse:p];
    NSString* where = [NSString stringWithFormat:@"%@ · %@", p[@"domain"], [p[@"spaceName"] length] ? p[@"spaceName"] : @"—"];
    NSTextField* sub = TsubasaLabel(where, TsubasaFont(12, NSFontWeightRegular), White(0.42));
    sub.lineBreakMode = NSLineBreakByTruncatingTail;
    const CGFloat sw = std::min<CGFloat>(TsubasaTextWidth(sub), 260);
    const CGFloat right = w - 12 - 12 - (may ? 0 : 92);
    title.frame = NSMakeRect(42, (kPickRowH - th) / 2, std::max<CGFloat>(40, std::min<CGFloat>(TsubasaTextWidth(title), right - 42 - sw - 12)), th);
    sub.frame = NSMakeRect(NSMaxX(title.frame) + 10, (kPickRowH - th) / 2 + 1, sw, th);
    [row addSubview:title];
    [row addSubview:sub];
    if (!may) {
      // Not shared: it will ask.
      NSImageView* lock = TsubasaSymbolView(@"lock.fill", 10, NSFontWeightSemibold, White(0.4));
      lock.frame = NSMakeRect(right + 8, (kPickRowH - 14) / 2, 12, 14);
      NSTextField* l = TsubasaLabel(@"Not shared", TsubasaFont(11.5, NSFontWeightRegular), White(0.4));
      l.frame = NSMakeRect(right + 24, (kPickRowH - th) / 2 + 1, 70, th);
      [row addSubview:lock];
      [row addSubview:l];
    }
    if (asking) {
      NSTextField* q = TsubasaLabel([NSString stringWithFormat:@"Let %@ use this page? It reads it and acts on it as you, signed in. "
                                                               @"You'll see it work and can stop it.", kName],
                                    TsubasaFont(12.5, NSFontWeightRegular), White(0.72));
      q.frame = NSMakeRect(42, kPickRowH - 4, w - 12 - 42 - 16, 18);
      q.lineBreakMode = NSLineBreakByTruncatingTail;
      [row addSubview:q];
      CGFloat x = 42;
      NSArray* buttons = @[
        [self button:@"Allow in this chat" keys:@"↵" primary:YES action:^{ [weak answerAsk:1]; }],
        [self button:@"Always share it" keys:nil primary:NO action:^{ [weak answerAsk:2]; }],
        [self button:@"Not this one" keys:@"esc" primary:NO action:^{ [weak answerAsk:0]; }],
      ];
      for (TsubasaControl* b in buttons) {
        b.frameOrigin = NSMakePoint(x, kPickRowH + 22);
        [row addSubview:b];
        x = NSMaxX(b.frame) + 8;
      }
    } else {
      const NSUInteger index = i;
      row.action = ^(TsubasaControl*) {
        TsubasaAgentChat* me = weak;
        if (!me) return;
        me->_pick = index;
        [me choosePick];
      };
    }
    [_picker addSubview:row];
    y += rh + 2;
  }
  _picker.frame = NSMakeRect(14, [self inputRowHeight] + 6, w, y + 4);
  [self layout];
}

// --- Asking ---

- (void)send {
  NSAttributedString* q = [_input.textStorage copy];
  NSString* plain = [q.string stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"%C", (unichar)NSAttachmentCharacter] withString:@""];
  if (![plain stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length || _task) {
    if (_task) NSBeep();
    return;
  }
  [_input.textStorage setAttributedString:[[NSAttributedString alloc] init]];
  [_input setNeedsDisplay:YES];
  [self run:q];
}

- (NSString*)skillText {
  NSString* cli = TsubasaAgentCommandPath();
  if (!cli) return @"";
  NSTask* t = [[NSTask alloc] init];
  t.executableURL = [NSURL fileURLWithPath:cli];
  t.arguments = @[ @"skill" ];
  NSPipe* p = [NSPipe pipe];
  t.standardOutput = p;
  if (![t launchAndReturnError:nil]) return @"";
  NSData* d = [p.fileHandleForReading readDataToEndOfFile];
  [t waitUntilExit];
  return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
}

// For a message when agents may use every page: the space the person is in, its pages (named for
// the agent), and the other spaces. Pages agents may use anyway (setting 2), so naming isn't granting.
- (NSString*)whereThePersonIs {
  TsubasaCore* core = _host.core;
  std::vector<TsubasaSpaceInfo> spaces(64);
  spaces.resize(tsubasa_core_spaces(core, spaces.data(), 64));
  NSArray<NSDictionary*>* pages = [self allPages];
  NSMutableArray* here = [NSMutableArray array];
  NSMutableArray* others = [NSMutableArray array];
  NSString* current = @"";
  for (size_t i = 0; i < spaces.size(); ++i) {
    NSString* name = Str(spaces[i].name);
    if (spaces[i].current) current = name;
    NSUInteger count = 0;
    for (NSDictionary* p in pages) {
      if ([p[@"space"] unsignedIntValue] != i) continue;
      ++count;
      if (!spaces[i].current || here.count >= 80) continue;
      NSString* n = TsubasaAgentName([p[@"tab"] unsignedLongLongValue]) ?: @"?";
      [here addObject:[NSString stringWithFormat:@"%@ “%@” %@%@", n, p[@"title"], p[@"url"], [p[@"focused"] boolValue] ? @" (in front)" : @""]];
    }
    if (!spaces[i].current && count) [others addObject:[NSString stringWithFormat:@"“%@” (%lu pages)", name, (unsigned long)count]];
  }
  NSMutableString* out = [NSMutableString stringWithFormat:@"[The person is in their space “%@”", current];
  [out appendString:here.count ? [NSString stringWithFormat:@", with these pages: %@", [here componentsJoinedByString:@"; "]]
                               : @", which has no pages"];
  if (others.count) [out appendFormat:@". Their other spaces: %@ (`tsubasa tabs` lists every page)", [others componentsJoinedByString:@", "]];
  [out appendString:@".]\n\n"];
  return out;
}

- (void)run:(NSAttributedString*)question {
  NSMutableDictionary* turn = [@{@"q" : question, @"items" : [NSMutableArray array], @"state" : @"running",
                                 @"started" : NSDate.date} mutableCopy];
  [_turns addObject:turn];
  _lastActivity = NSDate.date;
  _movedAside = NO;
  _step = nil;
  NSString* claude = ClaudePath();
  NSString* cli = TsubasaAgentCommandPath();
  if (!claude || !cli) {
    turn[@"state"] = @"error";
    turn[@"note"] = !claude ? @"Claude Code isn't installed on this Mac: Tsubasa runs it on your own sign-in. Install it, then ask again."
                            : @"This copy of Tsubasa has no `tsubasa` command for the agent.";
    [self reloadTranscript];
    return;
  }
  TsubasaSettings st;
  tsubasa_core_settings(_host.core, &st);
  // The pages: this message's, named for the agent (t3), and every page of the chat granted
  // while it runs (follow-ups may mean them).
  NSMutableArray* named = [NSMutableArray array];
  NSMutableString* text = [NSMutableString string];
  NSMutableDictionary* names = [NSMutableDictionary dictionary];
  for (NSNumber* tab in _pages) {
    NSString* n = TsubasaAgentGrant(tab.unsignedLongLongValue);
    if (n) names[tab] = n;
  }
  [question enumerateAttributesInRange:NSMakeRange(0, question.length)
                               options:0
                            usingBlock:^(NSDictionary* attrs, NSRange r, BOOL*) {
                              NSTextAttachment* a = attrs[NSAttachmentAttributeName];
                              if ([a.attachmentCell isKindOfClass:TsubasaChipCell.class]) {
                                TsubasaChipCell* c = static_cast<TsubasaChipCell*>(a.attachmentCell);
                                NSString* n = names[@(c.tab)] ?: @"?";
                                [text appendFormat:@"“%@” (%@)", c.chipTitle, n];
                                NSDictionary* info = [self pageInfo:c.tab];
                                NSString* line = [NSString stringWithFormat:@"%@ “%@” %@", n, c.chipTitle, info[@"url"] ?: @""];
                                if (![named containsObject:line]) [named addObject:line];
                              } else {
                                [text appendString:[question.string substringWithRange:r]];
                              }
                            }];
  NSMutableString* prompt = [NSMutableString string];
  const BOOL everyPage = st.agent_pages == 2;
  if (everyPage) {
    // All their pages are the agent's to read (their setting): where they are, so "this space" and
    // "my tabs" mean something.
    [prompt appendString:[self whereThePersonIs]];
    if (named.count) {
      [prompt appendFormat:@"[This message is about: %@.]\n\n", [named componentsJoinedByString:@"; "]];
    }
  } else if (named.count) {
    [prompt appendFormat:@"[Pages for this message, the person's own, open in Tsubasa: %@. Work in them with `-t <name>`; "
                         @"don't use any other of their pages.]\n\n",
                         [named componentsJoinedByString:@"; "]];
  } else {
    [prompt appendString:@"[No page given with this message: if it needs the web, open your own pages with `tsubasa open`.]\n\n"];
  }
  [prompt appendString:text];
  turn[@"pages"] = [names allKeys];
  for (NSNumber* tab in _pages) [_host setAgentTaskTab:tab.unsignedLongLongValue];

  NSMutableString* context = [NSMutableString stringWithString:
      @"You're working in Tsubasa, the person's web browser, through the `tsubasa` command (how to use it is below). "
      @"They asked in Tsubasa's chat: they see your final answer, rendered as Markdown, and not your commands unless they "
      @"open them, so end with a short answer: what you did or found. "];
  if (everyPage) {
    [context appendString:
        @"The person lets agents use every one of their pages (their setting): each message says which space they're in "
        @"and its pages by name (t1, t2…), and `tsubasa tabs` lists every space's. A message with pages attached is about "
        @"those; otherwise use the pages it means (\"this space\", \"my tabs\": the space they're in; \"all my tabs\": "
        @"every space but Agents). To go through many pages, read each with `tsubasa text -t <name>` (several at once "
        @"with `tsubasa run`), not snapshots. Asleep pages wake in the background when you read them. Only read the "
        @"person's pages unless they ask you to act on one; never close them. New pages you open go to the Agents space. "];
  } else {
    [context appendString:
        @"Each message says which of their pages to use, by "
        @"name (t1, t2…): use exactly those, never another of their tabs (not one from earlier in the chat unless this "
        @"message names it, and not one you find with `tsubasa tabs`). New pages you open go to the Agents space. "];
  }
  if (st.agent_reach < 2) {
    [context appendString:@"Run only `tsubasa` commands: one per call, or several at once with `tsubasa run 'cmd; cmd'`. "
                          @"No shell loops, pipes, `&&`, redirects or other programs: they're refused. "];
  }
  if (st.agent_reach == 0) [context appendString:@"You can only use the browser here: no files. "];
  if (st.agent_reach == 1) [context appendString:@"You can use the browser and read files (not change them). "];
  [context appendString:@"\n\n"];
  [context appendString:[self skillText]];

  NSMutableArray* args = [@[ @"-p", prompt, @"--output-format", @"stream-json", @"--verbose", @"--append-system-prompt", context ] mutableCopy];
  if (_session) [args addObjectsFromArray:@[ @"--resume", _session ]];
  switch (st.agent_reach) {
    case 0:
      // The browser and nothing else: one tool (Bash), only `tsubasa` allowed, no other MCP servers.
      [args addObjectsFromArray:@[ @"--tools", @"Bash", @"--allowedTools", @"Bash(tsubasa:*)", @"--permission-mode", @"dontAsk",
                                   @"--strict-mcp-config" ]];
      break;
    case 1:
      [args addObjectsFromArray:@[ @"--tools", @"Bash,Read,Glob,Grep", @"--allowedTools", @"Bash(tsubasa:*)", @"Read", @"Glob",
                                   @"Grep", @"--permission-mode", @"dontAsk", @"--strict-mcp-config" ]];
      break;
    default:
      // Everything, as the person chose (and was told what it means).
      [args addObjectsFromArray:@[ @"--permission-mode", @"bypassPermissions" ]];
  }
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:claude];
  task.arguments = args;
  NSMutableDictionary* env = [NSProcessInfo.processInfo.environment mutableCopy];
  NSString* bin = [NSHomeDirectory() stringByAppendingPathComponent:@".local/bin"];
  env[@"PATH"] = [NSString stringWithFormat:@"%@:%@:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", bin, cli.stringByDeletingLastPathComponent];
  if (NSString* sock = TsubasaAgentSocketPath()) env[@"TSUBASA_AGENT_SOCKET"] = sock;
  task.environment = env;
  // Where it works: home, as in a terminal, only when it may do everything; else a folder of its own.
  // A chat carried on runs where it began (Claude Code finds a conversation by its folder).
  NSString* home = st.agent_reach == 2 ? NSHomeDirectory()
                                       : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Tsubasa/Agent"];
  if (_cwd && _session && [NSFileManager.defaultManager fileExistsAtPath:_cwd]) home = _cwd;
  [NSFileManager.defaultManager createDirectoryAtPath:home withIntermediateDirectories:YES attributes:nil error:nil];
  task.currentDirectoryURL = [NSURL fileURLWithPath:home];
  _cwd = home;
  NSPipe* out = [NSPipe pipe];
  task.standardOutput = out;
  task.standardError = [NSPipe pipe];
  _buffer = [NSMutableData data];
  __weak TsubasaAgentChat* weak = self;
  out.fileHandleForReading.readabilityHandler = ^(NSFileHandle* h) {
    NSData* d = h.availableData;
    dispatch_async(dispatch_get_main_queue(), ^{ [weak received:d]; });
  };
  task.terminationHandler = ^(NSTask* t) {
    dispatch_async(dispatch_get_main_queue(), ^{ [weak ended:t]; });
  };
  NSError* error = nil;
  if (![task launchAndReturnError:&error]) {
    turn[@"state"] = @"error";
    turn[@"note"] = [NSString stringWithFormat:@"Claude Code didn't start: %@", error.localizedDescription];
    [self finishPages];
    [self reloadTranscript];
    return;
  }
  _task = task;
  [self reloadTranscript];
  [self buildFooter];
  [_host agentChatChanged];
  [self saveChat];
  if (getenv("TSUBASA_TEST_ASK")) fprintf(stderr, "tsubasa: ask: %s\n", prompt.UTF8String);
}

- (void)received:(NSData*)data {
  if (!data.length) return;
  [_buffer appendData:data];
  for (;;) {
    const char* bytes = static_cast<const char*>(_buffer.bytes);
    const void* nl = memchr(bytes, '\n', _buffer.length);
    if (!nl) break;
    const NSUInteger len = static_cast<const char*>(nl) - bytes;
    NSData* line = [_buffer subdataWithRange:NSMakeRange(0, len)];
    [_buffer replaceBytesInRange:NSMakeRange(0, len + 1) withBytes:nullptr length:0];
    NSDictionary* e = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
    if ([e isKindOfClass:NSDictionary.class]) [self event:e];
  }
}

- (void)event:(NSDictionary*)e {
  NSMutableDictionary* turn = _turns.lastObject;
  if (!turn) return;
  NSMutableArray* items = turn[@"items"];
  NSString* type = e[@"type"];
  if ([e[@"session_id"] isKindOfClass:NSString.class]) _session = e[@"session_id"];
  BOOL aside = NO;
  if ([type isEqualToString:@"assistant"]) {
    for (NSDictionary* block in e[@"message"][@"content"]) {
      if (![block isKindOfClass:NSDictionary.class]) continue;
      if ([block[@"type"] isEqualToString:@"text"] && [block[@"text"] length]) {
        [items addObject:[@{@"kind" : @"text", @"text" : block[@"text"]} mutableCopy]];
      } else if ([block[@"type"] isEqualToString:@"tool_use"]) {
        NSString* cmd = block[@"input"][@"command"];
        if (![cmd isKindOfClass:NSString.class]) cmd = block[@"name"] ?: @"";
        if ([cmd hasPrefix:@"tsubasa "]) cmd = [cmd substringFromIndex:8];
        if (cmd.length > 200) cmd = [[cmd substringToIndex:199] stringByAppendingString:@"…"];
        _step = StepWords(block);
        [items addObject:[@{@"kind" : @"step", @"text" : cmd, @"words" : _step, @"id" : block[@"id"] ?: @""} mutableCopy]];
        if (StepUsesPage(block)) aside = YES;
      }
    }
  } else if ([type isEqualToString:@"user"]) {
    for (NSDictionary* block in e[@"message"][@"content"]) {
      if (![block isKindOfClass:NSDictionary.class] || ![block[@"is_error"] boolValue]) continue;
      // A refused or failed step: noted quietly on the step, not shouted.
      id c = block[@"content"];
      NSString* text = [c isKindOfClass:NSString.class] ? c : [[c valueForKey:@"text"] componentsJoinedByString:@" "];
      NSString* first = [[text componentsSeparatedByString:@"\n"].firstObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] ?: @"";
      for (NSMutableDictionary* it in items) {
        if ([it[@"id"] isEqual:block[@"tool_use_id"]]) it[@"failed"] = first.length ? first : @"didn't work";
      }
    }
  } else if ([type isEqualToString:@"result"]) {
    if ([e[@"is_error"] boolValue]) {
      turn[@"state"] = @"error";
      NSString* r = [e[@"result"] isKindOfClass:NSString.class] ? e[@"result"] : @"";
      turn[@"note"] = r.length ? r : @"Claude Code stopped with an error.";
    }
    if (NSNumber* ms = e[@"duration_ms"]) turn[@"seconds"] = @(ms.doubleValue / 1000);
  }
  [self reloadTranscript];
  [_host agentChatChanged];
  // On a page now: the chat gets out of the way (once a turn; Esc or the capsule do it after).
  if (aside && !_movedAside && _shown) {
    _movedAside = YES;
    [self minimize];
  }
}

- (void)ended:(NSTask*)t {
  if (t != _task) return;
  _task = nil;
  _step = nil;
  _lastActivity = NSDate.date;
  NSMutableDictionary* turn = _turns.lastObject;
  if ([turn[@"state"] isEqualToString:@"running"]) {
    turn[@"state"] = t.terminationReason == NSTaskTerminationReasonUncaughtSignal || turn[@"stopping"] ? @"stopped" : @"done";
  }
  if (!turn[@"seconds"]) turn[@"seconds"] = @(-[turn[@"started"] timeIntervalSinceNow]);
  if (!_shown) _unseen = YES;
  [self finishPages];
  [self saveChat];
  [self reloadTranscript];
  [self buildFooter];
  [_host agentChatChanged];
  if (!_shown) {
    NSString* state = turn[@"state"];
    NSString* answer = [self answerOf:turn];
    NSString* body = answer.length ? [[RenderMarkdown(answer, 13).string componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
                                         componentsJoinedByString:@" "]
                                   : turn[@"note"];
    NSString* title = [state isEqualToString:@"done"] ? [NSString stringWithFormat:@"%@ is done", kName]
                      : [state isEqualToString:@"stopped"] ? [NSString stringWithFormat:@"%@ stopped", kName]
                                                          : [NSString stringWithFormat:@"%@ couldn't finish", kName];
    // A moment after the capsule changes, so the two don't land at once.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      if (!self->_shown) [self announce:title body:body ?: @"" tint:Violet(1) symbol:@"checkmark.circle.fill"];
    });
  }
}

// What the agent said after its last step (all of it if it took none).
- (NSString*)answerOf:(NSDictionary*)turn {
  NSArray* items = turn[@"items"];
  NSUInteger lastStep = NSNotFound;
  for (NSUInteger i = 0; i < items.count; ++i) {
    if ([items[i][@"kind"] isEqualToString:@"step"]) lastStep = i;
  }
  NSMutableString* answer = [NSMutableString string];
  for (NSUInteger i = lastStep == NSNotFound ? 0 : lastStep + 1; i < items.count; ++i) {
    if ([items[i][@"kind"] isEqualToString:@"text"]) {
      if (answer.length) [answer appendString:@"\n\n"];
      [answer appendString:items[i][@"text"]];
    }
  }
  return answer;
}

// A card that grows out of the capsule (above it, or below it when the bar is at the top): the
// agent is done (the start of its answer) or needs the person. A click opens the chat; it goes
// back into the capsule by itself after a while.
- (void)announce:(NSString*)title body:(NSString*)body tint:(NSColor*)tint symbol:(NSString*)symbol {
  [self dismissNote:NO];
  const NSRect cap = [self capsuleRect];
  if (NSIsEmptyRect(cap) || !_root) return;
  const CGFloat W = 360, pad = 16;
  NSView* glass = TsubasaMakeGlass(22, YES);
  TsubasaShadeGlass(glass, 22);
  glass.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  glass.wantsLayer = YES;
  NSView* content = TsubasaGlassContent(glass);
  NSImageView* icon = [symbol isEqualToString:@"star"] ? TsubasaAgentStarView(16, tint) : TsubasaSymbolView(symbol, 15, NSFontWeightSemibold, tint);
  icon.frame = NSMakeRect(pad, pad - 1, 18, 18);
  NSTextField* head = TsubasaLabel(title, TsubasaFont(13.5, NSFontWeightSemibold), White(0.96));
  head.frame = NSMakeRect(pad + 26, pad, W - 2 * pad - 26, 18);
  NSTextField* text = TsubasaLabel(body.length > 260 ? [[body substringToIndex:259] stringByAppendingString:@"…"] : body,
                                   TsubasaFont(12.5, NSFontWeightRegular), White(0.72));
  text.maximumNumberOfLines = 3;
  text.cell.wraps = YES;
  text.cell.truncatesLastVisibleLine = YES;
  text.preferredMaxLayoutWidth = W - 2 * pad - 26;
  const CGFloat th = body.length ? std::min<CGFloat>(52, [text sizeThatFits:NSMakeSize(W - 2 * pad - 26, 60)].height) : 0;
  text.frame = NSMakeRect(pad + 26, pad + 22, W - 2 * pad - 26, th);
  NSTextField* hint = TsubasaLabel(@"Click to open the chat", TsubasaFont(11.5, NSFontWeightMedium), [tint colorWithAlphaComponent:0.9]);
  hint.frame = NSMakeRect(pad + 26, pad + 22 + th + (th ? 8 : 2), W - 2 * pad - 26, 15);
  for (NSView* v in @[ icon, head, text, hint ]) [content addSubview:v];
  const CGFloat H = NSMaxY(hint.frame) + pad - 2;
  // A click anywhere on it.
  __weak TsubasaAgentChat* weak = self;
  TsubasaControl* hit = [[TsubasaControl alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
  hit.cornerRadius = 22;
  hit.hoverFill = White(0.05);
  hit.pressScale = 0.98;
  hit.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  hit.action = ^(TsubasaControl*) {
    TsubasaAgentChat* me = weak;
    if (!me) return;
    [me dismissNote:NO];
    [me restore];
  };
  TsubasaPassView* card = [[TsubasaPassView alloc] initWithFrame:NSZeroRect];
  card.wantsLayer = YES;
  card.layer.shadowColor = NSColor.blackColor.CGColor;
  card.layer.shadowOpacity = 0.3;
  card.layer.shadowRadius = 18;
  card.layer.shadowOffset = CGSizeMake(0, -4);
  [card addSubview:glass];
  [card addSubview:hit];
  const BOOL above = NSMidY(cap) > _root.bounds.size.height / 2;  // the root is flipped
  const CGFloat x = std::max<CGFloat>(12, std::min(NSMaxX(cap), _root.bounds.size.width - 12) - W);
  const NSRect to = NSMakeRect(x, above ? NSMinY(cap) - 12 - H : NSMaxY(cap) + 12, W, H);
  card.frame = cap;
  glass.frame = card.bounds;
  glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  hit.frame = card.bounds;
  content.alphaValue = 0;
  card.alphaValue = 0.6;
  [_root addSubview:card];
  _note = card;
  const NSUInteger token = ++_noteToken;
  // Out of the capsule: the glass grows to the card on a spring, the words fade in as it lands.
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.5;
    ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.3 :1.25 :0.4 :1];
    ctx.allowsImplicitAnimation = YES;
    card.animator.frame = to;
    card.animator.alphaValue = 1;
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
      ctx.duration = 0.25;
      content.animator.alphaValue = 1;
    }];
  });
  // Back into the capsule after a while (the capsule still says so).
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    TsubasaAgentChat* me = weak;
    if (me && token == me->_noteToken) [me dismissNote:YES];
  });
}

- (void)dismissNote:(BOOL)animated {
  NSView* card = _note;
  if (!card) return;
  _note = nil;
  ++_noteToken;
  if (!animated) {
    [card removeFromSuperview];
    return;
  }
  const NSRect cap = [self capsuleRect];
  NSView* content = TsubasaGlassContent(card.subviews.firstObject);
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext* ctx) {
    ctx.duration = 0.12;
    content.animator.alphaValue = 0;
  }];
  [NSAnimationContext
      runAnimationGroup:^(NSAnimationContext* ctx) {
        ctx.duration = 0.38;
        ctx.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.4 :0 :0.2 :1];
        ctx.allowsImplicitAnimation = YES;
        if (!NSIsEmptyRect(cap)) card.animator.frame = cap;
        card.animator.alphaValue = 0;
      }
      completionHandler:^{
        [card removeFromSuperview];
      }];
}

- (void)finishPages {
  // The chat's pages go back to the person (those they shared stay shared).
  for (NSNumber* tab in _pages) TsubasaAgentRevoke(tab.unsignedLongLongValue);
  [_host setAgentTaskTab:0];
}

- (void)stop {
  if (!_task) return;
  _turns.lastObject[@"stopping"] = @YES;
  [_task terminate];
  if (_needsAnswer) [self answerNeeds:0];
}

// --- A handoff: the agent waits for the person ---

- (void)needs:(NSString*)message answer:(void (^)(uint32_t))answer {
  _needsAnswer = [answer copy];
  _turns.lastObject[@"needs"] = message.length ? message : @"Take over the page";
  [self reloadTranscript];
  [_host agentChatChanged];
  if (!_shown) {
    [self announce:[NSString stringWithFormat:@"%@ needs you", kName]
              body:_turns.lastObject[@"needs"]
              tint:Orange(1)
            symbol:@"hand.raised.fill"];
  }
}

- (void)answerNeeds:(uint32_t)a {
  void (^answer)(uint32_t) = _needsAnswer;
  _needsAnswer = nil;
  [_turns.lastObject removeObjectForKey:@"needs"];
  if (answer) answer(a);
  [self reloadTranscript];
  [_host agentChatChanged];
}

- (void)needsAnsweredElsewhere {
  if (!_needsAnswer) return;
  _needsAnswer = nil;
  [_turns.lastObject removeObjectForKey:@"needs"];
  [self reloadTranscript];
  [_host agentChatChanged];
}

// --- The transcript ---

- (NSTextView*)textView:(NSAttributedString*)s width:(CGFloat)width {
  NSTextStorage* storage = [[NSTextStorage alloc] initWithAttributedString:s];
  NSLayoutManager* lm = [[NSLayoutManager alloc] init];
  [storage addLayoutManager:lm];
  NSTextContainer* tc = [[NSTextContainer alloc] initWithContainerSize:NSMakeSize(width, CGFLOAT_MAX)];
  tc.lineFragmentPadding = 0;
  [lm addTextContainer:tc];
  [lm ensureLayoutForTextContainer:tc];
  const NSRect used = [lm usedRectForTextContainer:tc];
  NSTextView* tv = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, std::ceil(used.size.width), std::ceil(used.size.height)) textContainer:tc];
  tv.editable = NO;
  tv.selectable = YES;
  tv.drawsBackground = NO;
  tv.textContainerInset = NSZeroSize;
  tv.delegate = self;
  tv.linkTextAttributes = @{NSForegroundColorAttributeName : Violet(1), NSUnderlineStyleAttributeName : @(NSUnderlineStyleSingle),
                            NSCursorAttributeName : NSCursor.pointingHandCursor};
  return tv;
}

// A link in an answer opens in Tsubasa, beside the page in front.
- (BOOL)textView:(NSTextView*)tv clickedOnLink:(id)link atIndex:(NSUInteger)i {
  NSString* url = [link isKindOfClass:NSURL.class] ? [link absoluteString] : [link description];
  if (!url.length) return NO;
  tsubasa_core_open(_host.core, url.UTF8String);
  [_host wake];
  [self minimizeOrHide];
  return YES;
}

// A page's chip in a question already asked: that page.
- (void)textView:(NSTextView*)tv clickedOnCell:(id<NSTextAttachmentCell>)cell inRect:(NSRect)rect atIndex:(NSUInteger)i {
  if (tv == _input || ![(id)cell isKindOfClass:TsubasaChipCell.class]) return;
  const TsubasaTab tab = static_cast<TsubasaChipCell*>((id)cell).tab;
  NSDictionary* page = [self pageInfo:tab];
  if (!page) return;
  tsubasa_core_switch_space(_host.core, [page[@"space"] unsignedIntValue]);
  tsubasa_core_focus(_host.core, tab);
  [_host wake];
  [self minimizeOrHide];
}

- (void)minimizeOrHide {
  if (_task || _needsAnswer) {
    [self minimize];
  } else {
    [self hide];
  }
}

- (NSAttributedString*)questionText:(NSAttributedString*)q {
  NSMutableAttributedString* s = [[NSMutableAttributedString alloc] init];
  NSFont* font = [NSFont systemFontOfSize:14.5];
  [q enumerateAttributesInRange:NSMakeRange(0, q.length)
                        options:0
                     usingBlock:^(NSDictionary* attrs, NSRange r, BOOL*) {
                       NSTextAttachment* a = attrs[NSAttachmentAttributeName];
                       if ([a.attachmentCell isKindOfClass:TsubasaChipCell.class]) {
                         TsubasaChipCell* old = static_cast<TsubasaChipCell*>(a.attachmentCell);
                         TsubasaChipCell* cell = [[TsubasaChipCell alloc] init];
                         cell.tab = old.tab;
                         cell.chipTitle = old.chipTitle;
                         cell.icon = old.icon;
                         cell.letter = old.letter;
                         cell.tint = old.tint;
                         cell.chipFont = font;
                         NSTextAttachment* na = [[NSTextAttachment alloc] init];
                         na.attachmentCell = cell;
                         NSMutableAttributedString* chip = [[NSAttributedString attributedStringWithAttachment:na] mutableCopy];
                         [chip addAttribute:NSFontAttributeName value:font range:NSMakeRange(0, chip.length)];
                         [s appendAttributedString:chip];
                       } else {
                         [s appendAttributedString:[[NSAttributedString alloc]
                                                       initWithString:[q.string substringWithRange:r]
                                                           attributes:@{NSFontAttributeName : font, NSForegroundColorAttributeName : White(0.96)}]];
                       }
                     }];
  NSMutableParagraphStyle* para = [[NSMutableParagraphStyle alloc] init];
  para.lineSpacing = 3;
  [s addAttribute:NSParagraphStyleAttributeName value:para range:NSMakeRange(0, s.length)];
  return s;
}

- (NSTextField*)label:(NSString*)text size:(CGFloat)size color:(NSColor*)color {
  NSTextField* l = TsubasaLabel(text, TsubasaFont(size, NSFontWeightRegular), color);
  l.lineBreakMode = NSLineBreakByTruncatingTail;
  return l;
}

- (void)reloadTranscript {
  const NSRect seen = _scroll.contentView.documentVisibleRect;
  const BOOL atEnd = NSMaxY(seen) >= _doc.frame.size.height - 24;
  for (NSView* v in [_doc.subviews copy]) [v removeFromSuperview];
  const CGFloat W = [self panelWidth];
  const CGFloat X = 28, textW = W - 2 * X;
  __weak TsubasaAgentChat* weak = self;
  CGFloat y = 18;
  if (_listing) {
    [self buildList:W];
    return;
  }
  if (!_turns.count) {
    TsubasaSettings st;
    tsubasa_core_settings(_host.core, &st);
    NSString* reach = st.agent_reach == 0 ? @"It can use the browser only" : st.agent_reach == 1 ? @"It can use the browser and read your files" : @"It has full access to this Mac";
    NSString* intro = ClaudePath()
        ? [NSString stringWithFormat:@"%@ works in Tsubasa for you, on the pages you give it: type @ to add one. It stops for you at "
                                     @"sign-ins and payments. %@ (Settings › Agents).",
                                     kName, reach]
        : @"Tsubasa runs Claude Code on your own sign-in, and it isn't installed on this Mac. Install it to ask an agent here.";
    NSTextField* l = TsubasaLabel(intro, TsubasaFont(13, NSFontWeightRegular), White(0.46));
    l.maximumNumberOfLines = 3;
    l.preferredMaxLayoutWidth = textW;
    l.cell.wraps = YES;
    const NSSize s = [l sizeThatFits:NSMakeSize(textW, 200)];
    l.frame = NSMakeRect(X, y, textW, s.height);
    [_doc addSubview:l];
    y += s.height + 18;
  }
  for (NSUInteger ti = 0; ti < _turns.count; ++ti) {
    NSMutableDictionary* turn = _turns[ti];
    const BOOL last = ti + 1 == _turns.count;
    // The question: a bubble on the right.
    NSTextView* q = [self textView:[self questionText:turn[@"q"]] width:W * 0.72];
    const NSSize qs = q.frame.size;
    TsubasaPassView* bubble = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(W - X - qs.width - 28, y, qs.width + 28, qs.height + 18)];
    bubble.wantsLayer = YES;
    bubble.layer.cornerRadius = std::min<CGFloat>(18, (qs.height + 18) / 2);
    bubble.layer.cornerCurve = kCACornerCurveContinuous;
    bubble.layer.backgroundColor = White(0.09).CGColor;
    q.frameOrigin = NSMakePoint(14, 9);
    [bubble addSubview:q];
    [_doc addSubview:bubble];
    y = NSMaxY(bubble.frame) + 14;
    // Its steps, folded, and what it's doing now.
    NSArray* items = turn[@"items"];
    NSUInteger lastStep = NSNotFound, steps = 0;
    for (NSUInteger i = 0; i < items.count; ++i) {
      if ([items[i][@"kind"] isEqualToString:@"step"]) {
        lastStep = i;
        ++steps;
      }
    }
    const BOOL running = [turn[@"state"] isEqualToString:@"running"];
    const BOOL open = _showSteps || [turn[@"expanded"] boolValue];
    if (steps || running) {
      TsubasaControl* fold = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
      fold.cornerRadius = 8;
      fold.hoverFill = White(0.07);
      NSImageView* star = TsubasaAgentStarView(13, running ? Violet(1) : Violet(0.7));
      star.frame = NSMakeRect(8, 7, 13, 13);
      [fold addSubview:star];
      if (running && last) {
        star.wantsLayer = YES;
        CABasicAnimation* a = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
        a.fromValue = @0;
        a.toValue = @(-M_PI);
        a.duration = 1.6;
        a.repeatCount = HUGE_VALF;
        star.layer.anchorPoint = CGPointMake(0.5, 0.5);
        star.layer.position = CGPointMake(NSMidX(star.frame), NSMidY(star.frame));
        [star.layer addAnimation:a forKey:@"spin"];
      }
      NSString* words = running && last ? (_needsAnswer ? @"Waiting for you" : (_step ?: @"Thinking"))
                                        : [NSString stringWithFormat:@"%lu step%@", static_cast<unsigned long>(steps), steps == 1 ? @"" : @"s"];
      if (running && last && steps) words = [words stringByAppendingFormat:@"  ·  %lu step%@", static_cast<unsigned long>(steps), steps == 1 ? @"" : @"s"];
      NSTextField* l = [self label:words size:12.5 color:running && last ? White(0.78) : White(0.48)];
      const CGFloat lw = std::min<CGFloat>(TsubasaTextWidth(l), textW - 60), lh = l.intrinsicContentSize.height;
      l.frame = NSMakeRect(27, (26 - lh) / 2, lw, lh);
      [fold addSubview:l];
      CGFloat fw = NSMaxX(l.frame) + 8;
      if (steps) {
        NSImageView* chev = TsubasaSymbolView(open ? @"chevron.down" : @"chevron.right", 9, NSFontWeightBold, White(0.4));
        chev.frame = NSMakeRect(fw, 7, 10, 12);
        [fold addSubview:chev];
        fw += 18;
        const NSUInteger index = ti;
        fold.action = ^(TsubasaControl*) {
          TsubasaAgentChat* me = weak;
          if (!me || index >= me->_turns.count) return;
          NSMutableDictionary* t = me->_turns[index];
          t[@"expanded"] = @(![t[@"expanded"] boolValue]);
          [me reloadTranscript];
          [me layout];
        };
      }
      fold.frame = NSMakeRect(X - 8, y, fw, 26);
      [_doc addSubview:fold];
      y += 30;
      if (open && steps) {
        NSMutableAttributedString* list = [[NSMutableAttributedString alloc] init];
        NSFont* mono = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightRegular];
        NSMutableParagraphStyle* para = [[NSMutableParagraphStyle alloc] init];
        para.paragraphSpacing = 3;
        para.headIndent = 14;
        for (NSUInteger i = 0; i < items.count && (lastStep == NSNotFound || i <= lastStep); ++i) {
          NSDictionary* it = items[i];
          const BOOL step = [it[@"kind"] isEqualToString:@"step"];
          NSString* line = step ? [@"› " stringByAppendingString:it[@"text"]] : it[@"text"];
          NSDictionary* a = step ? @{NSFontAttributeName : mono, NSForegroundColorAttributeName : Violet(0.8), NSParagraphStyleAttributeName : para}
                                 : @{NSFontAttributeName : [NSFont systemFontOfSize:12.5], NSForegroundColorAttributeName : White(0.5),
                                     NSParagraphStyleAttributeName : para};
          if (list.length) [list appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:a]];
          [list appendAttributedString:[[NSAttributedString alloc] initWithString:line attributes:a]];
          if (it[@"failed"]) {
            [list appendAttributedString:[[NSAttributedString alloc]
                                             initWithString:[NSString stringWithFormat:@"\n   didn't work: %@", it[@"failed"]]
                                                 attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:11.5],
                                                              NSForegroundColorAttributeName : White(0.38), NSParagraphStyleAttributeName : para}]];
          }
        }
        NSTextView* tv = [self textView:list width:textW - 16];
        TsubasaPassView* box = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(X, y, textW, tv.frame.size.height + 20)];
        box.wantsLayer = YES;
        box.layer.cornerRadius = 12;
        box.layer.cornerCurve = kCACornerCurveContinuous;
        box.layer.backgroundColor = White(0.045).CGColor;
        tv.frameOrigin = NSMakePoint(10, 10);
        [box addSubview:tv];
        [_doc addSubview:box];
        y = NSMaxY(box.frame) + 12;
      }
    }
    // The person is needed: a card with the agent's words and the answers.
    if (turn[@"needs"] && last) {
      TsubasaPassView* card = [[TsubasaPassView alloc] initWithFrame:NSMakeRect(X, y, textW, 92)];
      card.wantsLayer = YES;
      card.layer.cornerRadius = 16;
      card.layer.cornerCurve = kCACornerCurveContinuous;
      card.layer.backgroundColor = Orange(0.13).CGColor;
      card.layer.borderColor = Orange(0.4).CGColor;
      card.layer.borderWidth = 0.75;
      NSTextField* h = TsubasaLabel([NSString stringWithFormat:@"%@ needs you", kName], TsubasaFont(13.5, NSFontWeightSemibold), Orange(1));
      h.frame = NSMakeRect(16, 12, textW - 32, 18);
      NSTextField* m = [self label:turn[@"needs"] size:13 color:White(0.85)];
      m.frame = NSMakeRect(16, 32, textW - 32, 18);
      [card addSubview:h];
      [card addSubview:m];
      TsubasaControl* done = [self button:@"Done, go on" keys:nil primary:YES action:^{ [weak answerNeeds:1]; }];
      done.fill = Orange(0.45);
      done.hoverFill = Orange(0.58);
      TsubasaControl* stop = [self button:@"Stop the agent" keys:nil primary:NO action:^{ [weak stop]; }];
      done.frameOrigin = NSMakePoint(16, 56);
      stop.frameOrigin = NSMakePoint(NSMaxX(done.frame) + 8, 56);
      [card addSubview:done];
      [card addSubview:stop];
      [_doc addSubview:card];
      y = NSMaxY(card.frame) + 14;
    }
    // The answer: what it said after its last step (all of it if it took none).
    NSMutableString* answer = [NSMutableString string];
    for (NSUInteger i = lastStep == NSNotFound ? 0 : lastStep + 1; i < items.count; ++i) {
      if ([items[i][@"kind"] isEqualToString:@"text"]) {
        if (answer.length) [answer appendString:@"\n\n"];
        [answer appendString:items[i][@"text"]];
      }
    }
    if (answer.length) {
      NSTextView* a = [self textView:RenderMarkdown(answer, 14.5) width:textW];
      a.frame = NSMakeRect(X, y, textW, a.frame.size.height);
      [_doc addSubview:a];
      y = NSMaxY(a.frame) + 10;
    }
    // A quiet line: how it ended.
    NSString* note = nil;
    NSString* state = turn[@"state"];
    if ([state isEqualToString:@"error"]) {
      note = turn[@"note"];
    } else if ([state isEqualToString:@"stopped"]) {
      note = @"Stopped";
    } else if ([state isEqualToString:@"done"] && turn[@"seconds"]) {
      note = [NSString stringWithFormat:@"Done in %.0f s", [turn[@"seconds"] doubleValue]];
    }
    // A copy button after a finished answer (its Markdown, as the agent wrote it), then the note.
    CGFloat nx = X;
    if (answer.length && !running) {
      TsubasaControl* copy = [[TsubasaControl alloc] initWithFrame:NSMakeRect(X - 5, y - 3, 24, 22)];
      copy.cornerRadius = 6;
      copy.hoverFill = White(0.08);
      copy.toolTip = @"Copy the answer";
      NSImageView* icon = TsubasaSymbolView(@"doc.on.doc", 11, NSFontWeightMedium, White(0.42));
      icon.frame = NSMakeRect(5, 4, 14, 14);
      [copy addSubview:icon];
      NSString* text = [answer copy];
      __weak NSImageView* weakIcon = icon;
      copy.action = ^(TsubasaControl*) {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
        NSImageView* i = weakIcon;
        i.image = TsubasaSymbol(@"checkmark", 11, NSFontWeightSemibold);
        i.contentTintColor = Violet(1);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          NSImageView* j = weakIcon;
          j.image = TsubasaSymbol(@"doc.on.doc", 11, NSFontWeightMedium);
          j.contentTintColor = White(0.42);
        });
      };
      [_doc addSubview:copy];
      nx = NSMaxX(copy.frame) + 6;
      if (!note) y += 22;
    }
    if (note) {
      NSTextField* n = TsubasaLabel(note, TsubasaFont(12, NSFontWeightRegular), White(0.38));
      n.maximumNumberOfLines = 3;
      n.cell.wraps = YES;
      const CGFloat nw = X + textW - nx - 18;
      n.preferredMaxLayoutWidth = nw;
      const NSSize s = [n sizeThatFits:NSMakeSize(nw, 60)];
      if ([state isEqualToString:@"error"]) {
        NSImageView* i = TsubasaSymbolView(@"exclamationmark.circle", 11, NSFontWeightMedium, White(0.4));
        i.frame = NSMakeRect(nx, y + 1, 13, 14);
        [_doc addSubview:i];
      }
      n.frame = NSMakeRect([state isEqualToString:@"error"] ? nx + 18 : nx, y, nw, s.height);
      [_doc addSubview:n];
      y += std::max<CGFloat>(s.height, nx > X ? 16 : 0) + 8;
    }
    y += 14;
  }
  _doc.frame = NSMakeRect(0, 0, W, y);
  if (_shown) [self layout];
  if (atEnd || _task) [_doc scrollPoint:NSMakePoint(0, std::max<CGFloat>(0, y - _scroll.contentSize.height))];
}

// --- Saved chats and their list ---

// Each chat question as plain parts: words, and pages (tab, title, url, letter).
- (NSArray*)segmentsOf:(NSAttributedString*)q {
  NSMutableArray* out = [NSMutableArray array];
  [q enumerateAttributesInRange:NSMakeRange(0, q.length)
                        options:0
                     usingBlock:^(NSDictionary* attrs, NSRange r, BOOL*) {
                       NSTextAttachment* a = attrs[NSAttachmentAttributeName];
                       if ([a.attachmentCell isKindOfClass:TsubasaChipCell.class]) {
                         TsubasaChipCell* c = static_cast<TsubasaChipCell*>(a.attachmentCell);
                         NSDictionary* page = [self pageInfo:c.tab];
                         [out addObject:@{@"tab" : @(c.tab), @"title" : c.chipTitle ?: @"", @"url" : page[@"url"] ?: @"", @"letter" : c.letter ?: @""}];
                       } else {
                         [out addObject:@{@"text" : [q.string substringWithRange:r]}];
                       }
                     }];
  return out;
}

- (NSAttributedString*)questionFromSegments:(NSArray*)segments {
  NSMutableAttributedString* s = [[NSMutableAttributedString alloc] init];
  NSFont* font = [NSFont systemFontOfSize:19];
  for (NSDictionary* seg in segments) {
    if (![seg isKindOfClass:NSDictionary.class]) continue;
    if (seg[@"tab"]) {
      NSDictionary* open = [self pageInfo:[seg[@"tab"] unsignedLongLongValue]];
      NSDictionary* page = open ?: @{@"tab" : seg[@"tab"], @"title" : seg[@"title"] ?: @"", @"letter" : seg[@"letter"] ?: @"", @"rgb" : White(0.3)};
      [s appendAttributedString:[self chipFor:page font:font]];
    } else if ([seg[@"text"] isKindOfClass:NSString.class]) {
      [s appendAttributedString:[[NSAttributedString alloc] initWithString:seg[@"text"]]];
    }
  }
  return s;
}

- (void)saveChat {
  if (!_turns.count || ([_origin isEqualToString:@"terminal"] && !_session)) return;
  if (!_chatId) _chatId = _session ?: NSUUID.UUID.UUIDString;
  NSMutableArray* turns = [NSMutableArray array];
  for (NSDictionary* t in _turns) {
    NSMutableDictionary* d = [NSMutableDictionary dictionary];
    d[@"q"] = [self segmentsOf:t[@"q"]];
    d[@"items"] = t[@"items"] ?: @[];
    for (NSString* k in @[ @"state", @"note", @"seconds" ]) {
      if (t[k]) d[k] = t[k];
    }
    [turns addObject:d];
  }
  NSString* title = [[_turns.firstObject[@"q"] string] stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"%C", (unichar)NSAttachmentCharacter] withString:@""];
  NSMutableArray* pageTitles = [NSMutableArray array];
  for (NSDictionary* seg in turns.firstObject[@"q"]) {
    if (seg[@"tab"]) [pageTitles addObject:seg[@"title"]];
  }
  title = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (pageTitles.count) title = [NSString stringWithFormat:@"%@ · %@", title, [pageTitles componentsJoinedByString:@", "]];
  NSMutableDictionary* chat = [@{@"id" : _chatId, @"origin" : _origin ?: @"tsubasa", @"title" : title ?: @"A chat",
                                 @"updated" : @(NSDate.date.timeIntervalSince1970), @"turns" : turns} mutableCopy];
  if (_session) chat[@"session"] = _session;
  if (_cwd) chat[@"cwd"] = _cwd;
  WriteJSONFile([ChatsDir() stringByAppendingPathComponent:[_chatId stringByAppendingPathExtension:@"json"]], chat);
}

// The chats: Tsubasa's (saved here) and terminal agents' that used the browser (found in Claude
// Code's transcripts, by the folders the engine saw them in), newest first. Off the main thread.
+ (NSArray<NSDictionary*>*)findChats {
  NSFileManager* fm = NSFileManager.defaultManager;
  NSString* dir = ChatsDir();
  NSMutableArray* out = [NSMutableArray array];
  NSMutableSet* sessions = [NSMutableSet set];
  for (NSString* name in [fm contentsOfDirectoryAtPath:dir error:nil]) {
    if (![name.pathExtension isEqualToString:@"json"] || [name isEqualToString:@"terminal.json"]) continue;
    NSDictionary* c = ReadJSONFile([dir stringByAppendingPathComponent:name]);
    if (![c isKindOfClass:NSDictionary.class] || ![c[@"turns"] count]) continue;
    NSMutableDictionary* row = [@{@"kind" : @"saved", @"file" : [dir stringByAppendingPathComponent:name], @"title" : c[@"title"] ?: @"A chat",
                                  @"updated" : c[@"updated"] ?: @0, @"origin" : c[@"origin"] ?: @"tsubasa",
                                  @"turns" : @([c[@"turns"] count])} mutableCopy];
    if (c[@"cwd"]) row[@"cwd"] = c[@"cwd"];
    // The sites it was about (its messages' pages), one each, first ones first.
    NSMutableArray* sites = [NSMutableArray array];
    NSMutableSet* hosts = [NSMutableSet set];
    for (NSDictionary* t in c[@"turns"]) {
      if (![t isKindOfClass:NSDictionary.class]) continue;
      for (NSDictionary* seg in t[@"q"]) {
        if (![seg isKindOfClass:NSDictionary.class] || ![seg[@"url"] isKindOfClass:NSString.class]) continue;
        NSString* host = [NSURL URLWithString:seg[@"url"]].host.lowercaseString;
        if ([host hasPrefix:@"www."]) host = [host substringFromIndex:4];
        if (!host.length || [hosts containsObject:host]) continue;
        [hosts addObject:host];
        [sites addObject:@{@"url" : seg[@"url"], @"host" : host}];
      }
    }
    if (sites.count) row[@"sites"] = sites;
    [out addObject:row];
    if (c[@"session"]) [sessions addObject:c[@"session"]];
  }
  NSArray* terminals = ReadJSONFile([dir stringByAppendingPathComponent:@"terminal.json"]);
  NSMutableSet* seen = [NSMutableSet set];
  for (NSDictionary* t in [terminals isKindOfClass:NSArray.class] ? terminals : @[]) {
    if (![t[@"agent"] isEqual:@"Claude"] || ![t[@"cwd"] isKindOfClass:NSString.class]) continue;
    NSString* proj = ClaudeProjectDir(t[@"cwd"]);
    const double first = [t[@"first"] doubleValue] - 120;
    for (NSString* name in [fm contentsOfDirectoryAtPath:proj error:nil]) {
      if (![name.pathExtension isEqualToString:@"jsonl"]) continue;
      NSString* session = name.stringByDeletingPathExtension;
      if ([sessions containsObject:session] || [seen containsObject:session]) continue;
      NSString* path = [proj stringByAppendingPathComponent:name];
      NSDate* modified = [fm attributesOfItemAtPath:path error:nil].fileModificationDate;
      if (modified.timeIntervalSince1970 < first) continue;
      NSData* data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
      if (!data || [data rangeOfData:[@"\"command\":\"tsubasa " dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, data.length)].location == NSNotFound) {
        continue;
      }
      [seen addObject:session];
      NSString* title = nil;
      NSArray* turns = TurnsFromTranscript(path, &title);
      if (!turns.count) continue;
      [out addObject:@{@"kind" : @"terminal", @"file" : path, @"session" : session, @"cwd" : t[@"cwd"], @"title" : title,
                       @"updated" : @(modified.timeIntervalSince1970), @"origin" : @"terminal", @"turns" : @(turns.count),
                       @"agent" : t[@"agent"]}];
    }
  }
  [out sortUsingComparator:^NSComparisonResult(NSDictionary* a, NSDictionary* b) {
    return [b[@"updated"] compare:a[@"updated"]];
  }];
  return out;
}

- (NSArray<NSDictionary*>*)listShown {
  NSString* q = [[_input.textStorage.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
  if (!q.length) return _list ?: @[];
  NSMutableArray* out = [NSMutableArray array];
  for (NSDictionary* c in _list) {
    if ([[c[@"title"] lowercaseString] containsString:q] || [[[c[@"cwd"] lastPathComponent] lowercaseString] containsString:q]) [out addObject:c];
  }
  return out;
}

- (void)showList {
  if (_listing) return;
  _listing = YES;
  _draft = [_input.textStorage copy];
  [_input.textStorage setAttributedString:[[NSAttributedString alloc] init]];
  _input.placeholder = @"Search your agent chats and watches…";
  [self closePicker];
  _listSel = 0;
  const NSUInteger token = ++_listToken;
  [self reloadTranscript];
  [self buildFooter];
  [self layout];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSArray* found = [TsubasaAgentChat findChats];
    dispatch_async(dispatch_get_main_queue(), ^{
      if (token != self->_listToken) return;
      self->_list = found;
      [self reloadTranscript];
      [self layout];
    });
  });
}

- (void)leaveList {
  if (!_listing) return;
  _listing = NO;
  ++_listToken;
  [_input.textStorage setAttributedString:_draft ?: [[NSAttributedString alloc] init]];
  _draft = nil;
  _input.placeholder = [NSString stringWithFormat:@"Ask %@…   @ adds a page", kName];
  [_input setNeedsDisplay:YES];
  [self reloadTranscript];
  [self buildFooter];
  [self layout];
}

// Opens a chat from the list: the conversation as it was, ready to carry on.
- (void)openListed:(NSDictionary*)c {
  // The chat that's working stays (another can be opened once it's done).
  const BOOL current = (_chatId && [c[@"file"] hasSuffix:[_chatId stringByAppendingPathExtension:@"json"]]) ||
                       (_session && [c[@"session"] isEqual:_session]);
  if (current) {
    [self leaveList];
    return;
  }
  if (_task) {
    NSBeep();
    return;
  }
  [self finishPages];
  [_turns removeAllObjects];
  [_pages removeAllObjects];
  [_allowed removeAllObjects];
  _session = nil;
  _chatId = nil;
  _cwd = c[@"cwd"];
  _origin = c[@"origin"];
  if ([c[@"kind"] isEqualToString:@"saved"]) {
    NSDictionary* chat = ReadJSONFile(c[@"file"]);
    _chatId = chat[@"id"];
    _session = chat[@"session"];
    _cwd = chat[@"cwd"];
    for (NSDictionary* t in chat[@"turns"]) {
      NSMutableDictionary* turn = [t mutableCopy];
      turn[@"q"] = [self questionFromSegments:t[@"q"]];
      NSMutableArray* items = [NSMutableArray array];
      for (NSDictionary* it in t[@"items"]) [items addObject:[it mutableCopy]];
      turn[@"items"] = items;
      if ([turn[@"state"] isEqualToString:@"running"]) turn[@"state"] = @"stopped";
      [_turns addObject:turn];
      for (NSDictionary* seg in t[@"q"]) {
        if (seg[@"tab"] && [self pageInfo:[seg[@"tab"] unsignedLongLongValue]]) {
          [_pages addObject:seg[@"tab"]];
          [_allowed addObject:seg[@"tab"]];
        }
      }
    }
  } else {
    _session = c[@"session"];
    _chatId = _session;
    [_turns addObjectsFromArray:TurnsFromTranscript(c[@"file"], nil)];
  }
  _lastActivity = NSDate.date;
  _listing = NO;
  ++_listToken;
  _draft = nil;
  [_input.textStorage setAttributedString:[[NSAttributedString alloc] init]];
  _input.placeholder = [_origin isEqualToString:@"terminal"] ? [NSString stringWithFormat:@"Carry on this chat with %@…", kName]
                                                             : [NSString stringWithFormat:@"Ask %@…   @ adds a page", kName];
  [self reloadTranscript];
  [self buildFooter];
  [self layout];
  [_host agentChatChanged];
}

- (void)buildList:(CGFloat)W {
  __weak TsubasaAgentChat* weak = self;
  const CGFloat X = 14;
  CGFloat y = 12;
  NSArray* shown = [self listShown];
  y = [self buildWatches:W y:y];
  const CGFloat chatsTop = y;
  if (!_list) {
    NSTextField* l = TsubasaLabel(@"Looking for your chats…", TsubasaFont(13, NSFontWeightRegular), White(0.42));
    l.frame = NSMakeRect(28, y + 6, W - 56, 18);
    [_doc addSubview:l];
    y += 40;
  } else if (!shown.count) {
    NSString* none = _list.count ? @"No chat matches." : @"No chats yet. Ask an agent from ⌘T or ⌘L; chats with Claude Code in a terminal that used Tsubasa show up here too.";
    NSTextField* l = TsubasaLabel(none, TsubasaFont(13, NSFontWeightRegular), White(0.42));
    l.maximumNumberOfLines = 2;
    l.cell.wraps = YES;
    l.preferredMaxLayoutWidth = W - 56;
    const NSSize s = [l sizeThatFits:NSMakeSize(W - 56, 60)];
    l.frame = NSMakeRect(28, y + 6, W - 56, s.height);
    [_doc addSubview:l];
    y += s.height + 24;
  }
  _listSel = std::min<NSUInteger>(_listSel, shown.count ? shown.count - 1 : 0);
  for (NSUInteger i = 0; i < shown.count; ++i) {
    NSDictionary* c = shown[i];
    const BOOL terminal = [c[@"origin"] isEqualToString:@"terminal"];
    const BOOL current = (_chatId && [c[@"file"] hasSuffix:[_chatId stringByAppendingPathExtension:@"json"]]) ||
                         (_session && [c[@"session"] isEqual:_session]);
    const BOOL blocked = _task && !current;
    TsubasaControl* row = [[TsubasaControl alloc] initWithFrame:NSMakeRect(X, y, W - 2 * X, 52)];
    row.cornerRadius = 13;
    row.pressScale = 0.99;
    row.fill = i == _listSel ? White(0.11) : nil;
    row.hoverFill = White(0.07);
    row.alphaValue = blocked ? 0.45 : 1;
    // Its sites' icons, stacked when it was about several (up to 3); else the agent's mark.
    NSArray* sites = c[@"sites"];
    CGFloat textX = 42;
    if (sites.count && !terminal) {
      const NSUInteger n = std::min<NSUInteger>(sites.count, 3);
      const CGFloat s = 20, step = 11;
      for (NSInteger k = n - 1; k >= 0; --k) {  // the first on top
        NSString* url = sites[k][@"url"];
        NSString* host = sites[k][@"host"];
        NSView* ring = [[NSView alloc] initWithFrame:NSMakeRect(12 + k * step - 1.5, 16 - 1.5, s + 3, s + 3)];
        ring.wantsLayer = YES;
        ring.layer.cornerRadius = (s + 3) / 2 * 0.5;
        ring.layer.cornerCurve = kCACornerCurveContinuous;
        ring.layer.backgroundColor = [NSColor colorWithWhite:0.12 alpha:1].CGColor;
        TsubasaFavicon* fav = [[TsubasaFavicon alloc] initWithFrame:NSMakeRect(1.5, 1.5, s, s)];
        __weak TsubasaFavicon* weakFav = fav;
        // The site's own name ("en.wikipedia.org" → W), not a subdomain's.
        NSArray* labels = [host componentsSeparatedByString:@"."];
        const BOOL named = [host rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location != NSNotFound;
        NSString* name = named && labels.count >= 2 ? labels[labels.count - 2] : host;
        NSString* letter = name.length ? [name substringToIndex:1].uppercaseString : @"?";
        const TsubasaRgb gray{0.32f, 0.32f, 0.36f};
        NSImage* image = [_host iconForSite:url
                                       done:^(NSImage* got) {
                                         [weakFav setImage:got letter:letter rgb:gray];
                                       }];
        [fav setImage:image letter:letter rgb:gray];
        [ring addSubview:fav];
        [row addSubview:ring];
      }
      textX = std::max<CGFloat>(42, 12 + (n - 1) * step + s + 12);
    } else {
      NSImageView* icon = terminal ? TsubasaSymbolView(@"terminal", 13, NSFontWeightMedium, White(0.6)) : TsubasaAgentStarView(15, Violet(1));
      icon.frame = NSMakeRect(14, 18, 16, 16);
      [row addSubview:icon];
    }
    NSString* title = [[c[@"title"] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
    NSTextField* t = [self label:title size:13.5 color:White(0.94)];
    t.font = TsubasaFont(13.5, NSFontWeightMedium);
    NSString* when = WhenText([c[@"updated"] doubleValue]);
    NSTextField* w = [self label:current && _task ? @"Working…" : when size:12 color:current && _task ? Violet(1) : White(0.4)];
    const CGFloat ww = TsubasaTextWidth(w);
    w.frame = NSMakeRect(W - 2 * X - 16 - ww, 9, ww, 17);
    t.frame = NSMakeRect(textX, 8, W - 2 * X - textX - ww - 28, 19);
    const NSUInteger n = [c[@"turns"] unsignedIntegerValue];
    NSString* where = terminal ? [NSString stringWithFormat:@"Terminal · %@ · %@", c[@"agent"] ?: @"Claude", [c[@"cwd"] lastPathComponent] ?: @""]
                               : @"In Tsubasa";
    NSTextField* sub = [self label:[NSString stringWithFormat:@"%@ · %lu message%@", where, static_cast<unsigned long>(n), n == 1 ? @"" : @"s"]
                              size:12
                             color:White(0.42)];
    sub.frame = NSMakeRect(textX, 28, W - 2 * X - textX - 18, 16);
    for (NSView* v in @[ t, w, sub ]) [row addSubview:v];
    row.action = ^(TsubasaControl*) {
      TsubasaAgentChat* me = weak;
      if (me) [me openListed:c];
    };
    [_doc addSubview:row];
    y += 54;
  }
  y += 8;
  _doc.frame = NSMakeRect(0, 0, W, y);
  if (_shown) [self layout];
  // The chosen row in view.
  if (_listSel < shown.count) [_doc scrollRectToVisible:NSMakeRect(0, chatsTop + 54 * _listSel - 6, W, 64)];
}

// Page watches, above the chats: what each waits for, what the page says, and its state. A click
// opens the page; × stops it; one that happened can be watched again.
- (CGFloat)buildWatches:(CGFloat)W y:(CGFloat)y {
  NSArray<NSDictionary*>* rows = TsubasaWatchRows();
  NSString* q = [[_input.textStorage.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
  if (q.length) {
    rows = [rows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary* w, NSDictionary*) {
      return [[w[@"what"] lowercaseString] containsString:q] || [[w[@"site"] lowercaseString] containsString:q] ||
             [[w[@"title"] lowercaseString] containsString:q];
    }]];
  }
  if (!rows.count) return y;
  __weak TsubasaAgentChat* weak = self;
  const CGFloat X = 14;
  auto header = [&](NSString* text) {
    NSTextField* h = [self label:text size:11.5 color:White(0.4)];
    h.font = TsubasaFont(11.5, NSFontWeightSemibold);
    h.frame = NSMakeRect(28, y + 4, W - 56, 16);
    [_doc addSubview:h];
    y += 26;
  };
  header(@"Watching");
  for (NSDictionary* w in rows) {
    NSString* state = w[@"state"];
    const BOOL fired = [state isEqualToString:@"fired"], broken = [state isEqualToString:@"broken"];
    NSString* wid = w[@"id"];
    TsubasaControl* row = [[TsubasaControl alloc] initWithFrame:NSMakeRect(X, y, W - 2 * X, 52)];
    row.cornerRadius = 13;
    row.pressScale = 0.99;
    row.fill = fired ? [NSColor colorWithSRGBRed:0.3 green:0.9 blue:0.75 alpha:0.10] : nil;
    row.hoverFill = White(0.07);
    NSColor* tint = fired ? [NSColor colorWithSRGBRed:0.3 green:0.9 blue:0.75 alpha:1]
                          : broken ? [NSColor colorWithSRGBRed:1 green:0.64 blue:0.24 alpha:1] : White(0.6);
    NSImageView* icon = TsubasaSymbolView(fired ? @"checkmark.circle.fill" : broken ? @"exclamationmark.triangle" : @"eye", 13, NSFontWeightMedium, tint);
    icon.frame = NSMakeRect(14, 18, 16, 16);
    [row addSubview:icon];
    // Right: × (stop), and "Watch again" once it happened or broke.
    CGFloat r = W - 2 * X - 10;
    auto button = [&](NSString* symbol, NSString* title, void (^action)(void)) {
      TsubasaControl* b = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
      b.cornerRadius = 8;
      b.hoverFill = White(0.12);
      NSImageView* i = TsubasaSymbolView(symbol, 10.5, NSFontWeightSemibold, White(0.6));
      CGFloat bw = 24;
      if (title) {
        NSTextField* l = TsubasaLabel(title, TsubasaFont(11.5, NSFontWeightMedium), White(0.7));
        const CGFloat lh = l.intrinsicContentSize.height;
        i.frame = NSMakeRect(7, 5, 14, 14);
        l.frame = NSMakeRect(24, (24 - lh) / 2, TsubasaTextWidth(l), lh);
        [b addSubview:l];
        bw = NSMaxX(l.frame) + 9;
      } else {
        i.frame = NSMakeRect(5, 5, 14, 14);
      }
      [b addSubview:i];
      b.frame = NSMakeRect(r - bw, 14, bw, 24);
      b.action = ^(TsubasaControl*) { action(); };
      [row addSubview:b];
      r -= bw + 4;
    };
    button(@"xmark", nil, ^{ TsubasaWatchRemove(wid); });
    if (fired || broken) button(@"arrow.clockwise", fired ? @"Watch again" : @"Retry", ^{ TsubasaWatchAgain(wid); });
    NSTextField* t = [self label:w[@"what"] size:13.5 color:White(0.94)];
    t.font = TsubasaFont(13.5, NSFontWeightMedium);
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    t.frame = NSMakeRect(42, 8, r - 42 - 6, 19);
    NSTextField* sub = [self label:[NSString stringWithFormat:@"%@ · %@", w[@"site"], w[@"status"]] size:12 color:fired ? tint : White(0.42)];
    sub.lineBreakMode = NSLineBreakByTruncatingTail;
    sub.frame = NSMakeRect(42, 28, r - 42 - 6, 16);
    [row addSubview:t];
    [row addSubview:sub];
    row.action = ^(TsubasaControl*) {
      TsubasaAgentChat* me = weak;
      if (!me) return;
      [me hide];
      TsubasaWatchOpen(wid);
    };
    [_doc addSubview:row];
    y += 54;
  }
  y += 8;
  header(@"Chats");
  return y;
}

// --- The footer ---

- (void)buildFooter {
  for (NSView* v in [_footer.subviews copy]) [v removeFromSuperview];
  TsubasaLook look = {};
  look.dark = 1;
  look.fg = TsubasaRgb{1, 1, 1};
  CGFloat x = 22;
  NSArray<NSArray<NSString*>*>* hints = _listing ? @[ @[ @"↑ ↓", @"choose" ], @[ @"↵", @"open" ], @[ @"esc", @"back" ] ]
                                                  : @[ @[ @"@", @"add a page" ], @[ @"⇧ ↵", @"new line" ],
                                                       @[ @"esc", _task ? @"keep working in the background" : @"close" ] ];
  for (NSArray<NSString*>* h in hints) {
    NSView* caps = TsubasaKeycaps(h[0], look, 16);
    caps.frameOrigin = NSMakePoint(x, (kFooterH - 16) / 2);
    caps.alphaValue = 0.8;
    NSTextField* l = TsubasaLabel(h[1], TsubasaFont(11, NSFontWeightRegular), White(0.36));
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(NSMaxX(caps.frame) + 5, (kFooterH - lh) / 2, TsubasaTextWidth(l), lh);
    [_footer addSubview:caps];
    [_footer addSubview:l];
    x = NSMaxX(l.frame) + 16;
  }
  // Right: Stop (while it works), Show steps, New chat.
  __weak TsubasaAgentChat* weak = self;
  const CGFloat W = [self panelWidth];
  CGFloat r = W - 16;
  auto place = [&](NSString* title, NSString* symbol, BOOL on, void (^action)(void)) {
    TsubasaControl* b = [[TsubasaControl alloc] initWithFrame:NSZeroRect];
    b.cornerRadius = 8;
    b.hoverFill = White(0.1);
    b.fill = on ? White(0.1) : nil;
    NSImageView* i = TsubasaSymbolView(symbol, 10.5, NSFontWeightMedium, on ? White(0.85) : White(0.5));
    i.frame = NSMakeRect(8, 5, 14, 14);
    NSTextField* l = TsubasaLabel(title, TsubasaFont(11.5, NSFontWeightMedium), on ? White(0.85) : White(0.5));
    const CGFloat lh = l.intrinsicContentSize.height;
    l.frame = NSMakeRect(26, (24 - lh) / 2, TsubasaTextWidth(l), lh);
    [b addSubview:i];
    [b addSubview:l];
    const CGFloat w = NSMaxX(l.frame) + 9;
    b.frame = NSMakeRect(r - w, (kFooterH - 24) / 2, w, 24);
    b.action = ^(TsubasaControl*) { action(); };
    [self->_footer addSubview:b];
    r -= w + 6;
  };
  if (_listing) {
    if (!_task) place(@"New chat", @"square.and.pencil", NO, ^{ [weak newChat]; });
    return;
  }
  if (_turns.count && !_task) place(@"New chat", @"square.and.pencil", NO, ^{ [weak newChat]; });
  place(@"All chats  ⌘[", @"bubble.left.and.bubble.right", NO, ^{ [weak showList]; });
  place(@"Show steps", _showSteps ? @"checkmark" : @"list.bullet", _showSteps, ^{
    TsubasaAgentChat* me = weak;
    if (!me) return;
    me->_showSteps = !me->_showSteps;
    [me reloadTranscript];
    [me buildFooter];
  });
  if (_task) place(@"Stop  ⌘.", @"stop.fill", NO, ^{ [weak stop]; });
}

// --- Keys (the window controller asks first) ---

// 0: not the chat's; 1: taken; 2: the field's (let it through).
- (int)key:(NSEvent*)event {
  if (!_shown) return 0;
  const NSEventModifierFlags m = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
  NSString* c = event.charactersIgnoringModifiers.lowercaseString ?: @"";
  if (event.keyCode == 53) {
    if (_listing) {
      [self leaveList];
    } else {
      [self dismiss];
    }
    return 1;
  }
  if (m & NSEventModifierFlagCommand) {
    if ([c isEqualToString:@"."]) {
      [self stop];
      return 1;
    }
    if ([c isEqualToString:@"n"] && !_task) {
      [self newChat];
      return 1;
    }
    if ([c isEqualToString:@"["]) {
      if (_listing) {
        [self leaveList];
      } else {
        [self showList];
      }
      return 1;
    }
    if (event.keyCode == 36 || event.keyCode == 76) {
      [self send];
      return 1;
    }
    if ([@[ @"a", @"c", @"v", @"x", @"z" ] containsObject:c] || event.keyCode == 51 || event.keyCode == 123 || event.keyCode == 124 ||
        event.keyCode == 125 || event.keyCode == 126) {
      return 2;
    }
    // Anything else of Tsubasa's (⌘T, ⌘L…): the chat steps aside first.
    [self minimizeOrHideNow];
    return 0;
  }
  // Typing goes to the field, wherever the click left the keyboard.
  NSResponder* r = _input.window.firstResponder;
  if (r != _input && !(event.keyCode == 125 || event.keyCode == 126)) {
    BOOL selectable = [r isKindOfClass:NSTextView.class] && [static_cast<NSView*>(r) isDescendantOf:_panel];
    if (!selectable || event.characters.length) [_input.window makeFirstResponder:_input];
  }
  return 2;
}

- (void)minimizeOrHideNow {
  if (_task || _needsAnswer) {
    [self minimize];
    return;
  }
  _shown = NO;
  ++_token;
  [self stopWatching];
  [self closePicker];
  for (NSView* v in @[ _panel, _scrim, _blur ]) {
    v.alphaValue = 0;
    v.hidden = YES;
  }
  [_host agentChatChanged];
}

- (void)rootResized {
  if (_shown) {
    [self reloadTranscript];
    [self buildFooter];
    [self layout];
  }
}

- (void)prefill:(NSString*)text {
  if (_task || _listing) return;
  NSString* typed = [_input.textStorage.string stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""];
  if ([typed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) return;
  NSString* s = _input.textStorage.length && ![_input.textStorage.string hasSuffix:@" "] ? [@" " stringByAppendingString:text] : text;
  [_input.textStorage appendAttributedString:[[NSAttributedString alloc] initWithString:s attributes:_input.typingAttributes]];
  _input.selectedRange = NSMakeRange(_input.textStorage.length, 0);
  [self textDidChange:[NSNotification notificationWithName:NSTextDidChangeNotification object:_input]];
}

- (void)watchesChanged {
  if (_listing && _shown) [self reloadTranscript];
}

- (void)typeForTest:(NSString*)text {
  if ([text isEqualToString:@"\n"]) {
    [self textView:_input doCommandBySelector:@selector(insertNewline:)];
    return;
  }
  [_input insertText:text replacementRange:_input.selectedRange];
}

- (void)askForTest:(NSString*)question {
  [_input.textStorage appendAttributedString:[[NSAttributedString alloc] initWithString:question attributes:_input.typingAttributes]];
  [self send];
}

@end

namespace {
TsubasaAgentChat* g_chat;
}

void TsubasaAgentChatOpen(id<TsubasaViewsHost> host, NSView* root, TsubasaTab page) {
  if (!g_chat) g_chat = [[TsubasaAgentChat alloc] initWithRoot:root host:host];
  [g_chat openWithPage:page];
}

void TsubasaAgentChatOpenList(id<TsubasaViewsHost> host, NSView* root) {
  if (!g_chat) g_chat = [[TsubasaAgentChat alloc] initWithRoot:root host:host];
  [g_chat openWithPage:0];
  [g_chat showList];
}

// An agent in a terminal used the browser: noted (by its process and folder) for the list.
void TsubasaAgentChatsNoteTerminal(NSString* agent, pid_t pid, NSString* cwd) {
  static NSMutableArray* notes;
  static double lastWrite;
  NSString* path = [ChatsDir() stringByAppendingPathComponent:@"terminal.json"];
  if (!notes) {
    id read = ReadJSONFile(path);
    notes = [read isKindOfClass:NSMutableArray.class] ? read : [NSMutableArray array];
  }
  const double now = NSDate.date.timeIntervalSince1970;
  NSMutableDictionary* found = nil;
  for (NSMutableDictionary* n in notes) {
    if ([n[@"pid"] intValue] == pid && [n[@"cwd"] isEqual:cwd]) found = n;
  }
  if (!found) {
    found = [@{@"agent" : agent, @"pid" : @(pid), @"cwd" : cwd, @"first" : @(now)} mutableCopy];
    [notes addObject:found];
    while (notes.count > 300) [notes removeObjectAtIndex:0];
  } else if (now - lastWrite < 30) {
    found[@"last"] = @(now);
    return;  // written a moment ago
  }
  found[@"last"] = @(now);
  lastWrite = now;
  WriteJSONFile(path, notes);
}

BOOL TsubasaAgentChatShown(void) {
  return g_chat.shown;
}

BOOL TsubasaAgentChatRunning(void) {
  return g_chat.running;
}

int TsubasaAgentChatKey(NSEvent* event) {
  return g_chat ? [g_chat key:event] : 0;
}

BOOL TsubasaAgentChatContains(NSView* view) {
  return [g_chat contains:view];
}

NSDictionary<NSString*, id>* TsubasaAgentChatCapsule(void) {
  return [g_chat capsule];
}

BOOL TsubasaAgentChatCapsuleClicked(void) {
  if (!g_chat || ![g_chat hasTurns]) return NO;
  [g_chat restore];
  return YES;
}

void TsubasaAgentChatNeeds(NSString* message, void (^answer)(uint32_t)) {
  if (g_chat.running) [g_chat needs:message answer:answer];
}

void TsubasaAgentChatAnswered(void) {
  [g_chat needsAnsweredElsewhere];
}

void TsubasaAgentChatResized(void) {
  [g_chat rootResized];
}

void TsubasaAgentChatType(NSString* text) {
  [g_chat typeForTest:text];
}

void TsubasaAgentChatPrefill(NSString* text) {
  [g_chat prefill:text];
}

void TsubasaAgentChatWatchesChanged(void) {
  [g_chat watchesChanged];
}

void TsubasaAgentChatAsk(NSString* question) {
  [g_chat askForTest:question];
}
