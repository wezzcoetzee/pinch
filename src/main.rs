//! Pinch: a lightweight screenshot-and-pin tool.
//!
//! Runs from the menu bar. ⌃1 captures a region, ⌃⇧1 the whole screen, ⌃2 pins
//! the clipboard, ⌃3 restores the last closed pin. Shortcuts can be changed in
//! the config file (see `config.rs`). The first launch, and any launch without
//! Screen Recording, opens setup (see `onboarding.rs`). Any action can also be
//! run at launch by its id, e.g. `pinch --capture`.

mod annotate;
mod capture;
mod config;
mod gfx;
mod hud;
mod icon;
mod ocr;
mod onboarding;
mod overlay;
mod pin;
mod platform;
#[cfg(test)]
mod preview;
mod toolbar;

use std::borrow::Cow;
use std::cell::RefCell;
use std::path::{Path, PathBuf};
use std::str::FromStr;
use std::time::{Duration, Instant};

use arboard::{Clipboard, ImageData};
use global_hotkey::hotkey::{HotKey, Modifiers};
use global_hotkey::{GlobalHotKeyEvent, GlobalHotKeyManager, HotKeyState};
use image::RgbaImage;
use tray_icon::menu::accelerator::Accelerator;
use tray_icon::menu::{CheckMenuItem, Menu, MenuEvent, MenuId, MenuItem, PredefinedMenuItem};
use tray_icon::{Icon, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
use winit::application::ApplicationHandler;
use winit::dpi::LogicalPosition;
use winit::event::{StartCause, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop, EventLoopProxy};
use winit::window::WindowId;

use capture::{Frame, Snapshot};
use config::Config;
use hud::{Hud, Kind, Notice, Place};
use onboarding::{Choice, Onboarding, Step};
use overlay::{Export, Outcome, Overlay};
use pin::{Command, Pin, PinSeed};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Action {
    Capture,
    CaptureScreen,
    PinClipboard,
    RestorePin,
    TogglePins,
    CloseAllPins,
    SetUp,
    EditShortcuts,
    ReloadShortcuts,
    Quit,
}

impl Action {
    /// In tray menu order.
    const ALL: [Action; 10] = [
        Action::Capture,
        Action::CaptureScreen,
        Action::PinClipboard,
        Action::RestorePin,
        Action::TogglePins,
        Action::CloseAllPins,
        Action::SetUp,
        Action::EditShortcuts,
        Action::ReloadShortcuts,
        Action::Quit,
    ];

    /// Used for the config file, menu ids and `--id` launch flags.
    const fn id(self) -> &'static str {
        match self {
            Action::Capture => "capture",
            Action::CaptureScreen => "capture-screen",
            Action::PinClipboard => "pin-clipboard",
            Action::RestorePin => "restore-pin",
            Action::TogglePins => "toggle-pins",
            Action::CloseAllPins => "close-pins",
            Action::SetUp => "set-up",
            Action::EditShortcuts => "edit-shortcuts",
            Action::ReloadShortcuts => "reload-shortcuts",
            Action::Quit => "quit",
        }
    }

    const fn label(self) -> &'static str {
        match self {
            Action::Capture => "Capture",
            Action::CaptureScreen => "Capture Screen",
            Action::PinClipboard => "Pin Clipboard",
            Action::RestorePin => "Restore Last Pin",
            Action::TogglePins => "Hide Pins",
            Action::CloseAllPins => "Close All Pins",
            Action::SetUp => "Set Up Pinch…",
            Action::EditShortcuts => "Edit Shortcuts…",
            Action::ReloadShortcuts => "Reload Shortcuts",
            Action::Quit => "Quit Pinch",
        }
    }

    /// The menu item's text: `label`, except that Hide Pins reads Show Pins while they are hidden.
    const fn menu_text(self, pins_hidden: bool) -> &'static str {
        match self {
            Action::TogglePins if pins_hidden => "Show Pins",
            _ => self.label(),
        }
    }

    /// Global shortcut when the config file doesn't set one (PixPin's defaults).
    const fn default_shortcut(self) -> Option<&'static str> {
        match self {
            Action::Capture => Some("ctrl+1"),
            Action::CaptureScreen => Some("ctrl+shift+1"),
            Action::PinClipboard => Some("ctrl+2"),
            Action::RestorePin => Some("ctrl+3"),
            _ => None,
        }
    }

    /// Whether a separator goes above this action in the tray menu.
    const fn starts_group(self) -> bool {
        matches!(self, Action::TogglePins | Action::SetUp | Action::Quit)
    }

    fn from_id(id: &str) -> Option<Action> {
        Action::ALL.into_iter().find(|a| a.id() == id)
    }
}

/// Each action's shortcut: the config's choice, else the default. Unknown
/// action ids and unparsable shortcuts are logged and skipped; the second
/// value says so in a few words, for the user.
fn shortcuts(config: &Config) -> (Vec<(Action, HotKey)>, Vec<String>) {
    let mut problems = Vec::new();
    for id in config.shortcuts.keys() {
        if Action::from_id(id).is_none() {
            eprintln!("config: unknown action {id:?}");
            problems.push(format!("unknown action {id}"));
        }
    }
    let wanted = Action::ALL
        .into_iter()
        .filter_map(|action| {
            let text = config
                .shortcuts
                .get(action.id())
                .map(String::as_str)
                .or(action.default_shortcut())
                .filter(|text| !text.trim().is_empty())?;
            HotKey::from_str(text)
                .inspect_err(|e| {
                    eprintln!("config: {} = {text:?}: {e}", action.id());
                    problems.push(format!("can't read the {} shortcut", action.label()));
                })
                .ok()
                .map(|hotkey| (action, hotkey))
        })
        .collect();
    (wanted, problems)
}

/// What "Edit Shortcuts…" writes the first time, so there is something to edit.
fn config_template() -> String {
    let mut out = String::from(
        "# Pinch global shortcuts. After saving, choose \"Reload Shortcuts\" from the\n\
         # menu bar icon.\n\
         #\n\
         # Modifiers: ctrl, shift, alt (option), cmd. Keys: letters, digits, F1-F12,\n\
         # space, and names like Backquote or Minus. \"\" turns a shortcut off.\n\
         \n\
         [shortcuts]\n",
    );
    for action in Action::ALL {
        let value = action.default_shortcut().unwrap_or("");
        let comment = if value.is_empty() { "# " } else { "" };
        out += &format!("{comment}{} = \"{value}\"\n", action.id());
    }
    out
}

/// The tray menu id of Launch at Login, a setting rather than an action.
const LOGIN_ITEM_ID: &str = "launch-at-login";

thread_local! {
    /// The tray's Launch at Login checkbox. Tray clicks reach `sync_login_item`
    /// on the main thread before the menu opens, where `App` is out of reach.
    static LOGIN_ITEM: RefCell<Option<CheckMenuItem>> = const { RefCell::new(None) };
}

/// Ticks Launch at Login when Pinch is a login item, which System Settings can
/// change at any time, and greys it out where it can't be set.
fn sync_login_item() {
    LOGIN_ITEM.with_borrow(|item| {
        if let Some(item) = item {
            let on = platform::launches_at_login();
            item.set_enabled(on.is_some());
            item.set_checked(on == Some(true));
        }
    });
}

