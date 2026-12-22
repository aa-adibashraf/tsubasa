//! Tsubasa's own model: what Chrome's tab model doesn't know. Spaces, folders, pins per space,
//! each page's width and the focus. Chrome stays the source of truth for a tab's title, address,
//! favicon, loading and audio; Helium pushes those in and Tsubasa asks Chrome to act.

pub type PageId = u64;
pub type FolderId = u64;
pub type SpaceId = u64;

/// A page's width on the strip, as a share of the window, so it follows the window from screen to
/// screen. Shares never come out narrower than `COMFORT_WIDTH` points (see `layout::col_width`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Width {
    Third,
    Half,
    TwoThirds,
    Full,
    /// Dragged to its own width: thousandths of the strip's width.
    Custom(u16),
    /// Dragged narrower than `COMFORT_WIDTH` on purpose (a phone-width page): that many points on
    /// every screen (at least `MIN_CUSTOM_WIDTH`, at most the strip).
    Points(u16),
    /// As wide as its site is built for: that many points (at least `COMFORT_WIDTH`, at most the
    /// strip), measured from the page; 0 not measured yet, as wide as the strip. It follows the
    /// page to other sites (each measured once, then remembered: `Settings::fit_sites`).
    Fit(u16),
}

/// The narrowest a page dragged to its own width goes, in points.
pub const MIN_CUSTOM_WIDTH: f32 = 320.0;

/// The narrowest a share of the window comes out, in points (or the whole strip, if it's narrower):
/// below this, sites switch to their phone layouts. On a small screen a third shows as a half.
pub const COMFORT_WIDTH: f32 = 600.0;

