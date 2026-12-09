// Settings › Agents: the agents installed on this Mac and connecting them to Tsubasa. Connecting
// only adds Tsubasa's own entry to an agent's settings (everything else in them stays as it was):
//  - the `tsubasa` command on the PATH (~/.local/bin/tsubasa, a link to the one in the app);
//  - Claude Code: the tsubasa-browser skill (~/.agents/skills, linked into ~/.claude/skills, as the
//    person's other skills are), and `tsubasa` allowed to run without a prompt each time;
//  - Antigravity, OpenCode, Codex: an MCP server, `tsubasa mcp` (one tool).

#import <Foundation/Foundation.h>

#include "tsubasa_views.h"

namespace {

NSString* Home() {
  return NSHomeDirectory();
}

NSFileManager* FM() {
  return NSFileManager.defaultManager;
}

// Where the build work lives, as chromium/env.sh finds it: $TSUBASA_WORK, else the first line of
// ~/.config/tsubasa/work, else ~/tsubasa-work.
NSString* WorkDir() {
  if (const char* env = getenv("TSUBASA_WORK")) return @(env);
  NSString* conf = [Home() stringByAppendingPathComponent:@".config/tsubasa/work"];
  NSString* text = [NSString stringWithContentsOfFile:conf encoding:NSUTF8StringEncoding error:nil];
  NSString* line = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject
      stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
  if (line.length) return line.stringByExpandingTildeInPath;
  return [Home() stringByAppendingPathComponent:@"tsubasa-work"];
}

// The app's own `tsubasa` (Contents/Helpers), else TSUBASA_CLI, else a dev build's (Cargo's output
// in CARGO_TARGET_DIR, else in the work folder, where the scripts put it).
NSString* CLI() {
  NSString* bundled = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/tsubasa"];
  if ([FM() isExecutableFileAtPath:bundled]) return bundled;
  if (const char* env = getenv("TSUBASA_CLI")) return @(env);
  const char* target = getenv("CARGO_TARGET_DIR");
  NSString* dev = target ? [@(target) stringByAppendingPathComponent:@"release/tsubasa"]
                         : [WorkDir() stringByAppendingPathComponent:@"cache/tsubasa-target/release/tsubasa"];
  return [FM() isExecutableFileAtPath:dev] ? dev : nil;
}

NSString* Link() {
  return [Home() stringByAppendingPathComponent:@".local/bin/tsubasa"];
}

NSMutableDictionary* ReadJSON(NSString* path) {
  NSData* d = [NSData dataWithContentsOfFile:path];
  id v = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil] : nil;
  return [v isKindOfClass:NSMutableDictionary.class] ? v : nil;
}

