# Boosts: design (2026-12-06)

Boosts are the person's own changes to a site, seen only in their Tsubasa: a style, parts of the
page hidden, a behaviour added. Arc had them; most browsers now have something like them. Tsubasa's
take: **a boost keeps what it's for, not only its code**, so an agent can make it, check it and
repair it when the site changes. Not built yet: this is the plan to agree on before building.

## What's different from Arc

Arc's boosts are bare CSS/JS: they break silently when the site ships a redesign, and they're tied
to one domain. Tsubasa's:

1. **Intent + code + checks.** Each boost stores the person's words ("hide the Shorts shelf and
   widen the player"), the code an agent wrote for it, and checks that say whether it still works
   ("no element with text 'Shorts' visible", "player ≥ 70% of the page width").
2. **Repair.** When a check fails, the boost is broken: the agent rebuilds it from the intent
   against the new page, shows before/after, and the person accepts (the old version is kept).
3. **Page kinds, not only sites.** "Any recipe page: just the ingredients and steps." "Any
   article: my reading font, 68 characters a line." A domain boost is the simple case.
4. **Agents can make them, and use them.** A boost can name a site's actions (`github.approve`,
   `gmail.archive`) so agents driving Tsubasa get clean actions instead of guessing at the page.

## Kinds

| Kind | What it does | Runs | Permission |
|---|---|---|---|
| Style | CSS | constructed sheet, isolated world | none (safe to share) |
| Zap | hide elements (selectors made from clicks) | CSS | none |
| Behaviour | JS: auto-expand, skip interstitials, site keys (j/k) | isolated world | changes the page |
| Rewrite | model at browse time: retitle, summarise, translate, flag sponsored | isolated world + on-device model or agent | reads the page; tokens if not on-device |
| Data | table → sortable grid/CSV, merge paginated lists | isolated world | reads the page |
| Watch | already exists: `tsubasa watch` (tsubasa_watches.mm) — becomes a boost kind | background | reads the page |
| Actions | named site actions for agents | via `tsubasa` CLI | changes the page, agent only |

Style and zap come first; the rest follow with the permission model.

## Where they apply

