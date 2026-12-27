//! What a screen reader sees (Narrator, NVDA: UI Automation). Tsubasa draws its own interface, so
//! it says what's there itself: each frame's controls (the same rectangles the mouse finds) with
//! the words drawn in them, which one has the keyboard, and what the grip says for a moment. Pages
//! are Chromium's own, in windows of their own beside these. Nothing is gathered until something
//! asks.

use std::cell::Cell;

use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, WPARAM};
use windows::Win32::Graphics::Gdi::{ClientToScreen, ScreenToClient};
use windows::Win32::System::Com::SAFEARRAY;
use windows::Win32::System::Ole::{SafeArrayCreateVector, SafeArrayPutElement};
use windows::Win32::System::Variant::{VARIANT, VT_I4};
use windows::Win32::UI::Accessibility::*;
use windows::core::{BSTR, IUnknown, Interface, Result, implement};

use crate::core::*;
use crate::gfx::R;
use crate::win::{Hit, State, win_of};

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Role {
    Button,
    Tab,
    Item,
    Edit,
    Text,
}

/// Something in the window: where (points), what, and what it does.
#[derive(Clone, PartialEq, Debug)]
pub struct Node {
    pub id: i32,
    pub r: R,
    pub role: Role,
    pub name: String,
    /// A field's text.
    pub value: String,
    pub hit: Hit,
    /// On or off, for what's either; chosen, for one of several.
    pub on: Option<bool>,
}

/// What to tell once the state is free.
enum Said {
    Focus(i32),
    Changed,
    Words(String),
}

#[derive(Default)]
pub struct Access {
    /// Something asked, once: from then on each frame is gathered.
    pub on: bool,
    pub nodes: Vec<Node>,
    focus: Option<i32>,
    words: String,
    said: Vec<Said>,
}

fn id_of(what: &str) -> i32 { (crate::ui::key(what) as i32) & 0x7fff_ffff }

/// The words drawn in `r`, in the order they were.
fn words_in(said: &[(R, String)], r: R) -> Vec<usize> {
    said.iter()
        .enumerate()
        .filter(|(_, (t, _))| r.contains(t.x + (t.w / 2.0).min(4.0), t.cy()) && t.w <= r.w + 8.0 && t.h <= r.h + 8.0)
        .map(|(i, _)| i)
        .collect()
}

/// A control without words of its own (a switch): its row's title, in the column on its left.
fn words_beside(said: &[(R, String)], r: R) -> Option<usize> {
    said.iter()
        .enumerate()
        .filter(|(_, (t, _))| t.x < r.x && (t.cy() - r.cy()).abs() < 26.0)
        .min_by(|a, b| b.1.0.x.total_cmp(&a.1.0.x).then(a.1.0.y.total_cmp(&b.1.0.y)))
        .map(|(i, _)| i)
}

impl State {
    /// What a control of the bar or a grip says under the pointer, with its shortcut.
    pub fn hit_tip(&self, h: Hit) -> Option<String> {
        let keys = match h {
            Hit::GripBack(_) => "Alt+Left",
            Hit::GripForward(_) => "Alt+Right",
            Hit::GripReload(_) => "Ctrl+R",
            Hit::GripClose(_) => "Ctrl+W",
            Hit::DockPlus => "Ctrl+T",
            Hit::Search if !self.bar_shows("searchWords") => "Ctrl+T",
            Hit::DockClose(_) => return Some("Close page".into()),
            Hit::GripSite(_) => return Some("Site: pop out, copy link, zoom, notifications and more".into()),
            Hit::GripMove(_) => return Some("Drag to move the page along the strip".into()),
            Hit::GripWidth(_) => return Some("Width (or drag the page\u{2019}s right edge)".into()),
            Hit::GripPin(_) | Hit::GripDev(_) | Hit::PinBack(_) | Hit::Downloads | Hit::Extensions | Hit::Settings => "",
            _ => return None,
        };
        let words = self.hit_words(h)?;
        Some(if keys.is_empty() { words } else { format!("{words} ({keys})") })
    }