enum UserEvent {
    HotKey(GlobalHotKeyEvent),
    Menu(MenuEvent),
    /// A message from a worker thread (text recognition, saving) for the HUD.
    Notify(Notice),
}

/// A capture started from the tray menu waits this long, so the closing menu isn't in the snapshot.
const MENU_CLOSE: Duration = Duration::from_millis(200);

/// Background work shows its busy message only once it has taken this long, so a
/// quick save is followed by one message, not two.
const BUSY_DELAY: Duration = Duration::from_millis(300);

/// Quit waits at most this long for a save or text recognition to finish.
const QUIT_WAIT: Duration = Duration::from_secs(5);

/// The menu bar icon's tooltip when it has nothing to say.
const TOOLTIP: &str = "Pinch";

/// The background jobs in flight and the message that says so.
struct Busy {
    jobs: usize,
    notice: Notice,
    /// When the message is due on screen; none while it is up or a capture has cleared it.
    due: Option<Instant>,
}

/// "pin" or "pins" for a count of `n`.
const fn pin_noun(n: usize) -> &'static str {
    if n == 1 { "pin" } else { "pins" }
}

struct App {
    proxy: EventLoopProxy<UserEvent>,
    tray: Option<TrayIcon>,
    /// The tray menu's items, to enable and disable them.
    menu_items: Vec<(Action, MenuItem)>,
    hotkeys: Option<GlobalHotKeyManager>,
    shortcuts: Vec<(Action, HotKey)>,
    /// Shortcuts another app already holds.
    taken: Vec<(Action, HotKey)>,
    overlay: Option<Overlay>,
    onboarding: Option<Onboarding>,
    /// Whether anything has ever been captured (kept across launches), for setup's last step.
    captured: bool,
    /// The last exported selection, for reusing its area in the next capture.
    last_area: Option<Frame>,
    pins: Vec<Pin>,
    /// Whether the pins are out of sight (Hide Pins), still open.
    pins_hidden: bool,
    closed: Option<PinSeed>,
    clipboard: Option<Clipboard>,
    /// The message on screen, if any.
    hud: Option<Hud>,
    /// A background result that arrived while a capture was open, shown when it
    /// closes unless something newer replaces it.
    held: Option<Notice>,
    /// A message the HUD couldn't show, in the menu bar icon's tooltip until then.
    tooltip_until: Option<Instant>,
    /// When Quit gives up waiting for the background jobs, once chosen.
    quit_by: Option<Instant>,
    /// A capture waiting for the tray menu to close, and when to start it.
    capture_at: Option<(Instant, Action)>,
    /// The background jobs in flight, while there are any.
    busy: Option<Busy>,
    /// Whether a pin has opened since launch: only the first one explains how to use pins.
    pinned: bool,
}

impl App {
    fn new(proxy: EventLoopProxy<UserEvent>) -> Self {
        Self {
            proxy,
            tray: None,
            menu_items: Vec::new(),
            hotkeys: None,
            shortcuts: Vec::new(),
            taken: Vec::new(),
            overlay: None,
            onboarding: None,
            captured: onboarding::captured_before(),
            last_area: None,
            pins: Vec::new(),
            pins_hidden: false,
            closed: None,
            clipboard: None,
            hud: None,
            held: None,
            tooltip_until: None,
            quit_by: None,
            capture_at: None,
            busy: None,
            pinned: false,
        }
    }

    /// Starts the menu bar icon and the global shortcuts. If either can't start,
    /// says so and opens setup at Shortcuts, and returns true.
    fn start(&mut self, event_loop: &ActiveEventLoop) -> bool {
        self.tray = TrayIconBuilder::new()
            .with_icon_templated(tray_icon())
            .with_tooltip(TOOLTIP)
            .build()
            .inspect_err(|e| eprintln!("tray icon unavailable: {e}"))
            .ok();
        self.hotkeys = GlobalHotKeyManager::new()
            .inspect_err(|e| eprintln!("global shortcuts unavailable: {e}"))
            .ok();
        self.load_shortcuts();
        let message = match (self.tray.is_some(), self.hotkeys.is_some()) {
            (true, true) => return false,
            (false, true) => "Menu bar icon unavailable",
            (true, false) => "Shortcuts unavailable",
            (false, false) => "Menu bar icon and shortcuts unavailable",
        };
        self.notify(event_loop, Notice::problem(message));
        self.open_onboarding(event_loop, Some(Step::Shortcuts));
        true
    }

    /// (Re)registers the configured shortcuts and rebuilds the tray menu to show
    /// them. Returns what went wrong, in a few words each.
    fn load_shortcuts(&mut self) -> Vec<String> {
        let (config, unreadable) = config::load();
        let (wanted, shortcut_problems) = shortcuts(&config);
        // The config file's own problem leads: it explains the ones after it.
        let mut problems: Vec<String> = unreadable.into_iter().collect();
        problems.extend(shortcut_problems);
        let registered: Vec<HotKey> = self.shortcuts.drain(..).map(|(_, h)| h).collect();
        self.taken.clear();
        if let Some(manager) = &self.hotkeys {
            // Unregister everything first so swapping two shortcuts doesn't collide.
            let _ = manager.unregister_all(&registered);
            for (action, hotkey) in wanted {
                match manager.register(hotkey) {
                    Ok(()) => self.shortcuts.push((action, hotkey)),
                    Err(e) => {
                        eprintln!("could not register the {} shortcut: {e}", action.label());
                        self.taken.push((action, hotkey));
                    }
                }
            }
        }

        problems.extend(
            self.taken
                .iter()
                .map(|(action, _)| format!("{} shortcut in use", action.label())),
        );

        let menu = Menu::new();
        self.menu_items.clear();
        for action in Action::ALL {
            // Last in the settings group, above Quit.
            if action == Action::Quit {
                let item =
                    CheckMenuItem::with_id(LOGIN_ITEM_ID, "Launch at Login", true, false, None);
                let _ = menu.append(&item);
                LOGIN_ITEM.set(Some(item));
                sync_login_item();
            }
            if action.starts_group() {
                let _ = menu.append(&PredefinedMenuItem::separator());
            }
            let accelerator = self
                .shortcuts
                .iter()
                .find(|&&(a, _)| a == action)
                .map(|&(_, h)| Accelerator::new(h.mods, h.key));
            let item = MenuItem::with_id(action.id(), self.menu_label(action), true, accelerator);
            let _ = menu.append(&item);
            self.menu_items.push((action, item));
        }
        if let Some(tray) = &self.tray {
            tray.set_menu(Some(Box::new(menu)));
        }
        self.sync_menu();
        self.refresh_onboarding();
        problems
    }

    /// What the tray shows for `action`, noting open pins that Quit would close
    /// and a shortcut another app holds.
    fn menu_label(&self, action: Action) -> String {
        let open = self.pins.len();
        let label = match action {
            Action::Quit if open > 0 => {
                format!("{} (closes {open} {})", action.label(), pin_noun(open))
            }
            _ => action.menu_text(self.pins_hidden).to_owned(),
        };
        if self.taken.iter().any(|&(a, _)| a == action) {
            format!("{label} (shortcut in use)")
        } else {
            label
        }
    }