- **Scope**: a site (host, with or without subdomains), a path pattern, or a page kind (judged by
  the on-device model from the page's structure once per page, cached per URL pattern).
- **Spaces**: a boost can be on in some spaces only (work hides distractions, reading restyles
  articles).
- **iPhone**: style and zap boosts sync and run as WebKit user scripts/stylesheets, next to the
  iPhone shield's content rules (`TsubasaKit/ShieldWebKit.swift`). Behaviour boosts later.

## Making one

- **Ask**: "make this page…" in the agent chat or ⌘L; the agent reads the page (`tsubasa snapshot`),
  writes code + checks, applies it live, and the person keeps or undoes it.
- **Point and zap**: click elements to hide; the agent turns the clicks into selectors that hold
  (roles, text, structure — not generated class names).
- **Show it once**: do it by hand; the agent turns the recording into a behaviour boost.
- **Talk to it**: "also hide the sidebar" edits the boost, a new version.

## Trust

- Scripts run in an isolated world, never the page's; no network unless the boost declares it.
- Each boost lists its permissions (table above); style/zap need none.
- Off by default on sign-in, banking and payment pages unless the boost asks and the person agrees.
- A shared boost is explained by the agent before it's installed ("hides X, sends nothing").
- A **boosted** mark in the grip, and a hold-key to see the page as it is, so a broken boost never
  looks like a broken site.
- Cost per boost (time added to load, memory), measured like the benches.

## How it's built (fits what exists)

- **Store** in the core (`tsubasa-core`, like Settings/watches): `Boosts.json` in the user data —
  id, intent, scope, kind, code, checks, permissions, versions, spaces, on/off. Plain enough to
  export, keep in git, or share as a file.
- **Browser side**: reuse the shield's path — it already injects cosmetic CSS as a constructed
  sheet in the internal isolated world on DOMContentLoaded (`shield.patch`), and `page-script.patch`
  runs scripts in a tab. A `boosts` patch (or an extension of `shield.{h,mm}`) applies the matching
  boosts per frame at document start (style) or idle (behaviour). Alternative: a built-in extension
  with `chrome.userScripts` (like the built-in uBlock); simpler to start, but a second injection
  path next to the shield's. **Recommendation: extend the shield's injection**, one path, no
  extension process.
- **Checks** run after the boost applies (and on the watch schedule for pages visited often);
  a failure marks the boost broken in the grip and offers "Repair".
- **CLI**: `tsubasa boost list|add|edit|check|repair|off` so agents (and the skill) make and fix
  them; `tsubasa run` batches as now.
- **UI**: the grip's boost button (count on this page, on/off, edit, repair), Settings › Boosts
  (all boosts, by site/kind/space, import/export).

## Order

1. Core store + CLI (`boost add/list/off`), style and zap applied through the shield's injection;
   checked off-screen on a test site.
2. Agent making: "make this page…" → code + checks; point-and-zap.
3. Checks and repair loop, versions and undo.
4. Grip button and Settings › Boosts; the boosted mark and hold-to-see-original.
5. Page-kind scope; spaces.
6. iPhone sync for style and zap.
7. Behaviour, data, rewrite kinds with permissions; watches folded in; site actions for agents.

## Open questions for the person

- Headline: repairing boosts + page kinds (recommended), or something else first?
- Rewrite boosts: on-device model only, or allow an agent (tokens) per boost?
- Sharing: files only, or a gallery later?

## Status (2026-12-06): built, checked off-screen

Built (uncommitted):

- **Host** `host/tsubasa_boosts.mm`: the store (`<user data>/Boosts.json`, 10 versions kept per
  boost), scopes (site, `site/path*`, `kind:…`, `*`), the page script (constructed sheets, scripts
  at document ready, each boost compiled on its own, timing per boost), checks after each load
  (retried 4 s later; broken after two failed loads in a row), Hide elements… (a picker in the page:
  ↑ bigger, ⌫ undo, ⏎ keep, esc cancel; selectors from ids, `data-testid`/`aria-label`/`role`…,
  non-generated classes), Show original, the page's Boosts menu, Repair (the agent chat with the
  boost's words, sent at once) and Boost this page… (typed for the person), import/export.
- **Kinds of page** come from the page's schema.org data (JSON-LD incl. `@graph`, microdata) and
  `og:type`: recipe, article, product, video, discussion. No model.
- **Script boosts** don't run on sign-in or payment pages (password, one-time-code, card fields)
  unless made with `--sensitive`. Imported script and action boosts come in off.
- **Agents**: `tsubasa boost list|show|add|edit|try|check|on|off|remove|undo|actions|act|kinds`
  (CLI help, MCP description, skill). `add`/`edit` try the boost on the agent's page first and keep
  it only if it compiles, applies and its checks pass.
- **UI**: a wand in the grip when a page has boosts (red `wand.and.rays` when one broke, an eye while
  showing the original), Boosts in the page menu, Settings › Boosts (on/off, Undo, delete,
  import/export with what each may do).
- **Browser** `chromium/patches/tsubasa/boosts.patch` (`chrome/browser/tsubasa/boosts.{h,mm}`): a
  tab observer runs the page's script (`tsubasa_boosts_script` from the dylib) in the internal
  isolated world as each main-frame page commits; tabs are watched from the shield's navigation
  throttle and loader-factory hooks. Dev build rebuilt; a release build needs `ug release`.

Checked off-screen (scratchpad `boosts/run.sh`, a local site + GitHub): try/add with validation
(missing check, failing check, syntax error refused); zap, kind (recipe yes, article no) and
script boosts on a fresh load; script skipped on a sign-in page; a "redesign" marked a boost broken
after two loads, `edit` repaired it, `undo` went back; on/off live; an async action with arguments;
CSS and scripts on GitHub (strict CSP); Hide elements… with real clicks; persistence across
restarts; export → import. Test hooks (TSUBASA_DEBUG_AGENT): `_boostzap`, `_boostpeek`,
`_boostmenu`, `_booststate`, `_boostexport`, `_boostimport`.

A page that doesn't answer (busy, frozen, mid-navigation) no longer holds a command: page scripts
give up after 6 s (boosts) or 10 s (agent), `add`/`try` stop at the first unanswered step with
"the page didn't answer … try again", and the page's address falls back to the one the browser
last saw. Checked off-screen with a page that blocks its main thread for 30 s (fails in ~17 s;
the same add works once the page is free).

Not done yet:

- **Not seen on screen**: the grip's wand, the menus, the picker's look, Settings › Boosts (the
  screen was locked; off-screen window pictures came out blank).
- **Not run with a real agent**: Repair and Boost this page… open the chat as watches do, but no
  real Claude run made or fixed a boost yet.
- **Spaces** (a boost on in some spaces only): the browser asks by address only; needs the tab's
  space passed through.
- **iPhone sync** of style and zap boosts (WebKit user scripts next to the shield).
- **Rewrite boosts** (on-device model or agent at browse time) and folding watches in: waiting on
  the open questions below.
- Subframes: boosts apply to the page itself, not to frames inside it.
