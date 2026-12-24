// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// What the downloads' two files share: the one engine and what can be done with what it has
// (tsubasa_downloads.mm), and how that's shown (tsubasa_downloads_view.mm). What the rest of the
// window uses is in tsubasa_views.h.

#ifndef TSUBASA_DOWNLOADS_H_
#define TSUBASA_DOWNLOADS_H_

#import "tsubasa_flights.h"
#import "tsubasa_views.h"

NS_ASSUME_NONNULL_BEGIN

// The engine (nil: not started, or in a test without one).
TsubasaFlights* _Nullable TsubasaTheFlights(void);
id<TsubasaViewsHost> _Nullable TsubasaDownloadsHost(void);
// Everything, the newest first: Tsubasa's own and the browser's, the same way (TsubasaFlights'
// dictionaries; the browser's have @"browser", its id for it, and their own ids from kBrowserIds up; one of
// those that failed or was cancelled, and that's all there is to it, is @"over").
NSArray<NSDictionary<NSString*, id>*>* TsubasaDownloadItems(void);
NSDictionary<NSString*, id>* _Nullable TsubasaDownloadItem(long long item);
// Whether its file is where it landed (and isn't another's by now).
BOOL TsubasaDownloadThere(NSDictionary<NSString*, id>* _Nullable item);
// Whether that's surely the one that came down, to be thrown away.
BOOL TsubasaDownloadSure(NSDictionary<NSString*, id>* item);
// Runs when any of it changed, until its token is let go.
id _Nullable TsubasaWatchDownloads(dispatch_block_t changed);

// @"open", @"show", @"pause", @"resume", @"now", @"next", @"last", @"again", @"cancel", @"remove" (from
// the list), @"trash" (the file too), @"copy" (its address), @"page" (goes to where it was found),
// @"dare" (gets one that was stopped as dangerous, keeps one the browser holds back). Of several, only to those it's for: one still coming
// down isn't taken off with those that landed.
void TsubasaDownloadsDo(NSString* what, NSArray<NSNumber*>* items);
void TsubasaDownloadsUnpack(NSString* path);
void TsubasaRenameDownload(long long item, NSString* name);
// What an item's row says under its name, and in a few words what's up with it.
NSString* TsubasaDownloadDetail(NSDictionary<NSString*, id>* item);
// "Flies as a swallow": by its size.
NSString* TsubasaDownloadSpecies(double bytes);

// Menus. `ask` puts a question to the person in the view it came from: @"limit", @"at", @"url",
// @"sum", @"mirror", @"rename", @"login", @"allLimit".
typedef void (^TsubasaDownloadsAsk)(NSString* what, NSArray<NSNumber*>* items);
NSMenu* TsubasaDownloadMenu(NSArray<NSNumber*>* items, TsubasaDownloadsAsk ask);
NSMenu* TsubasaDownloadsSpeedMenu(TsubasaDownloadsAsk ask);
NSMenu* TsubasaDownloadsDoneMenu(void);

// What happens once everything has landed: 0 nothing, 1 the Mac sleeps, 2 Tsubasa quits. For once.
int TsubasaDownloadsWhenDone(void);
void TsubasaSetDownloadsWhenDone(int what);

// The files `tab`'s page has: @"u", @"n" (what it would be called), @"k" (its kind), @"t" (the words by
// it), @"w" (a picture's width).
void TsubasaFilesOnPage(TsubasaTab tab, void (^done)(NSArray<NSDictionary<NSString*, id>*>* files));
// What a file found on a page, or pasted, is added with: the page, the space and its logins.
NSMutableDictionary<NSString*, id>* TsubasaDownloadFrom(NSString* url, TsubasaTab tab);

// In a test: a right click on what `selector` finds on the page in front.
void TsubasaPageClick(NSString* selector);

// All that has landed: @"files", @"bytes", @"spent", @"best" (bytes a second, the fastest one's) and
// @"kinds" ({kind: bytes}).
NSDictionary<NSString*, id>* TsubasaDownloadsLog(void);

NS_ASSUME_NONNULL_END

#endif  // TSUBASA_DOWNLOADS_H_