    /// Greys out the tray entries that have nothing to act on, and words Hide/Show Pins and Quit.
    fn sync_menu(&self) {
        for (action, item) in &self.menu_items {
            match action {
                Action::RestorePin => item.set_enabled(self.closed.is_some()),
                Action::TogglePins => {
                    item.set_enabled(!self.pins.is_empty());
                    item.set_text(self.menu_label(*action));
                }
                Action::CloseAllPins => item.set_enabled(!self.pins.is_empty()),
                Action::Quit => item.set_text(self.menu_label(*action)),
                _ => {}
            }
        }
    }

    /// Hides every pin window or shows them again. They stay open, so nothing is held that wasn't.
    /// Showing them brings back any pin that is no longer on a screen, which hiding
    /// can't be blamed for but is when the user would find out.
    fn set_pins_hidden(&mut self, hidden: bool) {
        if self.pins_hidden && !hidden {
            let areas = platform::free_frames();
            let home = platform::monitor_at(platform::cursor_position());
            if let Some(home) = home.as_ref().and_then(platform::free_frame) {
                for pin in &mut self.pins {
                    pin.recover(&areas, home);
                }
            }
        }
        self.pins_hidden = hidden;
        for pin in &self.pins {
            pin.window.set_visible(!hidden);
        }
    }

    /// Shows `notice` in the HUD, replacing any message still up. If the HUD
    /// can't open, the menu bar icon's tooltip carries the message instead.
    fn notify(&mut self, event_loop: &ActiveEventLoop, notice: Notice) {
        // Newer than a result held for the capture, unless that capture is still
        // open or the held result is a problem this one doesn't supersede.
        if self.overlay.is_none() && self.held.as_ref().is_none_or(|h| supersedes(&notice, h)) {
            self.held = None;
        }
        self.hud = None;
        match Hud::open(
            event_loop,
            &notice,
            Place::Screen(platform::cursor_position()),
        ) {
            Ok(hud) => self.hud = Some(hud),
            Err(e) => {
                eprintln!("could not show a message: {e}");
                if let Some(tray) = &self.tray {
                    let _ = tray.set_tooltip(Some(&notice.message));
                    let lifetime = hud::lifetime(&notice.message, notice.kind);
                    self.tooltip_until = Some(Instant::now() + lifetime);
                }
            }
        }
    }

    /// Quits once the background jobs in flight (a save, text recognition) have
    /// finished, so nothing is lost or left as a `.part` file, but not for more
    /// than `QUIT_WAIT`. Choosing Quit again doesn't wait.
    fn quit(&mut self, event_loop: &ActiveEventLoop) {
        match &mut self.busy {
            Some(busy) if self.quit_by.is_none() => {
                busy.notice = Notice::busy("Finishing…");
                busy.due = Some(Instant::now() + BUSY_DELAY);
                self.quit_by = Some(Instant::now() + QUIT_WAIT);
            }
            _ => event_loop.exit(),
        }
    }

    /// What runs `action`: its shortcut, else its menu item.
    fn keys(&self, action: Action) -> String {
        match self.shortcuts.iter().find(|&&(a, _)| a == action) {
            Some(&(_, hotkey)) => config::symbols(hotkey),
            None => format!("{} in the menu bar", action.menu_text(self.pins_hidden)),
        }
    }

    /// Opens the config file for editing, or says why it couldn't.
    fn edit_shortcuts(&mut self, event_loop: &ActiveEventLoop) {
        if let Err(e) = open_config() {
            eprintln!("could not open {}: {e}", config::path().display());
            self.notify(event_loop, Notice::problem("Couldn't open config.toml"));
        }
    }

    /// What setup shows: the permission, each shortcut and whether it works.
    fn status(&self) -> onboarding::Status {
        let registered = |action| self.shortcuts.iter().find(|&&(a, _)| a == action);
        let shortcuts = Action::ALL
            .into_iter()
            .filter_map(|action| {
                let (hotkey, ok) = registered(action).map(|&(_, h)| (h, true)).or_else(|| {
                    let taken = self.taken.iter().find(|&&(a, _)| a == action);
                    taken.map(|&(_, h)| (h, false))
                })?;
                Some(onboarding::Shortcut {
                    label: action.label(),
                    keys: config::symbols(hotkey),
                    ok,
                })
            })
            .collect();
        onboarding::Status {
            screen_recording: platform::screen_recording_allowed(),
            shortcuts,
            capture: [Action::Capture, Action::CaptureScreen]
                .into_iter()
                .find_map(registered)
                .map(|&(action, h)| onboarding::CaptureKeys {
                    keys: config::symbols(h),
                    whole_screen: action == Action::CaptureScreen,
                }),
            captured: self.captured,
        }
    }

    fn refresh_onboarding(&mut self) {
        if self.onboarding.is_some() {
            let status = self.status();
            if let Some(onboarding) = &mut self.onboarding {
                onboarding.set_status(status);
            }
        }
    }

    /// Shows setup, at `step` or wherever it last stopped.
    fn open_onboarding(&mut self, event_loop: &ActiveEventLoop, step: Option<Step>) {
        if let Some(onboarding) = &mut self.onboarding {
            onboarding.show(step);
            return;
        }
        let step = step
            .or_else(|| onboarding::resume(platform::screen_recording_allowed()))
            .unwrap_or(Step::Welcome);
        match Onboarding::open(event_loop, step, self.status()) {
            Ok(onboarding) => self.onboarding = Some(onboarding),
            Err(e) => eprintln!("could not open setup: {e}"),
        }
    }

    fn on_onboarding(&mut self, event_loop: &ActiveEventLoop, choice: Choice) {
        match choice {
            Choice::OpenSettings => {
                if let Err(e) = platform::open_screen_recording_settings() {
                    eprintln!("could not open System Settings: {e}");
                    let message = "Couldn't open System Settings · open it from the Apple menu";
                    self.notify(event_loop, Notice::problem(message));
                }
            }
            // Quit only once the new copy is on its way: otherwise nothing would be left running.
            Choice::Restart => match relaunch() {
                Ok(()) => event_loop.exit(),
                Err(e) => {
                    eprintln!("could not restart: {e}");
                    let message = "Couldn't restart · reopen Pinch from Applications";
                    self.notify(event_loop, Notice::problem(message));
                }
            },
            // ⌃1 → ⌥1: the same key, with Option in place of Control. A taken
            // shortcut without ⌃ has nothing to swap; Edit Shortcuts is its way out.
            Choice::UseAlternatives => {
                let control = |&&(_, h): &&(Action, HotKey)| h.mods.contains(Modifiers::CONTROL);
                let mut write_failed = false;
                for &(action, hotkey) in self.taken.iter().filter(control) {
                    let mods = hotkey.mods.difference(Modifiers::CONTROL) | Modifiers::ALT;
                    let alternative = HotKey::new(Some(mods), hotkey.key);
                    if let Err(e) =
                        config::set_shortcut(action.id(), alternative, &config_template())
                    {
                        eprintln!("could not update {}: {e}", config::path().display());
                        write_failed = true;
                    }
                }
                self.load_shortcuts();
                // The ⌥ keys may be held too: say so instead of repeating the same offer.
                let still: Vec<String> = self
                    .taken
                    .iter()
                    .map(|&(_, hotkey)| config::symbols(hotkey))
                    .collect();
                if write_failed {
                    // Nothing changed, so the keys that are still taken aren't ⌥ ones.
                    let message = Notice::problem("Couldn't write config.toml");
                    self.notify(event_loop, message);
                } else if !still.is_empty() {
                    let verb = if still.len() == 1 { "is" } else { "are" };
                    let message = format!("{} {verb} in use too", still.join(", "));
                    self.notify(event_loop, Notice::problem(message));
                }
            }
            Choice::EditShortcuts => self.edit_shortcuts(event_loop),
            // Back from System Settings or the config file: re-check both.
            Choice::Refresh => {
                self.load_shortcuts();
            }
            Choice::Finish => {
                onboarding::finish();
                self.onboarding = None;
            }
            Choice::Close => self.onboarding = None,
        }
    }