    /// A control that shows only a picture, in words.
    fn hit_words(&self, h: Hit) -> Option<String> {
        let title = |id: u64| {
            self.all_pages.iter().chain(&self.pages).find(|p| p.id == id).map_or("page".to_string(), |p| {
                let t = if !p.title.is_empty() { &p.title } else if !p.domain.is_empty() { &p.domain } else { "New page" };
                if p.has(PAGE_ASLEEP) { format!("{t}, asleep") } else { t.to_string() }
            })
        };
        Some(match h {
            Hit::Dock(id) => title(id),
            Hit::Overview(id) => title(id),
            Hit::Asleep(id) => format!("Wake {}", title(id)),
            Hit::Grip(id) => format!("{}: controls", title(id)),
            Hit::GripBack(_) => "Back".into(),
            Hit::GripForward(_) => "Forward".into(),
            Hit::GripReload(_) => "Reload".into(),
            Hit::GripWidth(_) => "Page width".into(),
            Hit::GripPin(id) => if self.pages.iter().any(|p| p.id == id && p.has(PAGE_PINNED)) { "Unpin page" } else { "Pin page" }.into(),
            Hit::GripClose(_) => "Close page".into(),
            Hit::DockClose(id) => format!("Close {}", title(id)),
            Hit::GripDev(_) => "Developer".into(),
            Hit::GripSite(_) => "Site".into(),
            Hit::GripAddress(id) => format!("Address: {}", self.pages.iter().find(|p| p.id == id).map_or("", |p| p.domain.as_str())),
            Hit::GripBoosts(_) => "Boosts".into(),
            Hit::RewindDial => "Time".into(),
            Hit::CardCorner(_) => "Resize the piece".into(),
            Hit::PeekOpen(_) => "Open Peek as a page".into(),
            Hit::PeekClose(_) => "Close Peek".into(),
            Hit::Space => format!("Space: {}", self.spaces.iter().find(|s| s.current).map_or("", |s| s.name.as_str())),
            Hit::DockPlus => "New page".into(),
            Hit::DockMore => "More pages".into(),
            Hit::PinBack(_) => "Back to the pinned address".into(),
            Hit::Downloads => "Downloads".into(),
            Hit::Extensions => "Extensions".into(),
            Hit::Memory => format!("Memory: {} MB", if self.memory_total > 0 { self.memory_total } else { self.core.memory_mb() }),
            Hit::Search => "Search or open an address".into(),
            Hit::Settings => "Layout and settings".into(),
            Hit::Min => "Minimize".into(),
            Hit::Max => if self.maximized { "Restore" } else { "Maximize" }.into(),
            Hit::Close => "Close".into(),
            Hit::PanelField => "Search or address".into(),
            Hit::FindField => "Find in the page".into(),
            Hit::FindPrev => "Previous match".into(),
            Hit::FindNext => "Next match".into(),
            Hit::FindClose => "Close find".into(),
            Hit::PopField => "Name".into(),
            Hit::PanelRow(i) => {
                let r = self.rows.iter().find(|r| r.index == i).or_else(|| self.rows.get(i as usize))?;
                [r.title.as_str(), r.sub.as_str(), if r.asleep { "asleep" } else { "" }].into_iter().filter(|t| !t.is_empty()).collect::<Vec<_>>().join(", ")
            }
            Hit::Act(k) => match (self.ui.tips.get(&k), self.ui.pictures.get(&k).copied().unwrap_or_default()) {
                (Some(t), _) => t.clone(),
                (_, '\u{E711}') => "Close".into(),
                (_, '\u{E718}') => "Pin".into(),
                (_, '\u{E74D}') => "Delete".into(),
                (_, '\u{E767}') => "Sound".into(),
                (_, '\u{E8C8}') => "Copy".into(),
                _ => return None,
            },
            _ => return None,
        })
    }

