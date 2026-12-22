//! The agents installed on this PC and connecting them to Tsubasa (tsubasa_agent_setup.mm).
//! Connecting only adds Tsubasa's own entry to an agent's settings; everything else in them stays
//! as it was:
//!  - Claude Code: the tsubasa-browser skill (~/.claude/skills), and `tsubasa` allowed to run
//!    without a prompt each time;
//!  - Antigravity, OpenCode, Codex: an MCP server, `tsubasa mcp` (one tool).

use std::path::{Path, PathBuf};

use serde_json::{Value, json};

use crate::prefs::write_whole;

pub struct App {
    pub name: &'static str,
    pub connected: bool,
    pub detail: &'static str,
}

fn home() -> PathBuf { std::env::var_os("TSUBASA_TEST_HOME").or_else(|| std::env::var_os("USERPROFILE")).map(PathBuf::from).unwrap_or_default() }

/// The `tsubasa` command: beside this DLL (as it's installed and built), else TSUBASA_CLI.
pub fn cli() -> Option<PathBuf> { std::env::var_os("TSUBASA_CLI").map(PathBuf::from).or_else(|| crate::sys::own_folder().map(|f| f.join("tsubasa.exe"))).filter(|p| p.is_file()) }

/// Where it's put for terminals and agents: the folder Windows has on every account's PATH.
fn link() -> PathBuf {
    match std::env::var_os("TSUBASA_TEST_HOME") {
        Some(h) => PathBuf::from(h).join("WindowsApps").join("tsubasa.exe"),
        None => PathBuf::from(std::env::var_os("LOCALAPPDATA").unwrap_or_default()).join("Microsoft").join("WindowsApps").join("tsubasa.exe"),
    }
}

fn read(p: &Path) -> Option<Value> { std::fs::read(p).ok().and_then(|b| serde_json::from_slice(b.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&b)).ok()).filter(Value::is_object) }

/// A settings file to change: its JSON, a new one when there's none, and an error when what's
/// there can't be read (it's never written over).
fn to_change(p: &Path) -> Result<Value, String> {
    if !p.exists() {
        return Ok(json!({}));
    }
    read(p).ok_or(format!("{} couldn\u{2019}t be read (it may have comments): left alone.", p.display()))
}

fn write(p: &Path, v: &Value) -> Result<(), String> {
    if write_whole(p, &serde_json::to_vec_pretty(v).unwrap_or_default()) { Ok(()) } else { Err(format!("Couldn\u{2019}t write {}", p.display())) }
}

/// The object under `key`, made if it isn't there.
fn child<'a>(v: &'a mut Value, key: &str) -> &'a mut Value {
    if !v[key].is_object() {
        v[key] = json!({});
    }
    &mut v[key]
}

fn antigravity() -> Vec<PathBuf> { [".gemini/antigravity/mcp_config.json", ".gemini/antigravity-ide/mcp_config.json"].iter().map(|s| home().join(s)).filter(|p| p.is_file()).collect() }
fn opencode() -> PathBuf { home().join(".config/opencode/opencode.json") }
fn codex() -> PathBuf { home().join(".codex/config.toml") }
fn skill() -> PathBuf { home().join(".claude/skills/tsubasa-browser/SKILL.md") }

/// The command on the PATH: a hard link to the one beside Tsubasa, or a copy.
fn link_cli() -> Result<(), String> {
    let from = cli().ok_or("The tsubasa command isn\u{2019}t in this copy of Tsubasa.")?;
    let to = link();
    if let Some(d) = to.parent() {
        let _ = std::fs::create_dir_all(d);
    }
    if to.exists() {
        if std::fs::read(&to).ok() == std::fs::read(&from).ok() {
            return Ok(());
        }
        // Another program's `tsubasa.exe` is theirs: only an older one of ours is replaced.
        let ours = std::fs::read(&to).is_ok_and(|b| b.windows(20).any(|w| w == b"TSUBASA_AGENT_SOCKET"));
        if !ours {
            return Err(format!("{} belongs to another program: left alone.", to.display()));
        }
        std::fs::remove_file(&to).map_err(|_| "The tsubasa command is in use: try again in a moment.".to_string())?;
    }
    if std::fs::hard_link(&from, &to).is_ok() || std::fs::copy(&from, &to).is_ok() { Ok(()) } else { Err(format!("Couldn\u{2019}t put the command at {}", to.display())) }
}

pub fn apps() -> Vec<App> {
    const MCP: &str = "Adds Tsubasa as an MCP server: one tool, `browser`.";
    let mut out = vec![];
    if home().join(".claude").is_dir() {
        out.push(App { name: "Claude Code", connected: skill().is_file() && link().is_file(), detail: "Adds the Tsubasa skill and lets Claude Code run `tsubasa` without asking each time." });
    }
    let a = antigravity();
    if !a.is_empty() {
        out.push(App { name: "Antigravity", connected: a.iter().all(|p| read(p).is_some_and(|v| v["mcpServers"]["tsubasa"].is_object())), detail: MCP });
    }
    if opencode().is_file() {
        out.push(App { name: "OpenCode", connected: read(&opencode()).is_some_and(|v| v["mcp"]["tsubasa"].is_object()), detail: MCP });
    }
    if home().join(".codex").is_dir() {
        out.push(App { name: "Codex", connected: std::fs::read_to_string(codex()).is_ok_and(|t| t.contains("[mcp_servers.tsubasa]")), detail: MCP });
    }
    out
}

pub fn connect(name: &str) -> Result<(), String> {
    link_cli()?;
    let command = link().to_string_lossy().into_owned();
    match name {
        "Claude Code" => {
            let settings = home().join(".claude/settings.json");
            let mut v = to_change(&settings)?;
            let text = include_bytes!("../../tsubasa-cli/skill/SKILL.md");
            if !write_whole(&skill(), text) {
                return Err("The skill couldn\u{2019}t be written.".into());
            }
            let perms = child(&mut v, "permissions");
            if !perms["allow"].is_array() {
                perms["allow"] = json!([]);
            }
            let allow = perms["allow"].as_array_mut().ok_or("no list")?;
            let rule = json!("Bash(tsubasa:*)");
            if allow.contains(&rule) {
                return Ok(());
            }
            allow.push(rule);
            write(&settings, &v)
        }
        "Antigravity" => {
            for p in antigravity() {
                let mut v = to_change(&p)?;
                child(&mut v, "mcpServers")["tsubasa"] = json!({"command": command, "args": ["mcp"]});
                write(&p, &v)?;
            }
            Ok(())
        }
        "OpenCode" => {
            let mut v = to_change(&opencode())?;
            child(&mut v, "mcp")["tsubasa"] = json!({"type": "local", "command": [command, "mcp"], "enabled": true});
            write(&opencode(), &v)
        }
        "Codex" => {
            let p = codex();
            let t = if p.exists() { std::fs::read_to_string(&p).map_err(|e| e.to_string())? } else { String::new() };
            if t.contains("[mcp_servers.tsubasa]") {
                return Ok(());
            }
            let gap = if t.is_empty() || t.ends_with('\n') { "" } else { "\n" };
            // A literal string ('...'): the path's backslashes stay as they are.
            let t = format!("{t}{gap}\n[mcp_servers.tsubasa]\ncommand = '{command}'\nargs = [\"mcp\"]\n");
            if write_whole(&p, t.as_bytes()) { Ok(()) } else { Err("Couldn\u{2019}t write Codex\u{2019}s settings.".into()) }
        }
        _ => Err("unknown agent".into()),
    }
}