    fn run(&mut self, event_loop: &ActiveEventLoop, action: Action) {
        // Global shortcuts reach us while capturing too. Anything that opens a
        // window would take focus and cancel the capture, so only these act.
        let while_capturing = matches!(
            action,
            Action::Capture | Action::CaptureScreen | Action::PinClipboard
        );
        if self.overlay.is_some() && !while_capturing {
            let message = "Finish or cancel the capture first";
            self.notify(event_loop, Notice::problem(message));
            return;
        }
        match action {
            // While capturing, the shortcut that opened the capture steps back, like Esc.
            Action::Capture | Action::CaptureScreen => match &mut self.overlay {
                Some(overlay) => {
                    let outcome = overlay.step_back();
                    self.finish_capture(event_loop, outcome);
                }
                None => {
                    self.capture(event_loop);
                    if action == Action::CaptureScreen
                        && let Some(overlay) = &mut self.overlay
                    {
                        overlay.select_screen();
                    }
                }
            },
            // ⌃2 is global, so while capturing it reaches us here rather than as a key press.
            Action::PinClipboard => match &mut self.overlay {
                Some(overlay) => {
                    let outcome = overlay.pin();
                    self.finish_capture(event_loop, outcome);
                }
                None => self.pin_clipboard(event_loop),
            },
            Action::RestorePin => {
                let notice = match self.closed.take() {
                    Some(seed) => self
                        .try_open_pin(event_loop, fit_to_screen(seed))
                        .unwrap_or_else(|seed| {
                            // Keep it, so the next try has something to restore.
                            self.closed = Some(seed);
                            Notice::problem("Couldn't restore the pin")
                        }),
                    None => Notice::problem("No closed pin to restore"),
                };
                self.notify(event_loop, notice);
            }
            Action::TogglePins => {
                if self.pins.is_empty() {
                    self.notify(event_loop, Notice::problem("No pins to hide"));
                    return;
                }
                self.set_pins_hidden(!self.pins_hidden);
                self.sync_menu();
                if self.pins_hidden {
                    let message = format!(
                        "Pins hidden · {} brings them back",
                        self.keys(Action::TogglePins)
                    );
                    self.notify(event_loop, Notice::plain(message));
                }
            }
            // Locked pins stay: locking is the user's way of saying "keep this".
            Action::CloseAllPins => {
                let locked = self.pins.iter().filter(|p| p.locked).count();
                let closing = self.pins.len() - locked;
                // The last pin closed is the one Restore brings back.
                let Some(last) = self.pins.iter().rfind(|p| !p.locked).map(Pin::seed) else {
                    let notice = match locked {
                        0 => Notice::problem("No pins to close"),
                        n => {
                            let it = if n == 1 { "it" } else { "them" };
                            let message =
                                format!("{n} locked {} kept · unlock {it} to close", pin_noun(n));
                            Notice::problem(message)
                        }
                    };
                    self.notify(event_loop, notice);
                    return;
                };
                self.closed = Some(last);
                self.pins.retain(|p| p.locked);
                self.set_pins_hidden(false);
                self.sync_menu();
                let message = if locked > 0 {
                    format!(
                        "Closed {closing} {} · {locked} locked {} kept",
                        pin_noun(closing),
                        pin_noun(locked)
                    )
                } else {
                    let brings = if closing == 1 {
                        "it back"
                    } else {
                        "back the last"
                    };
                    format!(
                        "Closed {closing} {} · {} brings {brings}",
                        pin_noun(closing),
                        self.keys(Action::RestorePin)
                    )
                };
                self.notify(event_loop, Notice::plain(message));
            }
            Action::SetUp => self.open_onboarding(event_loop, None),
            Action::EditShortcuts => self.edit_shortcuts(event_loop),
            Action::ReloadShortcuts => {
                let problems = self.load_shortcuts();
                let notice = if problems.is_empty() {
                    Notice::success("Shortcuts reloaded")
                } else {
                    Notice::problem(format!("Shortcuts: {}", problems.join(", ")))
                };
                self.notify(event_loop, notice);
            }
            Action::Quit => self.quit(event_loop),
        }
    }

    fn capture(&mut self, event_loop: &ActiveEventLoop) {
        if self.overlay.is_some() {
            return;
        }
        // The app exits when the jobs finish, which would take the overlay with it.
        if self.quit_by.is_some() {
            self.notify(event_loop, Notice::problem("Quitting · finishing a save"));
            return;
        }
        // Without the permission the capture would only show the wallpaper.
        if !platform::screen_recording_allowed() {
            self.open_onboarding(event_loop, Some(Step::ScreenRecording));
            return;
        }
        // Close any message first so it isn't frozen into the snapshot.
        self.hud = None;
        if let Some(busy) = &mut self.busy {
            busy.due = None;
        }
        let started = Instant::now();
        let Snapshot { shots, failed } = capture::snapshot();
        if shots.is_empty() {
            // The permission is on (checked above), so don't blame it.
            self.notify(
                event_loop,
                Notice::problem("Capture failed: no screen could be read"),
            );
            return;
        }
        // Pins first, the latest (topmost) first, so one can be hover-snapped; Pinch's
        // other windows aren't in `window_frames`.
        let pins = self
            .pins
            .iter()
            .rev()
            .filter(|_| !self.pins_hidden)
            .filter_map(Pin::frame);
        let frames: Vec<Frame> = pins.chain(capture::window_frames()).collect();
        let cursor = platform::cursor_position();
        match Overlay::open(event_loop, shots, &frames, cursor, self.last_area) {
            Ok(overlay) => {
                self.overlay = Some(overlay);
                if failed > 0 {
                    let (noun, verb) = if failed == 1 {
                        ("screen", "wasn't")
                    } else {
                        ("screens", "weren't")
                    };
                    let message = format!("{failed} {noun} {verb} captured and stays uncovered");
                    self.notify(event_loop, Notice::problem(message));
                }
            }
            Err(e) => {
                eprintln!("capture failed: {e}");
                self.notify(event_loop, Notice::problem(format!("Capture failed: {e}")));
            }
        }
        if cfg!(debug_assertions) {
            eprintln!("capture ready in {:?}", started.elapsed());
        }
    }