    /// This frame's controls and words, for who listens.
    pub fn gather_access(&mut self) {
        let texts = self.g.said.replace(self.access.on.then(Vec::new)).unwrap_or_default();
        if !self.access.on {
            return;
        }
        let said: Vec<(R, String)> = texts.into_iter().filter(|(_, t)| !t.trim().is_empty() && !t.chars().all(|c| ('\u{E000}'..='\u{F8FF}').contains(&c))).collect();
        let mut used = vec![false; said.len()];
        let mut nodes: Vec<Node> = vec![];
        let whole = |r: &R| r.w >= self.w - 2.0 && r.h >= self.h - 2.0;
        for (r, h) in &self.hits {
            let role = match h {
                Hit::None | Hit::Caption | Hit::Wallpaper | Hit::RewindBack | Hit::PanelBody | Hit::PopBody | Hit::PanelScrim | Hit::PopScrim | Hit::OverviewScrim | Hit::PeekScrim(_) | Hit::Edge(_) | Hit::DrawerEdge(..) | Hit::GripMove(_) | Hit::Pad | Hit::Slide(_) => continue,
                Hit::Dock(_) => Role::Tab,
                Hit::PanelRow(_) => Role::Item,
                Hit::Edit(_) | Hit::PanelField | Hit::FindField | Hit::PopField => Role::Edit,
                _ => Role::Button,
            };
            // Under something else (a card, the dimmed window), or out of sight in a scrolled list.
            if r.w < 2.0 || r.h < 2.0 || whole(r) || self.hit_at(r.cx(), r.cy()) != *h || nodes.iter().any(|n| n.hit == *h) {
                continue;
            }
            let inside = words_in(&said, *r);
            for i in &inside {
                used[*i] = true;
            }
            // (Not the letter that stands in for an icon.)
            let letters = inside.iter().any(|i| said[*i].1.chars().count() > 1);
            let drawn = inside.iter().map(|i| said[*i].1.as_str()).filter(|t| !letters || t.chars().count() > 1).collect::<Vec<_>>().join(", ");
            let name = match self.hit_words(*h) {
                Some(n) => n,
                None if role != Role::Edit && !drawn.is_empty() => drawn,
                None => match words_beside(&said, *r) {
                    Some(i) => {
                        used[i] = true;
                        said[i].1.clone()
                    }
                    None => continue,
                },
            };
            let on = match h {
                Hit::Dock(id) => Some(self.pages.iter().any(|p| p.id == *id && p.has(PAGE_FOCUSED))),
                Hit::PanelRow(i) => Some(self.panel.sel == *i),
                Hit::PanelScope(i) => Some(self.panel.scope == *i),
                Hit::Act(k) => self.ui.states.get(k).copied(),
                _ => None,
            };
            let value = match h {
                Hit::PanelField => self.field.text(),
                Hit::PopField => self.pop_field.text(),
                Hit::FindField => self.find.as_ref().map(|f| f.field.text()).unwrap_or_default(),
                Hit::Edit(k) => self.ui.fields.get(k).map(|f| f.text()).unwrap_or_default(),
                _ => String::new(),
            };
            nodes.push(Node { id: id_of(&format!("{h:?}")), r: *r, role, name, value, hit: *h, on });
        }
        // Words on their own: a card's title, what it says.
        for (i, (r, t)) in said.iter().enumerate() {
            let at = (r.x + (r.w / 2.0).min(4.0), r.cy());
            let over = self.hits.iter().rev().find(|(h, _)| h.contains(at.0, at.1));
            if used[i] || t.chars().count() < 2 || over.is_some_and(|(h, _)| whole(h)) || nodes.iter().any(|n| n.role == Role::Text && n.name == *t) {
                continue;
            }
            nodes.push(Node { id: id_of(&format!("text {t}")), r: *r, role: Role::Text, name: t.clone(), value: String::new(), hit: Hit::None, on: None });
        }
        let focus = self.access_focus(&nodes);
        let words = self.ev.note.as_ref().map(|n| n.text.clone()).or_else(|| self.toast.as_ref().map(|t| t.0.clone())).unwrap_or_default();
        let a = &mut self.access;
        if a.nodes.iter().map(|n| (n.id, &n.name)).ne(nodes.iter().map(|n| (n.id, &n.name))) {
            a.said.push(Said::Changed);
        }
        a.nodes = nodes;
        if a.focus != focus {
            a.focus = focus;
            a.said.extend(focus.map(Said::Focus));
        }
        if a.words != words {
            a.words = words.clone();
            if !words.is_empty() {
                a.said.push(Said::Words(words));
            }
        }
    }