impl Width {
    pub const ALL: [Width; 4] = [Width::Third, Width::Half, Width::TwoThirds, Width::Full];
    pub fn label(self) -> &'static str {
        match self {
            Width::Third => "⅓",
            Width::Half => "½",
            Width::TwoThirds => "⅔",
            Width::Full => "full",
            Width::Custom(_) | Width::Points(_) => "custom",
            Width::Fit(_) => "fit",
        }
    }
    /// One step wider (`by` > 0) or narrower, to the next preset that comes out a different width
    /// on a strip `avail` points wide (a third that shows as a half isn't a step down from a
    /// half); none: it stays.
    pub fn step(self, by: i32, avail: f32, gap: f32) -> Width {
        let now = crate::layout::col_width(self, avail, gap);
        let next = if by > 0 {
            Self::ALL.iter().find(|w| crate::layout::col_width(**w, avail, gap) > now + 1.0)
        } else {
            Self::ALL.iter().rev().find(|w| crate::layout::col_width(**w, avail, gap) < now - 1.0)
        };
        next.copied().unwrap_or(self)
    }
    /// The preset it shows as on a strip `avail` points wide (a third on a small screen shows as
    /// a half); a dragged width is itself.
    pub fn shown(self, avail: f32, gap: f32) -> Width {
        if matches!(self, Width::Custom(_) | Width::Points(_) | Width::Fit(_)) {
            return self;
        }
        let w = crate::layout::col_width(self, avail, gap);
        Self::ALL.iter().rev().copied().find(|p| (crate::layout::col_width(*p, avail, gap) - w).abs() < 1.0).unwrap_or(self)
    }
    /// As the C ABI and the store carry it: 0–3 the presets, 1000 + thousandths a dragged share,
    /// 10000 + points a dragged narrow width, 20000 + points fitted to its site (20000: not yet).
    pub fn code(self) -> u32 {
        match self {
            Width::Custom(p) => 1000 + u32::from(p),
            Width::Points(p) => 10_000 + u32::from(p),
            Width::Fit(p) => 20_000 + u32::from(p),
            w => Self::ALL.iter().position(|x| *x == w).unwrap_or(1) as u32,
        }
    }
    pub fn from_code(code: u32) -> Width {
        if code >= 20_000 {
            Width::Fit((code - 20_000).min(u32::from(u16::MAX)) as u16)
        } else if code >= 10_000 {
            Width::Points((code - 10_000).clamp(MIN_CUSTOM_WIDTH as u32, COMFORT_WIDTH as u32) as u16)
        } else if code >= 1000 {
            Width::Custom((code - 1000).clamp(1, 1000) as u16)
        } else {
            Self::ALL[(code as usize).min(3)]
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PageState {
    Awake,
    /// Its renderer is gone; a snapshot stands in until it's focused.
    Asleep,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum Audio {
    #[default]
    Silent,
    Playing,
    Muted,
}

/// Where a page shows when it isn't a column of the strip.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum Float {
    #[default]
    None,
    /// A card above the strip (a link opened without adding a page).
    Peek,
    /// The small floating window.
    Mini,
}

/// A page swept from the strip (launch) or archived by hand: searchable in ⌘T, opened again from
/// there.
#[derive(Clone, Debug, PartialEq)]
pub struct Archived {
    pub title: String,
    pub url: String,
    /// The space it was in.
    pub space: String,
    /// Wall-clock seconds since the Unix epoch.
    pub when: f64,
}

/// A stand-in favicon: a letter on a colour (real favicons arrive as images from Chrome).
#[derive(Clone, Debug, PartialEq)]
pub struct Fav {
    pub letter: String,
    pub rgb: [f32; 3],
}

#[derive(Clone, Debug)]
pub struct Page {
    pub id: PageId,
    pub title: String,
    pub url: String,
    pub fav: Fav,
    pub width: Width,
    pub pinned: bool,
    pub folder: Option<FolderId>,
    pub state: PageState,
    pub audio: Audio,
    /// Load progress 0–1 while loading.
    pub loading: Option<f32>,
    pub mem_mb: u32,
    /// Seconds since the epoch of the model's clock when it was last focused (most recent first in ⌃⇥).
    pub last_used: f64,
    /// Narrowing to nothing before it closes (the strip closes the gap around it).
    pub closing: bool,
    /// Above the strip instead of in it (Peek, the mini window).
    pub float: Float,
    /// Whose cookies and logins the page has, as the browser reports it: 0 the shared ones, or a
    /// space's id (that space's own). None until the browser says.
    pub partition: Option<u64>,
    /// Developer tools are open for it: a pane slides out from behind its right edge, and the
    /// strip makes room for it. 0: closed; otherwise the pane's visible width (points), or
    /// `DEV_DEFAULT` for the default (`dev_width`).
    pub devtools: f32,
    /// An extension's side panel beside the page: as `devtools` (0 none, `DEV_DEFAULT`, or a width).
    pub side: f32,
    /// Unread items its title shows ("(3) Inbox"), and how many there were when its space was last
    /// in front: more than that is something new to check (a dot on the spaces button).
    pub unread: u32,
    pub unread_seen: u32,
    /// A pinned page's own address (where it was when pinned): it can wander off and come back
    /// (the tab bar's "/" button, Clear). Empty when not pinned.
    pub pin_url: String,
    /// A name the person gave it (renamed in the tab bar or its menu): shown instead of the page's
    /// own title until cleared. Empty: none.
    pub name: String,
    /// Its id for life (a UUID v7), the same on every device once synced; `id` is this run's tab.
    pub uid: String,
}

impl Page {
    /// What the tab bar, ⌘T and lists call it: the person's name for it, else the page's title.
    pub fn shown_title(&self) -> &str {
        if self.name.is_empty() { &self.title } else { &self.name }
    }
}

/// Addresses the same for pinning: no trailing slash, no fragment.
pub fn same_address(a: &str, b: &str) -> bool {
    let n = |u: &str| u.split('#').next().unwrap_or(u).trim_end_matches('/').to_string();
    n(a) == n(b)
}

impl Page {
    /// Pinned, and somewhere else than its pinned address.
    pub fn away_from_pin(&self) -> bool {
        self.pinned && !self.pin_url.is_empty() && !self.url.is_empty() && !same_address(&self.url, &self.pin_url)
    }
}

/// What a page's title says is unread: "(3) WhatsApp", "(12+) Instagram", "[2] Slack",
/// "Inbox (5) - … - Gmail". 0: nothing (and not "Plan (2024)": only at the start, or after Inbox).
pub fn unread_in_title(title: &str) -> u32 {
    fn count(s: &str, open: char, close: char) -> Option<u32> {
        let rest = s.strip_prefix(open)?;
        let end = rest.find(close)?;
        let n = rest[..end].trim_end_matches('+').replace(',', "");
        if n.is_empty() || n.len() > 5 || !n.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        n.parse().ok()
    }
    let t = title.trim_start();
    if let Some(n) = count(t, '(', ')').or_else(|| count(t, '[', ']')) {
        return n;
    }
    if let Some(i) = t.find("Inbox (") {
        return count(&t[i + 6..], '(', ')').unwrap_or(0);
    }
    0
}

/// `Page::devtools` for "open, at the default width".
pub const DEV_DEFAULT: f32 = -1.0;
/// The developer pane's narrowest and widest (points of it that show beside the page).
pub const DEV_MIN: f32 = 300.0;
pub const DEV_MAX: f32 = 900.0;

/// The developer pane's visible width for a strip `avail` points wide.
pub fn dev_width(devtools: f32, avail: f32) -> f32 {
    if devtools == 0.0 {
        0.0
    } else if devtools < 0.0 {
        (avail * 0.34).clamp(DEV_MIN, 560.0).round()
    } else {
        devtools.clamp(DEV_MIN, DEV_MAX.min(avail * 0.8)).round()
    }
}

/// The room an extension's side panel takes beside its page.
pub fn side_width(side: f32, avail: f32) -> f32 {
    if side < 0.0 { 400.0f32.min(avail * 0.8).round() } else { dev_width(side, avail) }
}

/// A page's drawers: its developer tools, then its side panel.
pub fn drawer_width(p: &Page, avail: f32) -> f32 {
    dev_width(p.devtools, avail) + side_width(p.side, avail)
}

impl Page {
    pub fn domain(&self) -> &str {
        let u = self.url.split("://").nth(1).unwrap_or(&self.url);
        let d = u.split('/').next().unwrap_or(u);
        d.strip_prefix("www.").unwrap_or(d)
    }
}

#[derive(Clone, Debug)]
pub struct Folder {
    pub id: FolderId,
    /// Its id for life (see `Page::uid`).
    pub uid: String,
    pub name: String,
    /// Its colour's hue; lightness follows the space's mode.
    pub hue: f32,
    pub collapsed: bool,
}

/// The built-in sky (the website's), as an image wallpaper's path: the view layer reads it from
/// what it carries, not from a file.
pub const BUILTIN_SKY: &str = "tsubasa:sky";

/// What a space's background is made from.
#[derive(Clone, Debug, PartialEq)]
pub enum Source {
    /// The space's colours as a soft mesh gradient (Arc-style).
    Gradient,
    Cumulus,
    Aurora,
    Dusk,
    /// The person's own image (a path; loaded by the host).
    Image(String),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Light,
    Dark,
    Auto,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DitherPattern {
    Halftone,
    Bayer,
    Noise,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DitherPalette {
    /// The first colour as ink on a pale paper of the second.
    TwoTone,
    /// The wallpaper's own colours, a few levels per channel.
    Colour,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Dither {
    pub on: bool,
    pub pattern: DitherPattern,
    pub palette: DitherPalette,
    /// Cell size in device pixels, 1–6.
    pub cell: f32,
    pub contrast: f32,
    pub exposure: f32,
}

/// A colour on the theme pad: hue in degrees, saturation 0–1.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Dot {
    pub h: f32,
    pub s: f32,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Theme {
    pub source: Source,
    /// One to three colours.
    pub dots: Vec<Dot>,
    /// Intensity (lightness) 0–1.
    pub light: f32,
    pub mode: Mode,
    pub grain: f32,
    pub dither: Dither,
    /// The wallpaper darkened towards black, 0–1 (any wallpaper, photos included).
    pub darkness: f32,
}

/// A space's icon: an index into the view layer's catalogue of symbols (0 code, 1 home, 2 book,
/// 3 layers, then the rest by category).
pub type SpaceIcon = u32;

#[derive(Clone, Debug)]
pub struct Space {
    pub id: SpaceId,
    /// Its id for life (see `Page::uid`).
    pub uid: String,
    pub name: String,
    pub icon: SpaceIcon,
    pub theme: Theme,
    pub folders: Vec<Folder>,
    /// Strip order: pins first, a folder's pages next to each other.
    pub pages: Vec<Page>,
    pub focus: Option<PageId>,
    /// Separate logins: the space's pages have their own cookies, logins and site data (the
    /// browser's storage partition for this space's id), so it can be signed in to other accounts.
    pub isolated: bool,
}

impl Space {
    pub fn page(&self, id: PageId) -> Option<&Page> { self.pages.iter().find(|p| p.id == id) }
    pub fn page_mut(&mut self, id: PageId) -> Option<&mut Page> { self.pages.iter_mut().find(|p| p.id == id) }
    pub fn index_of(&self, id: PageId) -> Option<usize> { self.pages.iter().position(|p| p.id == id) }
    pub fn folder(&self, id: FolderId) -> Option<&Folder> { self.folders.iter().find(|f| f.id == id) }
    pub fn focused(&self) -> Option<&Page> { self.focus.and_then(|id| self.page(id)) }

    /// Keeps the strip's rules: pins first, each folder's pages adjacent, empty folders gone,
    /// focus on a page that exists.
    pub fn normalise(&mut self) {
        let mut pins: Vec<Page> = Vec::new();
        let mut rest: Vec<Page> = Vec::new();
        for mut p in self.pages.drain(..) {
            if p.pinned {
                p.folder = None;
                pins.push(p);
            } else {
                rest.push(p);
            }
        }
        // Group each folder's pages where its first page sits.
        let mut ordered: Vec<Page> = Vec::with_capacity(rest.len());
        let mut placed: Vec<FolderId> = Vec::new();
        let all = rest.clone();
        for p in rest {
            match p.folder {
                None => ordered.push(p),
                Some(f) if placed.contains(&f) => {}
                Some(f) => {
                    placed.push(f);
                    ordered.extend(all.iter().filter(|q| q.folder == Some(f)).cloned());
                }
            }
        }
        pins.extend(ordered);
        self.pages = pins;
        let pages = &self.pages;
        self.folders.retain(|f| pages.iter().any(|p| p.folder == Some(f.id)));
        if self.focus.is_none_or(|id| self.page(id).is_none()) {
            self.focus = self.pages.first().map(|p| p.id);
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Spacing {
    Tight,
    Compact,
    Relaxed,
    Airy,
}

impl Spacing {
    pub const ALL: [Spacing; 4] = [Spacing::Tight, Spacing::Compact, Spacing::Relaxed, Spacing::Airy];
    pub fn label(self) -> &'static str {
        match self {
            Spacing::Tight => "Tight",
            Spacing::Compact => "Compact",
            Spacing::Relaxed => "Relaxed",
            Spacing::Airy => "Airy",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FolderStyle {
    Spine,
    Outline,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RingStyle {
    Glow,
    Hairline,
    Gradient,
    LiftOnly,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Glass {
    Liquid,
    Frosted,
    Solid,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Corners {
    Squircle,
    Round,
}

impl Corners {
    pub const ALL: [Corners; 2] = [Corners::Squircle, Corners::Round];
}

/// The window's corner radius when the host hasn't said (macOS 26's, for a window without a
/// toolbar).
pub const DEFAULT_WINDOW_RADIUS: f32 = 16.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BarPos {
    Bottom,
    Top,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Launch {
    RestoreAsleep,
    KeepPins,
    /// Restore asleep; unpinned pages unused for `sweep_hours` go to the Archive.
    Sweep,
}

/// A site whose new pages open in a space: `figma.com` (it and www.), or `*.figma.com` (it and
/// every subdomain).
#[derive(Clone, Debug, PartialEq)]
pub struct LinkRule {
    pub pattern: String,
    pub space: SpaceId,
}

impl LinkRule {
    /// The pattern for what was typed (an address, a domain, `*.domain`), or None if it isn't one.
    pub fn pattern_of(text: &str) -> Option<String> {
        let t = text.trim().to_lowercase();
        let t = t.split("://").nth(1).unwrap_or(&t);
        let host = t.split(['/', '?', '#']).next()?.split(':').next()?;
        let (wild, host) = match host.strip_prefix("*.") {
            Some(h) => (true, h),
            None => (false, host.strip_prefix("www.").unwrap_or(host)),
        };
        let parts: Vec<&str> = host.split('.').collect();
        let ok = (parts.len() >= 2 || host == "localhost")
            && parts.iter().all(|p| !p.is_empty() && p.chars().all(|c| c.is_ascii_alphanumeric() || c == '-'));
        ok.then(|| if wild { format!("*.{host}") } else { host.to_string() })
    }

    /// Whether a page's address is this rule's site.
    pub fn matches(&self, url: &str) -> bool {
        let u = url.split("://").nth(1).unwrap_or("");
        let host = u.split(['/', '?', '#']).next().unwrap_or("").split(':').next().unwrap_or("").to_lowercase();
        if host.is_empty() {
            return false;
        }
        match self.pattern.strip_prefix("*.") {
            Some(base) => host == base || host.ends_with(&format!(".{base}")),
            None => host == self.pattern || host.strip_prefix("www.") == Some(self.pattern.as_str()),
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Settings {
    pub spacing: Spacing,
    pub folders: FolderStyle,
    pub ring: RingStyle,
    pub glass: Glass,
    pub corners: Corners,
    /// The window's own corners are concentric with the pages', whichever the shape: their radius is
    /// the pages' plus the margin between them (else the system's).
    pub concentric: bool,
    pub bar: BarPos,
    pub launch: Launch,
    pub sweep_hours: u32,
    pub peek_pinned: bool,
    pub peek_shift: bool,
    pub peek_cross_site: bool,
    pub switcher_all_spaces: bool,
    /// The window's close, minimise and full-screen buttons in the bar (off: none, the space
    /// button starts at the left edge).
    pub window_buttons: bool,
    /// The tab bar shows every page's title, not only the focused one's (off: the others are
    /// their icons alone).
    pub tab_titles: bool,
    /// Long page titles in the tab bar get a short name from Apple Intelligence (on this Mac).
    pub ai_tab_titles: bool,
    /// A finished download gets a short descriptive name from Apple Intelligence (on this Mac).
    pub ai_names: bool,
    /// An asleep page wakes as soon as it's focused (off: it shows its picture until clicked).
    pub wake_on_focus: bool,
    /// Pages out of sight this many hours go to sleep by themselves (0: never).
    pub sleep_hours: u32,
    /// The shield blocks ads and trackers and warns of dangerous sites (see `shield`).
    pub shield: bool,
    /// Sites the shield is off for (hosts, without www.).
    pub shield_off: Vec<String>,
    /// Sites picture in picture is off for (hosts, without www.): their videos don't float when
    /// you leave the page.
    pub pip_off: Vec<String>,
    /// What an agent started from Tsubasa (⌘T's Ask an agent) may do: 0 the browser only, 1 the
    /// browser and reading files, 2 everything it can do in a terminal.
    pub agent_reach: u8,
    /// Which of the person's own pages agents may use: 0 the ones they share, 1 any, after asking
    /// each time, 2 all of them.
    pub agent_pages: u8,
    /// Sites whose new pages open in a chosen space (Settings › Spaces); the first match wins.
    pub link_rules: Vec<LinkRule>,
    /// ⌘T's pinned sites (⌘1–9).
    pub pins: Vec<crate::panel::Pin>,
    /// How wide a new tab opens: a preset, or `Width::Fit(0)` (as wide as its site is built for).
    pub new_tab_width: Width,
    /// How wide each site is built for, in points, as last measured (hosts without www.; the
    /// newest last, at most `MAX_FIT_SITES`).
    pub fit_sites: Vec<(String, u16)>,
}

/// Sites whose fitted width is remembered.
pub const MAX_FIT_SITES: usize = 2000;

impl Settings {
    /// The width remembered for `host`'s pages.
    pub fn fit_for(&self, host: &str) -> Option<u16> { self.fit_sites.iter().rev().find(|(h, _)| h == host).map(|(_, w)| *w) }
    /// Remembers `host`'s width (the newest last; the oldest go past `MAX_FIT_SITES`).
    pub fn remember_fit(&mut self, host: &str, points: u16) {
        self.fit_sites.retain(|(h, _)| h != host);
        self.fit_sites.push((host.to_string(), points));
        let extra = self.fit_sites.len().saturating_sub(MAX_FIT_SITES);
        self.fit_sites.drain(..extra);
    }
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            spacing: Spacing::Relaxed,
            folders: FolderStyle::Spine,
            ring: RingStyle::Glow,
            glass: Glass::Liquid,
            corners: Corners::Squircle,
            concentric: true,
            bar: BarPos::Bottom,
            launch: Launch::Sweep,
            sweep_hours: 24,
            peek_pinned: true,
            peek_shift: true,
            peek_cross_site: false,
            switcher_all_spaces: false,
            window_buttons: true,
            tab_titles: false,
            ai_tab_titles: false,
            ai_names: true,
            wake_on_focus: true,
            sleep_hours: 3,
            // uBlock Origin (built in) blocks ads; the shield's warnings are on either way.
            shield: false,
            shield_off: Vec::new(),
            pip_off: Vec::new(),
            agent_reach: 0,
            agent_pages: 0,
            link_rules: Vec::new(),
            pins: crate::panel::default_pins(),
            new_tab_width: Width::Half,
            fit_sites: Vec::new(),
        }
    }
}

/// Sizes in points that follow the spacing setting.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Metrics {
    /// Between pages.
    pub gap: f32,
    /// Between the window's edge and the strip.
    pub pad: f32,
    /// The tab bar band's height.
    pub band: f32,
    /// A page's corner radius.
    pub radius: f32,
    /// A folder container's padding around its pages.
    pub fold_pad: f32,
    /// The folder spine's width (Spine style).
    pub spine: f32,
    /// A collapsed folder's column of icons.
    pub deck: f32,
    /// How large the chrome is drawn (the tab bar, grips, folder spines): 1 up to Compact, then
    /// larger. The gap between pages stops growing at Compact.
    pub ui: f32,
}

impl Metrics {
    pub fn new(s: &Settings) -> Metrics {
        // Tight and Compact change the gap between pages; past Compact the gap stays and the
        // chrome grows instead (the user found wider gaps odd). The window's outer margin stays put.
        let (gap, ui): (f32, f32) = match s.spacing {
            Spacing::Tight => (4.0, 1.0),
            Spacing::Compact => (10.0, 1.0),
            Spacing::Relaxed => (10.0, 1.12),
            Spacing::Airy => (10.0, 1.25),
        };
        let pad = 8.0;
        let mut band = (40.0 * ui).round();
        if s.concentric {
            // The bar's groups sit as far from the window's end as from its sides (`pad`), so their
            // corners can follow the window's; toward the pages the gap stays.
            let group = (32.0 * ui).round();
            let spare = band - group;
            band = group + (spare / 2.0).round() + pad;
        }
        Metrics {
            gap,
            pad,
            band,
            // A continuous corner looks about two thirds as round as a circular one of the same radius.
            radius: match s.corners {
                Corners::Squircle => 20.0,
                Corners::Round => 13.0,
            },
            fold_pad: if s.folders == FolderStyle::Spine { 3.0 } else { 2.0 },
            spine: if s.folders == FolderStyle::Spine { (24.0 * ui).round() } else { 0.0 },
            deck: (26.0 * ui).round(),
            ui,
        }
    }
}

impl Metrics {
    /// The window's corner radius when it's concentric with the pages' (`pad` outside them); None:
    /// the system's.
    pub fn window_corner(&self, s: &Settings) -> Option<f32> { s.concentric.then_some(self.radius + self.pad) }
}

pub struct Model {
    pub spaces: Vec<Space>,
    pub current: usize,
    pub settings: Settings,
    /// Window size in points and its scale.
    pub size: (f32, f32),
    pub scale: f32,
    /// The window's corner radius, as the host measured it (None: not yet).
    pub window_radius: Option<f32>,
    pub archive: Vec<Archived>,
    next_id: u64,
    /// The browser's memory as last measured (MB); None until it is.
    pub measured_mb: Option<u32>,
}

impl Model {
    pub fn new(spaces: Vec<Space>, size: (f32, f32), scale: f32) -> Model {
        let next_id = spaces
            .iter()
            .flat_map(|s| s.pages.iter().map(|p| p.id).chain(s.folders.iter().map(|f| f.id)).chain([s.id]))
            .max()
            .unwrap_or(0)
            + 1;
        let mut m = Model {
            spaces,
            current: 0,
            settings: Settings::default(),
            size,
            scale,
            window_radius: None,
            archive: Vec::new(),
            next_id,
            measured_mb: None,
        };
        for s in &mut m.spaces {
            s.normalise();
        }
        m
    }

    /// Ids from here on are at least `min` (after loading saved ones).
    pub fn bump_ids(&mut self, min: u64) { self.next_id = self.next_id.max(min); }

    pub fn id(&mut self) -> u64 {
        self.next_id += 1;
        self.next_id - 1
    }
    pub fn space(&self) -> &Space { &self.spaces[self.current] }
    pub fn space_mut(&mut self) -> &mut Space { &mut self.spaces[self.current] }
    pub fn metrics(&self) -> Metrics { Metrics::new(&self.settings) }
    /// The window's corner radius (as measured, else the usual one).
    pub fn window_radius(&self) -> f32 { self.window_radius.unwrap_or(DEFAULT_WINDOW_RADIUS) }

    /// Focuses a page in the current space: wakes it, expands its folder, marks it used.
    /// With `wake_on_focus` off an asleep page stays asleep (the browser says when a click woke it).
    pub fn focus(&mut self, id: PageId, now: f64) -> bool {
        let wake = self.settings.wake_on_focus;
        let s = self.space_mut();
        let Some(p) = s.page_mut(id) else { return false };
        if wake {
            p.state = PageState::Awake;
        }
        p.last_used = now;
        let folder = p.folder;
        if let Some(f) = folder.and_then(|f| s.folders.iter_mut().find(|x| x.id == f)) {
            f.collapsed = false;
        }
        let changed = s.focus != Some(id);
        s.focus = Some(id);
        changed
    }

    /// Moves focus by `by` pages along the strip. A collapsed folder is one stop: its first page
    /// going right, its last going left; focusing it opens the folder.
    pub fn step_focus(&mut self, by: i32, now: f64) {
        let s = self.space();
        let collapsed = |p: &Page| p.folder.and_then(|f| s.folder(f)).is_some_and(|f| f.collapsed);
        let mut stops: Vec<PageId> = Vec::new();
        for (i, p) in s.pages.iter().enumerate() {
            if !collapsed(p) || Some(p.id) == s.focus {
                stops.push(p.id);
                continue;
            }
            let edge = if by > 0 { i == 0 || s.pages[i - 1].folder != p.folder } else { s.pages.get(i + 1).is_none_or(|n| n.folder != p.folder) };
            if edge {
                stops.push(p.id);
            }
        }
        let Some(i) = s.focus.and_then(|id| stops.iter().position(|x| *x == id)) else { return };
        let j = (i as i32 + by).clamp(0, stops.len() as i32 - 1) as usize;
        self.focus(stops[j], now);
    }

    /// Inserts a page right of the focused one (after the pins if it isn't pinned). It joins a
    /// folder only when it lands between two of that folder's pages.
    pub fn open(&mut self, mut page: Page, now: f64) -> PageId {
        let id = page.id;
        page.last_used = now;
        let s = self.space_mut();
        let pins = s.pages.iter().take_while(|p| p.pinned).count();
        let mut at = s.focus.and_then(|f| s.index_of(f)).map_or(s.pages.len(), |i| i + 1);
        if !page.pinned {
            at = at.max(pins);
        }
        let (prev, next) = (at.checked_sub(1).and_then(|i| s.pages.get(i)), s.pages.get(at));
        page.folder = match (prev, next) {
            (Some(a), Some(b)) if a.folder.is_some() && a.folder == b.folder => a.folder,
            _ => None,
        };
        s.pages.insert(at, page);
        s.focus = Some(id);
        id
    }

    /// Closes a page; focus moves to its right neighbour, else its left.
    pub fn close(&mut self, id: PageId) -> Option<Page> {
        let s = self.space_mut();
        let i = s.index_of(id)?;
        let p = s.pages.remove(i);
        if s.focus == Some(id) {
            s.focus = s.pages.get(i).or_else(|| i.checked_sub(1).and_then(|j| s.pages.get(j))).map(|p| p.id);
        }
        s.normalise();
        Some(p)
    }

    pub fn resize_focused(&mut self, by: i32) {
        let m = self.metrics();
        let (avail, gap) = ((self.size.0 - 2.0 * m.pad).max(1.0), m.gap);
        let s = self.space_mut();
        if let Some(p) = s.focus.and_then(|id| s.page_mut(id)) {
            p.width = p.width.step(by, avail, gap);
        }
    }

    /// Opens or closes a folder. Opened, its first page comes in front; closed with the page in
    /// front inside it, the page before it (else the one after) does. Closed from a page outside
    /// it, the focus stays where it is. True if the focus moved.
    pub fn toggle_folder(&mut self, id: FolderId) -> bool {
        let s = self.space_mut();
        let Some(f) = s.folders.iter_mut().find(|f| f.id == id) else { return false };
        f.collapsed = !f.collapsed;
        let collapsed = f.collapsed;
        if collapsed && s.focus.and_then(|t| s.page(t)).and_then(|p| p.folder) != Some(id) {
            return false;
        }
        let first = s.pages.iter().position(|p| p.folder == Some(id) && !p.closing);
        let last = s.pages.iter().rposition(|p| p.folder == Some(id) && !p.closing);
        let (Some(first), Some(last)) = (first, last) else { return false };
        let to = if collapsed {
            s.pages[..first].iter().rev().find(|p| !p.closing).or_else(|| s.pages[last + 1..].iter().find(|p| !p.closing)).map(|p| p.id)
        } else {
            Some(s.pages[first].id)
        };
        match to {
            Some(t) if s.focus != Some(t) => {
                s.focus = Some(t);
                true
            }
            _ => false,
        }
    }

    /// Pages most recently used first, for ⌃⇥ (this space, or every space).
    pub fn recent(&self) -> Vec<(usize, PageId)> {
        let spaces: Vec<usize> = if self.settings.switcher_all_spaces { (0..self.spaces.len()).collect() } else { vec![self.current] };
        let mut v: Vec<(usize, PageId, f64)> =
            spaces.iter().flat_map(|&si| self.spaces[si].pages.iter().map(move |p| (si, p.id, p.last_used))).collect();
        v.sort_by(|a, b| b.2.total_cmp(&a.2));
        v.into_iter().map(|(s, p, _)| (s, p)).collect()
    }

    /// The storage a page in this space should have: the space's own (its id) or the shared (0).
    pub fn partition_of(&self, space: usize) -> u64 { self.spaces.get(space).map_or(0, |s| if s.isolated { s.id } else { 0 }) }

    /// The space a rule sends this address to (None: no rule, or its space is gone).
    pub fn space_for_url(&self, url: &str) -> Option<usize> {
        let rule = self.settings.link_rules.iter().find(|r| r.matches(url))?;
        self.spaces.iter().position(|s| s.id == rule.space)
    }

    /// The space a page is in.
    pub fn space_of(&self, id: PageId) -> Option<usize> { self.spaces.iter().position(|s| s.page(id).is_some()) }

    /// Pins or unpins a page: pins sit at the start of the strip, outside folders.
    pub fn toggle_pin(&mut self, id: PageId) {
        let Some(si) = self.space_of(id) else { return };
        let s = &mut self.spaces[si];
        if let Some(p) = s.page_mut(id) {
            p.pinned = !p.pinned;
            p.pin_url = if p.pinned { p.url.clone() } else { String::new() };
        }
        s.normalise();
    }

    /// Moves a page to another space, right of that space's focused page (or at the end), and
    /// focuses it there. False if it's there already.
    pub fn move_page(&mut self, id: PageId, to: usize) -> bool {
        let Some(from) = self.space_of(id) else { return false };
        if to >= self.spaces.len() || to == from {
            return false;
        }
        let s = &mut self.spaces[from];
        let i = s.index_of(id).unwrap();
        let mut p = s.pages.remove(i);
        if s.focus == Some(id) {
            s.focus = s.pages.get(i).or_else(|| i.checked_sub(1).and_then(|j| s.pages.get(j))).map(|p| p.id);
        }
        s.normalise();
        p.folder = None;
        let t = &mut self.spaces[to];
        // Right of the focus, out of its folder (after the folder's last page).
        let at = match t.focused().map(|f| (f.id, f.folder)) {
            Some((_, Some(fo))) => t.pages.iter().rposition(|q| q.folder == Some(fo)).map_or(t.pages.len(), |k| k + 1),
            Some((f, None)) => t.index_of(f).map_or(t.pages.len(), |k| k + 1),
            None => t.pages.len(),
        };
        t.pages.insert(at, p);
        t.focus = Some(id);
        t.normalise();
        true
    }

    /// Moves a page `by` places along its strip (negative: left). Pins move among pins; a page in a
    /// folder moves within it and steps out at its ends; other pages hop over a folder whole. False
    /// if it couldn't move at all.
    pub fn move_within(&mut self, id: PageId, by: i32) -> bool {
        let Some(si) = self.space_of(id) else { return false };
        let s = &mut self.spaces[si];
        let mut moved = false;
        for _ in 0..by.unsigned_abs() {
            let right = by > 0;
            let Some(i) = s.index_of(id) else { break };
            let (pinned, folder) = (s.pages[i].pinned, s.pages[i].folder);
            let j = if right { i + 1 } else { i.wrapping_sub(1) };
            let next = s.pages.get(j).map(|q| (q.pinned, q.folder));
            match (folder, next) {
                // In a folder: along it, or out at its end.
                (Some(f), Some((_, Some(g)))) if g == f => s.pages.swap(i, j),
                (Some(_), _) => s.pages[i].folder = None,
                (None, Some((np, _))) if np != pinned => break,
                (None, None) => break,
                // Into the folder next to it (at its near end); moving on goes along it and out at
                // its far end.
                (None, Some((_, Some(g)))) => s.pages[i].folder = Some(g),
                (None, Some(_)) => s.pages.swap(i, j),
            }
            moved = true;
        }
        s.normalise();
        moved
    }

    /// Puts a page just before another page of the same space (`before` None: at the end), as a
    /// drop in the tab bar does: inside a folder if dropped between two of its pages, or before its
    /// first page if `before` is in a folder the page isn't. Pins stay first.
    pub fn place(&mut self, id: PageId, before: Option<PageId>) -> bool {
        let Some(si) = self.space_of(id) else { return false };
        if before == Some(id) || before.is_some_and(|b| self.space_of(b) != Some(si)) {
            return false;
        }
        let s = &mut self.spaces[si];
        let Some(i) = s.index_of(id) else { return false };
        let mut p = s.pages.remove(i);
        let at = before.and_then(|b| s.index_of(b)).unwrap_or(s.pages.len());
        let after = at.checked_sub(1).and_then(|k| s.pages.get(k)).and_then(|q| q.folder);
        let into = s.pages.get(at).and_then(|q| q.folder);
        p.folder = match (into, after) {
            (Some(f), Some(g)) if f == g && !p.pinned => Some(f),
            // Before a folder's first page: the folder is one place, so the page goes before it.
            _ => None,
        };
        let at = match into {
            Some(f) if p.folder.is_none() => s.pages.iter().position(|q| q.folder == Some(f)).unwrap_or(at),
            _ => at,
        };
        s.pages.insert(at, p);
        s.normalise();
        true
    }

    /// Moves a space to another place in the list (the current one stays current).
    pub fn move_space(&mut self, from: usize, to: usize) -> bool {
        let n = self.spaces.len();
        if from >= n || to >= n || from == to {
            return false;
        }
        let current = self.spaces.get(self.current).map(|s| s.id);
        let s = self.spaces.remove(from);
        self.spaces.insert(to, s);
        if let Some(id) = current {
            self.current = self.spaces.iter().position(|s| s.id == id).unwrap_or(0);
        }
        true
    }

    /// A new space after the others; its index.
    pub fn new_space(&mut self, name: &str) -> usize {
        let id = self.id();
        let n = self.spaces.len();
        // Each new space gets colours of its own, picked at random: a hue, a neighbour or a
        // complement, an intensity and light or dark.
        let mut r = Random::seeded(id);
        let hue = r.next() * 360.0;
        let spread = 20.0 + r.next() * 50.0;
        let second = if r.next() < 0.2 { (hue + 180.0) % 360.0 } else { (hue + spread) % 360.0 };
        let dark = r.next() < 0.7;
        self.spaces.push(Space {
            id,
            uid: crate::sync::uid(),
            name: name.to_string(),
            icon: 3,
            theme: Theme {
                source: Source::Gradient,
                dots: vec![Dot { h: hue, s: 0.55 + r.next() * 0.35 }, Dot { h: second, s: 0.5 + r.next() * 0.35 }],
                light: if dark { 0.42 + r.next() * 0.16 } else { 0.58 + r.next() * 0.14 },
                mode: if dark { Mode::Dark } else { Mode::Light },
                grain: 0.04,
                darkness: 0.0,
                dither: Dither { on: false, pattern: DitherPattern::Bayer, palette: DitherPalette::Colour, cell: 2.0, contrast: 1.2, exposure: 0.0 },
            },
            folders: Vec::new(),
            pages: Vec::new(),
            focus: None,
            isolated: false,
        });
        n
    }

    /// Puts a page in a new folder of its own; the folder's id.
    pub fn new_folder(&mut self, id: PageId, name: &str) -> Option<FolderId> {
        let si = self.space_of(id)?;
        let fid = self.id();
        let hue = crate::theme::new_folder_hue(fid);
        let s = &mut self.spaces[si];
        let p = s.page_mut(id)?;
        p.pinned = false;
        p.folder = Some(fid);
        s.folders.push(Folder { id: fid, uid: crate::sync::uid(), name: name.to_string(), hue, collapsed: false });
        s.normalise();
        Some(fid)
    }

    /// Puts a page into a folder of its space (after the folder's last page).
    pub fn join_folder(&mut self, id: PageId, folder: FolderId) -> bool {
        let Some(si) = self.space_of(id) else { return false };
        let s = &mut self.spaces[si];
        if s.folder(folder).is_none() {
            return false;
        }
        let Some(i) = s.index_of(id) else { return false };
        let mut p = s.pages.remove(i);
        p.pinned = false;
        p.folder = Some(folder);
        let at = s.pages.iter().rposition(|q| q.folder == Some(folder)).map_or(s.pages.len(), |k| k + 1);
        s.pages.insert(at, p);
        s.normalise();
        true
    }

    /// Renames a folder (in whichever space it is).
    pub fn rename_folder(&mut self, folder: FolderId, name: &str) -> bool {
        let name = name.trim();
        if name.is_empty() {
            return false;
        }
        for s in &mut self.spaces {
            if let Some(f) = s.folders.iter_mut().find(|f| f.id == folder) {
                f.name = name.to_string();
                return true;
            }
        }
        false
    }

    /// Gives a folder (in whichever space it is) another colour. False if it's that colour already.
    pub fn set_folder_hue(&mut self, folder: FolderId, hue: f32) -> bool {
        let hue = hue.rem_euclid(360.0);
        for s in &mut self.spaces {
            if let Some(f) = s.folders.iter_mut().find(|f| f.id == folder) {
                if (f.hue - hue).abs() < 0.001 {
                    return false;
                }
                f.hue = hue;
                return true;
            }
        }
        false
    }

    /// Takes a page out of its folder (the folder goes when it's empty).
    pub fn leave_folder(&mut self, id: PageId) {
        let Some(si) = self.space_of(id) else { return };
        let s = &mut self.spaces[si];
        if let Some(i) = s.index_of(id) {
            let mut p = s.pages.remove(i);
            p.folder = None;
            // Just after the folder's last page.
            let after = s.pages.iter().rposition(|q| q.folder.is_some() && q.folder == s.pages.get(i.saturating_sub(1)).and_then(|x| x.folder)).map_or(i, |j| j + 1);
            s.pages.insert(after.min(s.pages.len()), p);
        }
        s.normalise();
    }

    /// Puts a page to sleep, in any space. Its snapshot stays; it wakes when focused.
    pub fn sleep(&mut self, id: PageId) -> u32 {
        for s in &mut self.spaces {
            if let Some(p) = s.page_mut(id).filter(|p| p.state == PageState::Awake) {
                p.state = PageState::Asleep;
                return p.mem_mb;
            }
        }
        0
    }

    /// Awake pages unused for `secs` (never a space's focused page): (space, page, MB).
    pub fn idle(&self, now: f64, secs: f64) -> Vec<(usize, PageId, u32)> {
        self.spaces
            .iter()
            .enumerate()
            .flat_map(|(i, s)| {
                s.pages
                    .iter()
                    .filter(move |p| p.state == PageState::Awake && Some(p.id) != s.focus && now - p.last_used >= secs)
                    .map(move |p| (i, p.id, p.mem_mb))
            })
            .collect()
    }

    /// Pages that may go to sleep by themselves, once the browser says they've been out of sight long
    /// enough and nothing in them would be lost: not pinned ones, a space's front page, ones with
    /// sound or developer tools, floats, or the agents' (an agent may be using them).
    pub fn may_sleep(&self) -> Vec<PageId> {
        self.spaces
            .iter()
            .filter(|s| s.name != crate::state::AGENT_SPACE)
            .flat_map(|s| {
                s.pages.iter().filter(|p| {
                    p.state == PageState::Awake
                        && Some(p.id) != s.focus
                        && !p.pinned
                        && !p.closing
                        && p.audio == Audio::Silent
                        && p.loading.is_none()
                        && p.float == Float::None
                        && p.devtools == 0.0
                        && p.side == 0.0
                })
            })
            .map(|p| p.id)
            .collect()
    }

    /// The browser's memory in MB: as measured (every process's private footprint, from the
    /// browser), or before the first measurement a guess from the awake pages.
    pub fn memory_mb(&self) -> u32 {
        self.measured_mb.unwrap_or_else(|| {
            180 + self.spaces.iter().flat_map(|s| &s.pages).filter(|p| p.state == PageState::Awake).map(|p| p.mem_mb).sum::<u32>()
        })
    }

    /// The browser measured its memory: the total, and each page's (its renderer's, split among
    /// the pages sharing it). Pages it didn't name (asleep, or not loaded) take none.
    pub fn set_memory(&mut self, total_mb: u32, pages: &[(PageId, u32)]) {
        self.measured_mb = Some(total_mb);
        for p in self.spaces.iter_mut().flat_map(|s| s.pages.iter_mut()) {
            p.mem_mb = pages.iter().find(|(id, _)| *id == p.id).map_or(0, |(_, mb)| *mb);
        }
    }
}

/// A small random source (xorshift), seeded from the clock and a value: new spaces' colours.
struct Random(u64);

impl Random {
    fn seeded(salt: u64) -> Random {
        let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_nanos() as u64);
        let mut x = t ^ salt.wrapping_mul(0x9E37_79B9_7F4A_7C15) ^ 0xD1B5_4A32_D192_ED03;
        if x == 0 {
            x = 0x2545_F491_4F6C_DD1D;
        }
        let mut r = Random(x);
        r.next();
        r
    }

    /// 0 ≤ value < 1.
    fn next(&mut self) -> f32 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        (x >> 40) as f32 / (1u64 << 24) as f32
    }
}

#[cfg(test)]
mod unread_tests {
    use super::{same_address, unread_in_title};

    #[test]
    fn pin_addresses() {
        assert!(same_address("https://mail.example.com/", "https://mail.example.com"));
        assert!(same_address("https://a.example/x#top", "https://a.example/x"));
        assert!(!same_address("https://a.example/x", "https://a.example/y"));
    }

    #[test]
    fn counts_in_titles() {
        assert_eq!(unread_in_title("(3) WhatsApp"), 3);
        assert_eq!(unread_in_title("(12+) Instagram"), 12);
        assert_eq!(unread_in_title("[2] Slack"), 2);
        assert_eq!(unread_in_title("(1,204) YouTube"), 1204);
        assert_eq!(unread_in_title("Inbox (5) - me@example.com - Gmail"), 5);
        assert_eq!(unread_in_title("Inbox - me@example.com - Gmail"), 0);
        assert_eq!(unread_in_title("Plan (2024)"), 0);
        assert_eq!(unread_in_title("WhatsApp"), 0);
        assert_eq!(unread_in_title("(beta) Notes"), 0);
    }
}

#[cfg(test)]
mod corner_tests {
    use super::{Corners, Metrics, Settings};

    #[test]
    fn the_window_follows_the_pages() {
        // On by default: the window's corners are the pages' radius plus the margin.
        let s = Settings::default();
        assert!(s.concentric);
        let m = Metrics::new(&s);
        assert_eq!((m.radius, m.window_corner(&s)), (20.0, Some(28.0)));
        let round = Settings { corners: Corners::Round, ..Settings::default() };
        let m = Metrics::new(&round);
        assert_eq!((m.radius, m.window_corner(&round)), (13.0, Some(21.0)));
        // The bar: its groups' 36 pt, the margin outside them, and the same gap as ever inside.
        assert_eq!(Metrics::new(&s).band, 36.0 + 5.0 + 8.0);
        // Off: the system's.
        let off = Settings { concentric: false, ..round };
        assert_eq!(Metrics::new(&off).band, 45.0);
        assert_eq!(Metrics::new(&off).window_corner(&off), None);
    }

}