    fn finish_capture(&mut self, event_loop: &ActiveEventLoop, outcome: Outcome) {
        let export = match outcome {
            Outcome::Continue => return,
            Outcome::Cancel => None,
            // Closed for a reason the user should hear: cancel, then say why.
            Outcome::Closed(reason) => {
                self.finish_capture(event_loop, Outcome::Cancel);
                self.notify(event_loop, Notice::problem(reason));
                return;
            }
            Outcome::Done(export) => Some(export),
        };
        // Close the overlay first so a new pin isn't created underneath it.
        if let Some(area) = self
            .overlay
            .take()
            .and_then(|o| o.area())
            .filter(|_| export.is_some())
        {
            self.last_area = Some(area);
        }
        platform::trim_heap();
        let Some(export) = export else { return };
        // `None` for the exports that run in the background and report on their own.
        let notice = match export {
            Export::Copy(image) => Some(copy_image(&mut self.clipboard, &image)),
            Export::Save(image) => {
                self.save_image(image);
                None
            }
            Export::CopyColor { text, color } => {
                let message = format!("Copied {text}");
                let mut notice = copy_text(&mut self.clipboard, text, message);
                if notice.kind == Kind::Success {
                    notice.kind = Kind::Swatch(color);
                }
                Some(notice)
            }
            Export::RecogniseText(image) => {
                self.recognise_text(image);
                None
            }
            Export::Pin { image, at, scale } => {
                Some(self.open_pin(event_loop, PinSeed::new(image, at, scale)))
            }
            // The card opens at the cursor, which may be near the screen's edge.
            Export::PinColor { color, at, scale } => {
                let image = gfx::swatch_card(color, scale, platform::dark_mode());
                let seed = fit_to_screen(PinSeed::new(image, at, scale));
                Some(self.open_pin(event_loop, seed))
            }
        };
        // Setup's "First capture done" waits for an export that worked (a background
        // one counts as soon as it starts: it can't be known yet).
        if !self.captured && notice.as_ref().is_none_or(|n| n.kind != Kind::Problem) {
            self.captured = true;
            onboarding::record_capture();
            self.refresh_onboarding();
            // The overlay has closed and the user is in another app: bring the tick forward.
            if let Some(onboarding) = &mut self.onboarding {
                onboarding.show(None);
            }
        }
        if let Some(notice) = notice {
            self.notify(event_loop, notice);
        }
    }

    /// Runs `work` on a worker thread and shows the notice it returns, sent back
    /// through the proxy. Slow work (recognition, encoding a big PNG) must not
    /// hold up the event loop. `busy` shows if the work takes longer than
    /// `BUSY_DELAY`, and stays while any job is running; if one panics its notice
    /// is `failed`, so the busy message never outlives the jobs.
    fn in_background(
        &mut self,
        busy: Notice,
        failed: &'static str,
        work: impl FnOnce() -> Notice + Send + 'static,
    ) {
        let jobs = self.busy.as_ref().map_or(0, |b| b.jobs);
        self.busy = Some(Busy {
            jobs: jobs + 1,
            notice: busy,
            due: Some(Instant::now() + BUSY_DELAY),
        });
        let proxy = self.proxy.clone();
        std::thread::spawn(move || {
            let notice = guarded(work, failed);
            // `work` has dropped whatever it owned (an image) by now.
            platform::trim_heap();
            let _ = proxy.send_event(UserEvent::Notify(notice));
        });
    }

    /// Reads the text in `image` and copies it. Recognition takes up to a second.
    fn recognise_text(&mut self, image: RgbaImage) {
        self.in_background(
            Notice::reading(),
            "Couldn't read text",
            move || match ocr::recognise(&image) {
                Some(text) => {
                    let message = text_summary(&text);
                    copy_text(&mut None, text, message)
                }
                None => {
                    eprintln!("no text found");
                    Notice::problem(hud::NO_TEXT_FOUND)
                }
            },
        );
    }

    /// Saves `image` to the Desktop.
    fn save_image(&mut self, image: RgbaImage) {
        self.in_background(Notice::busy("Saving…"), "Couldn't save", move || {
            save(&image)
        });
    }

    fn pin_clipboard(&mut self, event_loop: &ActiveEventLoop) {
        let (x, y) = platform::cursor_position().unwrap_or((100.0, 100.0));
        let scale = capture::scale_at((x, y));
        let Some(clipboard) = clipboard(&mut self.clipboard) else {
            self.notify(event_loop, Notice::problem("Clipboard unavailable"));
            return;
        };
        // An image that can't be read counts as no image, so its text still pins.
        let image = clipboard
            .get_image()
            .ok()
            .and_then(|img| {
                RgbaImage::from_raw(img.width as u32, img.height as u32, img.bytes.into_owned())
            })
            .or_else(|| {
                clipboard
                    .get_text()
                    .ok()
                    .filter(|t| !t.trim().is_empty())
                    .map(|text| match gfx::parse_hex(&text) {
                        Some(color) => gfx::swatch_card(color, scale, platform::dark_mode()),
                        None => gfx::text_card(&text, scale, platform::dark_mode()),
                    })
            });
        let notice = match image {
            Some(image) => {
                let seed = PinSeed::new(image, LogicalPosition::new(x, y), scale);
                self.open_pin(event_loop, fit_to_screen(seed))
            }
            None => Notice::problem("Clipboard has no image, text or colour"),
        };
        self.notify(event_loop, notice);
    }

    /// Opens a new pin and says so, or says it couldn't.
    fn open_pin(&mut self, event_loop: &ActiveEventLoop, seed: PinSeed) -> Notice {
        self.try_open_pin(event_loop, seed)
            .unwrap_or_else(|_| Notice::problem("Couldn't pin"))
    }

    /// Opens `seed` as a pin, showing the others if they were hidden. If its
    /// window can't open the seed comes back, for a restore to keep.
    fn try_open_pin(
        &mut self,
        event_loop: &ActiveEventLoop,
        seed: PinSeed,
    ) -> Result<Notice, PinSeed> {
        let pin = Pin::open(event_loop, seed).map_err(|(e, seed)| {
            eprintln!("could not pin: {e}");
            seed
        })?;
        if self.pins_hidden {
            self.set_pins_hidden(false);
        }
        self.pins.push(pin);
        self.sync_menu();
        let first = !std::mem::replace(&mut self.pinned, true);
        Ok(Notice::success(if first {
            hud::FIRST_PIN
        } else {
            "Pinned"
        }))
    }