    /// What has the keyboard, when it isn't the page.
    fn access_focus(&self, nodes: &[Node]) -> Option<i32> {
        let of = |h: Hit| nodes.iter().find(|n| n.hit == h).map(|n| n.id);
        if let Some(k) = self.ui.field {
            return of(Hit::Edit(k));
        }
        if self.panel.open && !self.searching() {
            return of(Hit::PanelRow(self.panel.sel)).or_else(|| of(Hit::PanelField));
        }
        if self.pop.is_some() {
            return of(Hit::PopField);
        }
        self.find.is_some().then(|| of(Hit::FindField)).flatten()
    }
}

/// WM_GETOBJECT for UI Automation: Tsubasa's window as it has it.
pub fn asked(hwnd: HWND, w: WPARAM, l: LPARAM) -> Option<LRESULT> {
    if l.0 as i32 != UiaRootObjectId {
        return None;
    }
    let win = win_of(hwnd)?;
    if win.with(|st| !std::mem::replace(&mut st.access.on, true)) == Some(true) {
        // The first time: a frame that's gathered (the one before turns it on).
        win.frame_now();
        win.frame_now();
    }
    let root: IRawElementProviderSimple = Element { hwnd, id: None }.into();
    Some(unsafe { UiaReturnRawElementProvider(hwnd, w, l, &root) })
}

/// What the last frames had to tell.
pub fn tell(hwnd: HWND) {
    thread_local!(static TELLING: Cell<bool> = const { Cell::new(false) });
    let Some(said) = win_of(hwnd).and_then(|w| w.peek(|st| if st.access.said.is_empty() { None } else { Some(std::mem::take(&mut st.access.said)) })).flatten() else { return };
    if TELLING.replace(true) {
        return;
    }
    unsafe {
        if UiaClientsAreListening().as_bool() {
            let root: IRawElementProviderSimple = Element { hwnd, id: None }.into();
            for s in said {
                let _ = match s {
                    Said::Focus(id) => UiaRaiseAutomationEvent(&IRawElementProviderSimple::from(Element { hwnd, id: Some(id) }), UIA_AutomationFocusChangedEventId),
                    Said::Changed => UiaRaiseStructureChangedEvent(&root, StructureChangeType_ChildrenInvalidated, std::ptr::null_mut(), 0),
                    Said::Words(t) => UiaRaiseNotificationEvent(&root, NotificationKind_Other, NotificationProcessing_ImportantMostRecent, &BSTR::from(t), &BSTR::from("tsubasa")),
                };
            }
        }
    }
    TELLING.set(false);
}

/// The window (no `id`), or something in it. Only names it: what it is comes from the last frame.
#[implement(IRawElementProviderSimple, IRawElementProviderFragment, IRawElementProviderFragmentRoot, IInvokeProvider, IToggleProvider, ISelectionItemProvider, IValueProvider)]
struct Element {
    hwnd: HWND,
    id: Option<i32>,
}

fn gone<T>() -> Result<T> { Err(windows::core::Error::from_hresult(windows::core::HRESULT(UIA_E_ELEMENTNOTAVAILABLE as i32))) }

fn none<T>() -> Result<T> { Err(windows::core::Error::empty()) }

impl Element {
    fn read<T>(&self, f: impl FnOnce(&State) -> Option<T>) -> Option<T> { win_of(self.hwnd)?.peek(|st| f(st)).flatten() }

    fn node(&self) -> Option<Node> { self.read(|st| st.access.nodes.iter().find(|n| Some(n.id) == self.id).cloned()) }

    fn at(&self, id: Option<i32>) -> Element { Element { hwnd: self.hwnd, id } }

    /// As a click there.
    fn press(&self) -> Result<()> {
        let Some(n) = self.node() else { return gone() };
        if let Some(w) = win_of(self.hwnd) {
            w.with(|st| match n.hit {
                Hit::Edit(k) => st.ui_focus(k),
                h => st.click(h),
            });
        }
        Ok(())
    }

