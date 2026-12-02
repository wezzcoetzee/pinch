//! User settings, read from `~/.config/pinch/config.toml` (or
//! `$XDG_CONFIG_HOME/pinch/config.toml`). Today that is only the global
//! shortcuts; anything the file leaves out keeps its default.

use std::collections::HashMap;
use std::io::ErrorKind;
use std::path::PathBuf;

use global_hotkey::hotkey::{HotKey, Modifiers};
use serde::Deserialize;

#[derive(Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Config {
    /// Action id to shortcut, e.g. `capture = "ctrl+shift+2"`.
    /// An empty string turns that action's shortcut off.
    pub shortcuts: HashMap<String, String>,
}

/// Where Pinch keeps its config and onboarding progress.
pub fn dir() -> PathBuf {
    std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".config")))
        .unwrap_or_default()
        .join("pinch")
}

pub fn path() -> PathBuf {
    dir().join("config.toml")
}

/// The config file, or the defaults when it is missing. An unreadable or
/// invalid file also gives the defaults, plus a few words on what is wrong.
pub fn load() -> (Config, Option<String>) {
    let path = path();
    let text = match std::fs::read_to_string(&path) {
        Ok(text) => text,
        Err(e) if e.kind() == ErrorKind::NotFound => return (Config::default(), None),
        Err(e) => {
            eprintln!("could not read {}: {e}", path.display());
            return (Config::default(), Some("can't read config.toml".into()));
        }
    };
    match toml::from_str(&text) {
        Ok(config) => (config, None),
        Err(e) => {
            eprintln!("ignoring {}: {e}", path.display());
            let line = e
                .span()
                .map(|span| text[..span.start].lines().count().max(1));
            let problem = match line {
                Some(line) => format!("config.toml has a mistake on line {line}"),
                None => "config.toml has a mistake".into(),
            };
            (Config::default(), Some(problem))
        }
    }
}

/// Writes `template` to the config path unless a file is already there.
pub fn create_if_missing(template: &str) -> std::io::Result<PathBuf> {
    let path = path();
    if !path.exists() {
        std::fs::create_dir_all(dir())?;
        std::fs::write(&path, template)?;
    }
    Ok(path)
}

/// Sets one shortcut in the config file, keeping the rest of it (comments
/// included) as the user wrote it.
pub fn set_shortcut(
    id: &str,
    hotkey: HotKey,
    template: &str,
) -> Result<(), Box<dyn std::error::Error>> {
    let path = create_if_missing(template)?;
    let mut doc: toml_edit::DocumentMut = std::fs::read_to_string(&path)?.parse()?;
    doc["shortcuts"][id] = toml_edit::value(hotkey.to_string());
    std::fs::write(&path, doc.to_string())?;
    Ok(())
}

/// A shortcut the way macOS menus show it, e.g. `⌃⇧1`.
pub fn symbols(hotkey: HotKey) -> String {
    let mods = [
        (Modifiers::CONTROL, "⌃"),
        (Modifiers::ALT, "⌥"),
        (Modifiers::SHIFT, "⇧"),
        (Modifiers::META, "⌘"),
    ];
    let key = hotkey.key.to_string();
    let key = key
        .strip_prefix("Digit")
        .or_else(|| key.strip_prefix("Key"))
        .unwrap_or(&key);
    mods.iter()
        .filter(|(m, _)| hotkey.mods.contains(*m))
        .map(|(_, s)| *s)
        .chain([key])
        .collect()
}

#[cfg(test)]
mod tests {
    use std::str::FromStr;

    use super::*;

    #[test]
    fn unknown_sections_are_rejected_so_typos_are_reported() {
        assert!(toml::from_str::<Config>("[shortcut]\ncapture = \"ctrl+1\"").is_err());
        let config: Config = toml::from_str("[shortcuts]\ncapture = \"ctrl+1\"").unwrap();
        assert_eq!(config.shortcuts["capture"], "ctrl+1");
    }

    #[test]
    fn shortcuts_read_like_macos_menus_and_round_trip() {
        let hotkey = HotKey::from_str("shift+ctrl+1").unwrap();
        assert_eq!(symbols(hotkey), "⌃⇧1");
        assert_eq!(symbols(HotKey::from_str("cmd+alt+KeyP").unwrap()), "⌥⌘P");
        assert_eq!(HotKey::from_str(&hotkey.to_string()).unwrap(), hotkey);
    }
}