    fn pin_command(&mut self, event_loop: &ActiveEventLoop, index: usize, command: Command) {
        let pin = &mut self.pins[index];
        let notice = match command {
            Command::Copy => Some(copy_image(&mut self.clipboard, pin.image())),
            Command::CopyText => {
                let image = pin.image().clone();
                self.recognise_text(image);
                None
            }
            Command::Save => {
                let image = pin.image().clone();
                self.save_image(image);
                None
            }
            Command::Rotate => {
                pin.rotate();
                None
            }
            Command::ToggleLock => {
                pin.toggle_lock();
                pin.float_readout(event_loop);
                None
            }
            Command::ActualSize => {
                pin.actual_size();
                pin.float_readout(event_loop);
                None
            }
            Command::Close => {
                self.closed = Some(self.pins.remove(index).seed());
                self.sync_menu();
                let message = format!(
                    "Pin closed · {} brings it back",
                    self.keys(Action::RestorePin)
                );
                Some(Notice::plain(message))
            }
            Command::Menu => {
                let menu = Menu::new();
                let pin_id = u64::from(pin.id());
                for (i, command) in Command::MENU.into_iter().enumerate() {
                    if command == Command::Close {
                        let _ = menu.append(&PredefinedMenuItem::separator());
                    }
                    let _ = menu.append(&MenuItem::with_id(
                        format!("pin:{pin_id}:{i}"),
                        command.label(pin.locked, pin.dimmed()),
                        true,
                        command.accelerator(pin.locked),
                    ));
                }
                let _ = menu.append(&PredefinedMenuItem::separator());
                let _ = menu.append(&MenuItem::new(pin::MENU_HINT, false, None));
                platform::show_menu(&pin.window, &menu);
                None
            }
        };
        if let Some(notice) = notice {
            self.notify(event_loop, notice);
        }
    }

    /// Adds Pinch to the login items or takes it off, from whatever the system says now.
    fn toggle_launch_at_login(&mut self, event_loop: &ActiveEventLoop) {
        let on = platform::launches_at_login() != Some(true);
        let notice = match platform::set_launch_at_login(on) {
            Ok(()) if on => Notice::success("Pinch opens at login"),
            Ok(()) => Notice::success("Pinch no longer opens at login"),
            Err(e) => Notice::problem(format!("Launch at Login: {e}")),
        };
        // The checkbox ticked itself on click; put it back to the truth.
        sync_login_item();
        self.notify(event_loop, notice);
    }

    fn on_menu(&mut self, event_loop: &ActiveEventLoop, id: &MenuId) {
        let id = id.as_ref();
        if let Some((pin, command)) = id
            .strip_prefix("pin:")
            .and_then(|rest| rest.split_once(':'))
        {
            let index = pin
                .parse::<u64>()
                .ok()
                .and_then(|pin| self.pins.iter().position(|p| u64::from(p.id()) == pin));
            let command = command
                .parse::<usize>()
                .ok()
                .and_then(|i| Command::MENU.get(i).copied());
            if let (Some(index), Some(command)) = (index, command) {
                self.pin_command(event_loop, index, command);
            }
        } else if id == LOGIN_ITEM_ID {
            self.toggle_launch_at_login(event_loop);
        } else if let Some(action) = Action::from_id(id) {
            if matches!(action, Action::Capture | Action::CaptureScreen) {
                self.capture_at = Some((Instant::now() + MENU_CLOSE, action));
            } else {
                self.run(event_loop, action);
            }
        }
    }
}

impl ApplicationHandler<UserEvent> for App {
    fn new_events(&mut self, event_loop: &ActiveEventLoop, cause: StartCause) {
        if cause != StartCause::Init {
            return;
        }
        // A failed start has already opened setup at Shortcuts, which it needs more than any other step.
        if !self.start(event_loop)
            && let Some(step) = onboarding::resume(platform::screen_recording_allowed())
        {
            self.open_onboarding(event_loop, Some(step));
        }
        // `pinch --capture`, `pinch --pin-clipboard`, ...: run actions at launch.
        let requested = std::env::args()
            .skip(1)
            .filter_map(|arg| Action::from_id(arg.strip_prefix("--")?));
        for action in requested.collect::<Vec<_>>() {
            self.run(event_loop, action);
        }
    }

    fn resumed(&mut self, _: &ActiveEventLoop) {}

    fn user_event(&mut self, event_loop: &ActiveEventLoop, event: UserEvent) {
        match event {
            UserEvent::HotKey(e) if e.state == HotKeyState::Pressed => {
                if let Some(&(action, _)) = self.shortcuts.iter().find(|(_, h)| h.id() == e.id) {
                    self.run(event_loop, action);
                }
            }
            UserEvent::HotKey(_) => {}
            UserEvent::Menu(e) => self.on_menu(event_loop, &e.id),
            UserEvent::Notify(notice) => {
                let capturing = self.overlay.is_some();
                // The last result ends the busy message. Until then it returns once
                // this result has been up for its time, unless a capture is open.
                self.busy = self.busy.take().and_then(|busy| {
                    let jobs = busy.jobs.checked_sub(1).filter(|&jobs| jobs > 0)?;
                    let due = Instant::now() + hud::lifetime(&notice.message, notice.kind);
                    Some(Busy {
                        jobs,
                        due: (!capturing).then_some(due),
                        ..busy
                    })
                });
                if self.quit_by.is_some() && self.busy.is_none() {
                    event_loop.exit();
                } else if capturing {
                    // It would sit on the capture's own hints; the newest waits.
                    if self.held.as_ref().is_none_or(|h| supersedes(&notice, h)) {
                        self.held = Some(notice);
                    }
                } else {
                    self.notify(event_loop, notice);
                }
            }
        }
    }

    /// Runs the app's timers (a delayed capture, the HUD, pin chips) and sleeps
    /// until the next one is due; with none pending the loop just waits.
    fn about_to_wait(&mut self, event_loop: &ActiveEventLoop) {
        // Clicking away or switching Spaces leaves the overlay unreachable: cancel like Esc.
        if let Some(overlay) = self.overlay.as_ref().filter(|o| !o.is_focused()) {
            let dropped_markup = overlay.has_markup();
            self.finish_capture(event_loop, Outcome::Cancel);
            if dropped_markup {
                let message = "Capture closed: another app took focus";
                self.notify(event_loop, Notice::problem(message));
            }
        }
        let now = Instant::now();
        if self.quit_by.is_some_and(|at| at <= now) {
            event_loop.exit();
            return;
        }
        if let Some((_, action)) = self.capture_at.filter(|&(at, _)| at <= now) {
            self.capture_at = None;
            self.run(event_loop, action);
        }
        if let Some(busy) = self
            .busy
            .as_mut()
            .filter(|b| b.due.is_some_and(|at| at <= now))
        {
            busy.due = None;
            let notice = busy.notice.clone();
            self.notify(event_loop, notice);
        }
        if self.hud.as_ref().is_some_and(|hud| hud.until() <= now) {
            self.hud = None;
        }
        // The capture closed without a message of its own: show what it held back,
        // once any message that kept a held problem waiting has gone.
        if self.overlay.is_none()
            && self.hud.is_none()
            && let Some(notice) = self.held.take()
        {
            self.notify(event_loop, notice);
        }
        if self.tooltip_until.is_some_and(|at| at <= now) {
            self.tooltip_until = None;
            if let Some(tray) = &self.tray {
                let _ = tray.set_tooltip(Some(TOOLTIP));
            }
        }
        for pin in &mut self.pins {
            pin.expire_readout(now);
        }
        let next = [
            self.capture_at.map(|(at, _)| at),
            self.busy.as_ref().and_then(|b| b.due),
            self.hud.as_ref().map(Hud::until),
            self.tooltip_until,
            self.quit_by,
        ]
        .into_iter()
        .chain(self.pins.iter().map(Pin::readout_until))
        .flatten()
        .min();
        event_loop.set_control_flow(next.map_or(ControlFlow::Wait, ControlFlow::WaitUntil));
    }