    fn screen(&self, r: R) -> UiaRect {
        let s = self.read(|st| Some(st.scale)).unwrap_or(1.0);
        let mut p = POINT::default();
        unsafe {
            let _ = ClientToScreen(self.hwnd, &mut p);
        }
        UiaRect { left: f64::from(p.x) + f64::from(r.x * s), top: f64::from(p.y) + f64::from(r.y * s), width: f64::from(r.w * s), height: f64::from(r.h * s) }
    }
}

impl IRawElementProviderSimple_Impl for Element_Impl {
    // (The window's own thread answers.)
    fn ProviderOptions(&self) -> Result<ProviderOptions> { Ok(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading) }

    fn GetPatternProvider(&self, pattern: UIA_PATTERN_ID) -> Result<IUnknown> {
        let Some(n) = self.node() else { return none() };
        let on = n.on.is_some();
        let has = match pattern {
            UIA_InvokePatternId => matches!(n.role, Role::Button | Role::Item | Role::Tab),
            UIA_TogglePatternId => on && n.role == Role::Button,
            UIA_SelectionItemPatternId => on && n.role != Role::Button,
            UIA_ValuePatternId => n.role == Role::Edit,
            _ => false,
        };
        if has { Ok(IRawElementProviderSimple::from(self.at(self.id)).into()) } else { none() }
    }

    fn GetPropertyValue(&self, property: UIA_PROPERTY_ID) -> Result<VARIANT> {
        let Some(n) = self.node() else {
            return Ok(if self.id.is_none() && property == UIA_NamePropertyId { VARIANT::from(BSTR::from("Tsubasa")) } else { VARIANT::default() });
        };
        Ok(match property {
            UIA_NamePropertyId => VARIANT::from(BSTR::from(n.name)),
            UIA_AutomationIdPropertyId => VARIANT::from(BSTR::from(format!("{:?}", n.hit))),
            UIA_ControlTypePropertyId => VARIANT::from(
                match n.role {
                    Role::Button => UIA_ButtonControlTypeId,
                    Role::Tab => UIA_TabItemControlTypeId,
                    Role::Item => UIA_ListItemControlTypeId,
                    Role::Edit => UIA_EditControlTypeId,
                    Role::Text => UIA_TextControlTypeId,
                }
                .0,
            ),
            UIA_IsControlElementPropertyId | UIA_IsContentElementPropertyId | UIA_IsEnabledPropertyId => VARIANT::from(true),
            UIA_IsKeyboardFocusablePropertyId => VARIANT::from(n.role != Role::Text),
            UIA_HasKeyboardFocusPropertyId => VARIANT::from(self.read(|st| st.access.focus) == self.id),
            _ => VARIANT::default(),
        })
    }

    fn HostRawElementProvider(&self) -> Result<IRawElementProviderSimple> { if self.id.is_none() { unsafe { UiaHostProviderFromHwnd(self.hwnd) } } else { none() } }
}

impl IRawElementProviderFragment_Impl for Element_Impl {
    fn Navigate(&self, to: NavigateDirection) -> Result<IRawElementProviderFragment> {
        let ids = self.read(|st| Some(st.access.nodes.iter().map(|n| n.id).collect::<Vec<_>>())).unwrap_or_default();
        let next = match self.id {
            None => match to {
                NavigateDirection_FirstChild => ids.first().copied(),
                NavigateDirection_LastChild => ids.last().copied(),
                _ => None,
            },
            Some(_) if to == NavigateDirection_Parent => return Ok(self.at(None).into()),
            Some(id) => ids.iter().position(|i| *i == id).and_then(|i| match to {
                NavigateDirection_NextSibling => ids.get(i + 1).copied(),
                NavigateDirection_PreviousSibling => i.checked_sub(1).map(|i| ids[i]),
                _ => None,
            }),
        };
        next.map_or_else(none, |id| Ok(self.at(Some(id)).into()))
    }