BOOL WriteJSON(NSString* path, NSDictionary* json) {
  NSData* d = [NSJSONSerialization dataWithJSONObject:json options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
  return d && [d writeToFile:path atomically:YES];
}

NSArray<NSString*>* AntigravityConfigs() {
  NSMutableArray* out = [NSMutableArray array];
  for (NSString* sub in @[ @".gemini/antigravity/mcp_config.json", @".gemini/antigravity-ide/mcp_config.json" ]) {
    NSString* p = [Home() stringByAppendingPathComponent:sub];
    if ([FM() fileExistsAtPath:p]) [out addObject:p];
  }
  return out;
}

NSString* OpenCodeConfig() {
  return [Home() stringByAppendingPathComponent:@".config/opencode/opencode.json"];
}

NSString* CodexConfig() {
  return [Home() stringByAppendingPathComponent:@".codex/config.toml"];
}

BOOL LinkCLI(NSString** error) {
  NSString* cli = CLI();
  if (!cli) {
    *error = @"The tsubasa command isn't in this copy of Tsubasa.";
    return NO;
  }
  NSString* link = Link();
  [FM() createDirectoryAtPath:link.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  NSString* existing = [FM() destinationOfSymbolicLinkAtPath:link error:nil];
  if ([existing isEqualToString:cli]) return YES;
  if ([FM() fileExistsAtPath:link] && !existing) {
    *error = @"~/.local/bin/tsubasa is already something else; left alone.";
    return NO;
  }
  [FM() removeItemAtPath:link error:nil];
  return [FM() createSymbolicLinkAtPath:link withDestinationPath:cli error:nil];
}

BOOL ClaudeConnected() {
  return [FM() fileExistsAtPath:[Home() stringByAppendingPathComponent:@".claude/skills/tsubasa-browser/SKILL.md"]] &&
         [FM() fileExistsAtPath:Link()];
}

BOOL ConnectClaude(NSString** error) {
  if (!LinkCLI(error)) return NO;
  // The skill, as the command writes it (~/.agents/skills, linked into ~/.claude/skills).
  NSTask* task = [[NSTask alloc] init];
  task.executableURL = [NSURL fileURLWithPath:CLI()];
  task.arguments = @[ @"skill", @"install" ];
  task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
  NSError* e = nil;
  if (![task launchAndReturnError:&e]) {
    *error = e.localizedDescription;
    return NO;
  }
  [task waitUntilExit];
  if (task.terminationStatus != 0) {
    *error = @"The skill couldn't be written.";
    return NO;
  }
  // `tsubasa` runs without a prompt each time (Claude Code's permissions, in its own settings).
  NSString* settings = [Home() stringByAppendingPathComponent:@".claude/settings.json"];
  NSMutableDictionary* json = ReadJSON(settings) ?: [NSMutableDictionary dictionary];
  NSMutableDictionary* perms = [json[@"permissions"] isKindOfClass:NSMutableDictionary.class] ? json[@"permissions"] : [NSMutableDictionary dictionary];
  NSMutableArray* allow = [perms[@"allow"] isKindOfClass:NSMutableArray.class] ? perms[@"allow"] : [NSMutableArray array];
  if (![allow containsObject:@"Bash(tsubasa:*)"]) {
    [allow addObject:@"Bash(tsubasa:*)"];
    perms[@"allow"] = allow;
    json[@"permissions"] = perms;
    WriteJSON(settings, json);
  }
  return YES;
}

NSDictionary* MCPEntry() {
  return @{@"command" : Link(), @"args" : @[ @"mcp" ]};
}

BOOL AntigravityConnected() {
  for (NSString* p in AntigravityConfigs()) {
    if (!ReadJSON(p)[@"mcpServers"][@"tsubasa"]) return NO;
  }
  return AntigravityConfigs().count > 0;
}

BOOL ConnectAntigravity(NSString** error) {
  if (!LinkCLI(error)) return NO;
  for (NSString* p in AntigravityConfigs()) {
    NSMutableDictionary* json = ReadJSON(p) ?: [NSMutableDictionary dictionary];
    NSMutableDictionary* servers = [json[@"mcpServers"] isKindOfClass:NSMutableDictionary.class] ? json[@"mcpServers"] : [NSMutableDictionary dictionary];
    servers[@"tsubasa"] = MCPEntry();
    json[@"mcpServers"] = servers;
    if (!WriteJSON(p, json)) {
      *error = [NSString stringWithFormat:@"Couldn't write %@", p.lastPathComponent];
      return NO;
    }
  }
  return YES;
}

BOOL OpenCodeConnected() {
  return ReadJSON(OpenCodeConfig())[@"mcp"][@"tsubasa"] != nil;
}

BOOL ConnectOpenCode(NSString** error) {
  if (!LinkCLI(error)) return NO;
  NSMutableDictionary* json = ReadJSON(OpenCodeConfig());
  if (!json) {
    *error = @"OpenCode's settings couldn't be read.";
    return NO;
  }
  NSMutableDictionary* mcp = [json[@"mcp"] isKindOfClass:NSMutableDictionary.class] ? json[@"mcp"] : [NSMutableDictionary dictionary];
  mcp[@"tsubasa"] = @{@"type" : @"local", @"command" : @[ Link(), @"mcp" ], @"enabled" : @YES};
  json[@"mcp"] = mcp;
  return WriteJSON(OpenCodeConfig(), json);
}

BOOL CodexConnected() {
  NSString* t = [NSString stringWithContentsOfFile:CodexConfig() encoding:NSUTF8StringEncoding error:nil];
  return [t containsString:@"[mcp_servers.tsubasa]"];
}

BOOL ConnectCodex(NSString** error) {
  if (!LinkCLI(error)) return NO;
  if (CodexConnected()) return YES;
  NSString* t = [NSString stringWithContentsOfFile:CodexConfig() encoding:NSUTF8StringEncoding error:nil] ?: @"";
  NSString* block = [NSString stringWithFormat:@"%@\n[mcp_servers.tsubasa]\ncommand = \"%@\"\nargs = [\"mcp\"]\n", t.length && ![t hasSuffix:@"\n"] ? @"\n" : @"", Link()];
  return [[t stringByAppendingString:block] writeToFile:CodexConfig() atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

}  // namespace

NSArray<NSDictionary<NSString*, id>*>* TsubasaAgentApps(void) {
  NSMutableArray* out = [NSMutableArray array];
  const BOOL claude = [FM() fileExistsAtPath:[Home() stringByAppendingPathComponent:@".claude"]];
  if (claude) {
    [out addObject:@{@"name" : @"Claude Code", @"connected" : @(ClaudeConnected()),
                     @"detail" : @"Adds the Tsubasa skill and lets Claude Code run `tsubasa` without asking each time."}];
  }
  if (AntigravityConfigs().count) {
    [out addObject:@{@"name" : @"Antigravity", @"connected" : @(AntigravityConnected()),
                     @"detail" : @"Adds Tsubasa as an MCP server: one tool, `browser`."}];
  }
  if ([FM() fileExistsAtPath:OpenCodeConfig()]) {
    [out addObject:@{@"name" : @"OpenCode", @"connected" : @(OpenCodeConnected()), @"detail" : @"Adds Tsubasa as an MCP server: one tool, `browser`."}];
  }
  if ([FM() fileExistsAtPath:[Home() stringByAppendingPathComponent:@".codex"]]) {
    [out addObject:@{@"name" : @"Codex", @"connected" : @(CodexConnected()), @"detail" : @"Adds Tsubasa as an MCP server: one tool, `browser`."}];
  }
  return out;
}

BOOL TsubasaConnectAgentApp(NSString* name, NSString** error) {
  NSString* e = nil;
  BOOL done = NO;
  if ([name isEqualToString:@"Claude Code"]) done = ConnectClaude(&e);
  else if ([name isEqualToString:@"Antigravity"]) done = ConnectAntigravity(&e);
  else if ([name isEqualToString:@"OpenCode"]) done = ConnectOpenCode(&e);
  else if ([name isEqualToString:@"Codex"]) done = ConnectCodex(&e);
  if (error) *error = e;
  return done;
}

NSString* TsubasaAgentCommandPath(void) {
  return CLI();
}