    fn window_event(&mut self, event_loop: &ActiveEventLoop, id: WindowId, event: WindowEvent) {
        if let Some(overlay) = self.overlay.as_mut().filter(|o| o.owns(id)) {
            let outcome = overlay.handle(id, event);
            self.finish_capture(event_loop, outcome);
        } else if let Some(onboarding) = self.onboarding.as_mut().filter(|o| o.id() == id) {
            if let Some(choice) = onboarding.handle(event) {
                self.on_onboarding(event_loop, choice);
            }
        } else if let Some(index) = self.pins.iter().position(|p| p.id() == id) {
            let command = self.pins[index].handle(event);
            self.pins[index].float_readout(event_loop);
            if let Some(command) = command {
                self.pin_command(event_loop, index, command);
            }
        }
    }
}

/// What `work` returns, or `failed` as a problem if it panics. Vision and the PNG
/// encoder can panic, and the user must still hear that the job ended.
fn guarded(work: impl FnOnce() -> Notice, failed: &'static str) -> Notice {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(work))
        .unwrap_or_else(|_| Notice::problem(failed))
}

fn clipboard(slot: &mut Option<Clipboard>) -> Option<&mut Clipboard> {
    if slot.is_none() {
        *slot = Clipboard::new()
            .inspect_err(|e| eprintln!("clipboard unavailable: {e}"))
            .ok();
    }
    slot.as_mut()
}

/// Whether `newer` replaces the result `held` for a capture: a held problem is
/// only replaced by another problem, so a later success can't bury it.
fn supersedes(newer: &Notice, held: &Notice) -> bool {
    newer.kind == Kind::Problem || held.kind != Kind::Problem
}

fn copy_image(slot: &mut Option<Clipboard>, image: &RgbaImage) -> Notice {
    let Some(clipboard) = clipboard(slot) else {
        return Notice::problem("Couldn't copy");
    };
    let data = ImageData {
        width: image.width() as usize,
        height: image.height() as usize,
        bytes: Cow::Borrowed(image.as_raw()),
    };
    match clipboard.set_image(data) {
        Ok(()) => Notice::success(format!("Copied {} × {}", image.width(), image.height())),
        Err(e) => {
            eprintln!("copy failed: {e}");
            Notice::problem("Couldn't copy")
        }
    }
}

/// Puts `text` on the clipboard; `message` is what the HUD says when that works.
fn copy_text(slot: &mut Option<Clipboard>, text: String, message: String) -> Notice {
    match clipboard(slot).map(|clipboard| clipboard.set_text(text)) {
        Some(Ok(())) => Notice::success(message),
        Some(Err(e)) => {
            eprintln!("copy failed: {e}");
            Notice::problem("Couldn't copy")
        }
        None => Notice::problem("Couldn't copy"),
    }
}

/// `stem.png` in `dir`, or `stem (2).png`, `stem (3).png`… when that file exists.
fn unused_name(dir: &Path, stem: &str) -> String {
    let mut name = format!("{stem}.png");
    let mut n = 1;
    while dir.join(&name).exists() {
        n += 1;
        name = format!("{stem} ({n}).png");
    }
    name
}

/// Writes `image` to `path` as a PNG by way of a hidden temporary file beside it,
/// renamed into place once complete: quitting mid-save never leaves a truncated PNG.
fn save_png(image: &RgbaImage, path: &Path) -> image::ImageResult<()> {
    let name = path.file_name().unwrap_or_default().to_string_lossy();
    let temp = path.with_file_name(format!(".{name}.part"));
    image
        .save_with_format(&temp, image::ImageFormat::Png)
        .and_then(|()| std::fs::rename(&temp, path).map_err(image::ImageError::IoError))
        .inspect_err(|_| {
            let _ = std::fs::remove_file(&temp);
        })
}

/// Writes `image` to the Desktop as a PNG, under a name that doesn't replace anything.
/// Blocking: call it off the main thread.
fn save(image: &RgbaImage) -> Notice {
    let desktop = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_default()
        .join("Desktop");
    let stamp = chrono::Local::now().format("Pinch %Y-%m-%d at %H.%M.%S");
    let name = unused_name(&desktop, &stamp.to_string());
    let path = desktop.join(&name);
    match save_png(image, &path) {
        Ok(()) => {
            eprintln!("saved {}", path.display());
            Notice::success(format!("Saved to Desktop as {name}"))
        }
        Err(e) => {
            // The overlay is gone, so the capture goes to the clipboard rather than being lost.
            eprintln!("save failed: {e}");
            let copied = copy_image(&mut None, image).kind == Kind::Success;
            Notice::problem(save_failure(&e, copied))
        }
    }
}

/// Why a save failed, in a few words, and that the image was `copied` instead.
/// Without Desktop access macOS refuses the write, which the raw error
/// describes poorly and gives no way forward from.
fn save_failure(error: &image::ImageError, copied: bool) -> String {
    let denied = matches!(
        error,
        image::ImageError::IoError(e) if e.kind() == std::io::ErrorKind::PermissionDenied
    );
    match (copied, denied) {
        (true, true) => "Couldn't save · copied instead · allow Desktop access in Settings".into(),
        (true, false) => "Couldn't save · copied instead".into(),
        (false, true) => "Couldn't save: allow Desktop access for Pinch in System Settings".into(),
        (false, false) => format!("Couldn't save: {error}"),
    }
}

/// What the HUD says after copying recognised `text`: how it starts and how long it is,
/// e.g. `Copied “Release checklist…” · 3 lines`. The "…" says there is more.
fn text_summary(text: &str) -> String {
    const QUOTED: usize = 24;
    let lines = text.lines().count();
    let unit = if lines == 1 { "line" } else { "lines" };
    let Some(first) = text.lines().map(str::trim).find(|line| !line.is_empty()) else {
        return format!("Copied {lines} {unit} of text");
    };
    let cut = first.char_indices().nth(QUOTED).map(|(end, _)| end);
    let quote = &first[..cut.unwrap_or(first.len())];
    let more = if cut.is_some() || lines > 1 {
        "…"
    } else {
        ""
    };
    format!("Copied “{}{more}” · {lines} {unit}", quote.trim_end())
}

/// Moves `seed` inside the visible part of the screen it is on, zooming it out if it is bigger.
fn fit_to_screen(seed: PinSeed) -> PinSeed {
    let monitor = platform::monitor_at(Some((seed.at.x, seed.at.y)));
    match monitor.as_ref().and_then(platform::free_frame) {
        Some(area) => seed.fitted(area),
        None => seed,
    }
}