    fn GetRuntimeId(&self) -> Result<*mut SAFEARRAY> {
        let Some(id) = self.id else { return Ok(std::ptr::null_mut()) };
        unsafe {
            let a = SafeArrayCreateVector(VT_I4, 0, 2);
            for (i, v) in [UiaAppendRuntimeId as i32, id].iter().enumerate() {
                SafeArrayPutElement(a, &(i as i32), std::ptr::from_ref(v).cast())?;
            }
            Ok(a)
        }
    }

    fn BoundingRectangle(&self) -> Result<UiaRect> { Ok(self.node().map_or(UiaRect::default(), |n| self.screen(n.r))) }

    fn GetEmbeddedFragmentRoots(&self) -> Result<*mut SAFEARRAY> { Ok(std::ptr::null_mut()) }

    fn SetFocus(&self) -> Result<()> {
        match self.node() {
            Some(n) if n.role == Role::Edit => self.press(),
            _ => Ok(()),
        }
    }

    fn FragmentRoot(&self) -> Result<IRawElementProviderFragmentRoot> { Ok(self.at(None).into()) }
}

impl IRawElementProviderFragmentRoot_Impl for Element_Impl {
    fn ElementProviderFromPoint(&self, x: f64, y: f64) -> Result<IRawElementProviderFragment> {
        let mut p = POINT { x: x as i32, y: y as i32 };
        unsafe {
            let _ = ScreenToClient(self.hwnd, &mut p);
        }
        let id = self.read(|st| {
            let (x, y) = (p.x as f32 / st.scale, p.y as f32 / st.scale);
            st.access.nodes.iter().rev().find(|n| n.r.contains(x, y)).map(|n| n.id)
        });
        Ok(self.at(id).into())
    }

    fn GetFocus(&self) -> Result<IRawElementProviderFragment> { self.read(|st| st.access.focus).map_or_else(none, |id| Ok(self.at(Some(id)).into())) }
}

impl IInvokeProvider_Impl for Element_Impl {
    fn Invoke(&self) -> Result<()> { self.press() }
}

impl IToggleProvider_Impl for Element_Impl {
    fn Toggle(&self) -> Result<()> { self.press() }
    fn ToggleState(&self) -> Result<ToggleState> { Ok(if self.node().and_then(|n| n.on) == Some(true) { ToggleState_On } else { ToggleState_Off }) }
}

impl ISelectionItemProvider_Impl for Element_Impl {
    fn Select(&self) -> Result<()> { self.press() }
    fn AddToSelection(&self) -> Result<()> { self.press() }
    fn RemoveFromSelection(&self) -> Result<()> { Ok(()) }
    fn IsSelected(&self) -> Result<windows::core::BOOL> { Ok((self.node().and_then(|n| n.on) == Some(true)).into()) }
    fn SelectionContainer(&self) -> Result<IRawElementProviderSimple> { none() }
}

impl IValueProvider_Impl for Element_Impl {
    fn SetValue(&self, _: &windows::core::PCWSTR) -> Result<()> { Err(windows::Win32::Foundation::E_NOTIMPL.into()) }
    fn Value(&self) -> Result<BSTR> { Ok(self.node().map_or(BSTR::new(), |n| BSTR::from(n.value))) }
    // (Typed into with the keyboard.)
    fn IsReadOnly(&self) -> Result<windows::core::BOOL> { Ok(true.into()) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn controls_are_named_by_their_words() {
        let t = |x, y, w, s: &str| (R::new(x, y, w, 18.0), s.to_string());
        let said = [t(-90.0, 10.0, 60.0, "Layout"), t(20.0, 10.0, 200.0, "Restore pages"), t(20.0, 28.0, 300.0, "From the last time"), t(500.0, 12.0, 60.0, "Every page"), t(20.0, 80.0, 200.0, "Preload pages")];
        assert_eq!(words_in(&said, R::new(490.0, 6.0, 90.0, 28.0)), [3]);
        // A switch in the first row, and one in the second.
        assert_eq!(words_beside(&said, R::new(500.0, 12.0, 40.0, 22.0)), Some(1));
        assert_eq!(words_beside(&said, R::new(500.0, 80.0, 40.0, 22.0)), Some(4));
        assert_eq!(words_beside(&said, R::new(500.0, 200.0, 40.0, 22.0)), None);
    }
}