/// Starts a fresh copy of Pinch once this one has quit, so macOS applies a
/// newly granted Screen Recording permission.
/// Fails if there is nothing to start, so the caller keeps running.
fn relaunch() -> std::io::Result<()> {
    let exe = std::env::current_exe()?;
    // Inside Pinch.app, reopen the bundle so the permission still belongs to it.
    let bundle = exe
        .ancestors()
        .nth(3)
        .filter(|p| p.extension().is_some_and(|e| e == "app"));
    let target = bundle.unwrap_or(&exe);
    std::process::Command::new("/bin/sh")
        .arg("-c")
        // Wait for this process ($1) to exit first, so the new one can take the shortcuts.
        .arg(r#"while kill -0 "$1" 2>/dev/null; do sleep 0.1; done; if [ -d "$0" ]; then open "$0"; else exec "$0"; fi"#)
        .arg(target)
        .arg(std::process::id().to_string())
        .spawn()
        .map(drop)
}

/// Opens the config file in the default text editor, creating it first if needed.
fn open_config() -> std::io::Result<()> {
    let path = config::create_if_missing(&config_template())?;
    let status = std::process::Command::new("open")
        .arg("-t")
        .arg(&path)
        .status()?;
    status
        .success()
        .then_some(())
        .ok_or_else(|| std::io::Error::other(format!("open {status}")))
}

/// The menu bar icon: a template image, so macOS tints it for light and dark.
fn tray_icon() -> Icon {
    const SIZE: u32 = 44;
    Icon::from_rgba(icon::template(SIZE).take(), SIZE, SIZE).expect("valid icon")
}

/// Launched from Finder there is no terminal, so panics are also appended to
/// `~/Library/Logs/Pinch.log` where they can be found afterwards.
fn log_panics() {
    let default = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        default(info);
        let path = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_default()
            .join("Library/Logs/Pinch.log");
        if let Ok(mut log) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
        {
            use std::io::Write;
            let now = chrono::Local::now().format("%Y-%m-%d %H:%M:%S");
            let _ = writeln!(log, "{now} {info}");
        }
    }));
}

fn main() {
    log_panics();
    #[allow(unused_mut)]
    let mut builder = EventLoop::<UserEvent>::with_user_event();
    #[cfg(target_os = "macos")]
    {
        use winit::platform::macos::{ActivationPolicy, EventLoopBuilderExtMacOS};
        builder
            .with_activation_policy(ActivationPolicy::Accessory)
            .with_default_menu(false);
    }
    let event_loop = builder.build().expect("failed to start the event loop");

    let proxy = event_loop.create_proxy();
    GlobalHotKeyEvent::set_event_handler(Some(move |e| {
        let _ = proxy.send_event(UserEvent::HotKey(e));
    }));
    TrayIconEvent::set_event_handler(Some(|e| {
        if let TrayIconEvent::Click {
            button_state: MouseButtonState::Down,
            ..
        } = e
        {
            sync_login_item();
        }
    }));
    let proxy = event_loop.create_proxy();
    MenuEvent::set_event_handler(Some(std::sync::Arc::new(move |e| {
        let _ = proxy.send_event(UserEvent::Menu(e));
    })));

    let mut app = App::new(event_loop.create_proxy());
    event_loop.run_app(&mut app).expect("event loop failed");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_written_template_parses_back_to_the_defaults() {
        let config: Config = toml::from_str(&config_template()).unwrap();
        let defaults = shortcuts(&Config::default()).0;
        assert_eq!(shortcuts(&config).0, defaults);
        assert_eq!(defaults.len(), 4, "every default shortcut parses");
    }

    #[test]
    fn messages_say_what_was_read_and_how_to_fix_a_denied_save() {
        assert_eq!(
            text_summary("Release checklist\nShip it\nTell everyone\n"),
            "Copied “Release checklist…” · 3 lines"
        );
        assert_eq!(text_summary("  Hello  "), "Copied “Hello” · 1 line");
        assert_eq!(
            text_summary("A very long first line of a document"),
            "Copied “A very long first line o…” · 1 line"
        );

        let denied = image::ImageError::IoError(std::io::ErrorKind::PermissionDenied.into());
        assert!(save_failure(&denied, false).contains("allow Desktop access"));
        let other = image::ImageError::IoError(std::io::ErrorKind::NotFound.into());
        assert!(save_failure(&other, false).starts_with("Couldn't save: "));
    }

    #[test]
    fn a_held_problem_is_only_replaced_by_another_problem() {
        let (problem, success) = (Notice::problem("Couldn't save"), Notice::success("Copied"));
        assert!(!supersedes(&success, &problem));
        assert!(supersedes(&Notice::problem("Couldn't pin"), &problem));
        assert!(supersedes(&success, &Notice::success("Pinned")));
        assert!(supersedes(&problem, &success));
    }

    #[test]
    fn a_failed_save_says_the_capture_was_copied_and_still_fits_the_hud() {
        let denied = image::ImageError::IoError(std::io::ErrorKind::PermissionDenied.into());
        let other = image::ImageError::IoError(std::io::ErrorKind::NotFound.into());
        assert_eq!(save_failure(&other, true), "Couldn't save · copied instead");
        let hint = save_failure(&denied, true);
        assert!(hint.contains("copied instead") && hint.contains("allow Desktop access"));
        assert!(hint.chars().count() <= 70, "the HUD would cut it: {hint}");
    }

    #[test]
    fn a_panicking_job_reports_a_problem_instead_of_nothing() {
        let done = guarded(|| Notice::success("Saved"), "Couldn't save");
        assert_eq!((done.message.as_str(), done.kind), ("Saved", Kind::Success));
        let crashed = guarded(|| panic!("encoder failed"), "Couldn't save");
        assert_eq!(
            (crashed.message.as_str(), crashed.kind),
            ("Couldn't save", Kind::Problem)
        );
    }

    #[test]
    fn a_second_save_in_the_same_second_gets_a_number() {
        let dir = std::env::temp_dir().join(format!("pinch-save-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        assert_eq!(unused_name(&dir, "Pinch at 9"), "Pinch at 9.png");
        std::fs::write(dir.join("Pinch at 9.png"), b"").unwrap();
        assert_eq!(unused_name(&dir, "Pinch at 9"), "Pinch at 9 (2).png");
        std::fs::write(dir.join("Pinch at 9 (2).png"), b"").unwrap();
        assert_eq!(unused_name(&dir, "Pinch at 9"), "Pinch at 9 (3).png");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn a_save_leaves_the_finished_png_and_no_temporary_file() {
        let dir = std::env::temp_dir().join(format!("pinch-atomic-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let image = RgbaImage::new(3, 2);
        let path = dir.join("Pinch at 9.png");
        save_png(&image, &path).unwrap();
        let saved = image::open(&path).unwrap();
        assert_eq!((saved.width(), saved.height()), (3, 2));
        // A folder that can't take the file fails without leaving a stray one behind.
        assert!(save_png(&image, &dir.join("missing").join("a.png")).is_err());
        let names: Vec<_> = std::fs::read_dir(&dir).unwrap().flatten().collect();
        assert_eq!(names.len(), 1, "only the finished PNG: {names:?}");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn config_overrides_and_disables_shortcuts() {
        let config: Config =
            toml::from_str("[shortcuts]\ncapture = \"cmd+shift+2\"\npin-clipboard = \"\"").unwrap();
        let shortcuts = shortcuts(&config).0;
        let capture = shortcuts.iter().find(|(a, _)| *a == Action::Capture);
        assert_eq!(
            capture.map(|&(_, h)| h),
            HotKey::from_str("cmd+shift+2").ok()
        );
        assert!(!shortcuts.iter().any(|(a, _)| *a == Action::PinClipboard));
    }
}
