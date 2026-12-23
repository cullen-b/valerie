//! The command line's help and its shorter ways to use a page (`valerie open`, `read`, `script`, `programs`). Help is worked
//! out before anything runs, so asking how a command works never does what it does.
use anyhow::{bail, Result};
use serde_json::{json, Value};

/// Each subcommand's help.
const COMMANDS: &[(&str, &str)] = &[
    ("open", "valerie open <url> [--show] [--space NAME]

Open a page in a hidden tab (not in the sidebar or history) and print its number and its controls, each with a ref for
click and type. --show opens a tab in the sidebar instead, behind the one on screen. --space picks whose logins it uses
(a space's name, or clean for none)."),
    ("read", "valerie read [url | tab] [--focus \"a question or words\"] [--max CHARS]

Print a page as Markdown: an address, a tab by its number, or the active tab. --focus prints only the parts about it."),
    ("script", "valerie script [file] [--tab N]

Run a script in which every tool is a function: const { tab } = await tools.open_tab({ url, hidden: true }). Only what it
returns is printed. Without a file (or with -) it's read from standard input."),
    ("call", ""),
    ("screenshot", "valerie screenshot [--full] [--tab N] [--width W] [file.png]

Save a picture of a tab (the active one; --full for the whole page) to file.png, or a Valerie Capture <time>.png here."),
    ("record", "valerie record <url | tab> [--script file] [--seconds N] [--width W] [--plain] [-o file.mp4]

Film a page while a script uses it, to show that a change works: an .mp4 with the address, each step in words and the
pointer. An address opens in a hidden tab, which is closed afterwards. The script is like the ones for `valerie script`,
with the tab's number in `tab` (- reads it from standard input):
  await tools.click({ tab, text: \"Dark mode\" });
  await tools.record_video({ tab, action: \"caption\", text: \"The page turns dark at once\" });
Without a script it films for --seconds (5). --plain leaves the address, words and pointer out."),
    ("project", "valerie project [folder] [--behind]

A space for a project (this folder, if you name none): named after it, with its running localhost sites and its pull
request as tabs, and localhost cookies of its own. Run it again to go back to it and open what has started since.
--behind makes it without leaving the space on screen."),
    ("programs", "valerie programs: which AI apps and scripts may use Valerie

  valerie programs                 the list, with what each may do
  valerie programs stop [name]     end what one is doing (without a name, all of them) and keep it out
  valerie programs refuse <name>   don't let it in any more

Letting a program in is up to a person: on the Agents page in Valerie."),
    ("remote", crate::remote::HELP),
    ("skills", crate::skills::HELP),
    ("connect", "valerie connect [app ...] [--list] [--undo]

Add Valerie to the AI apps on this computer (all of them, or the ones named), with a short note on how to use it.
  --list   show each app and whether it's connected; changes nothing
  --undo   take Valerie and its note out again"),
    ("mcp-config", "valerie mcp-config

Print the settings that any other MCP app needs to use Valerie. They include this computer's token."),
    ("mcp-stdio", "valerie mcp-stdio [--tools dev,browser,valerie | all]

The MCP server for apps that start one as a program; `valerie connect` sets it up."),
    ("sync-setup", "valerie sync-setup

Create a private GitHub repository for tab sync (needs the gh command)."),
    ("allow-from-sync", "valerie allow-from-sync [plugin or program]

List the plugins and AI programs that another machine sent and that wait to be allowed here, or allow one."),
    ("import-passwords", "valerie import-passwords <export.csv> [vault]

Import a password export from Chrome, Arc, Safari or 1Password."),
    ("default-config", "valerie default-config

Print every setting with its default."),
    ("effective-config", "valerie effective-config

Print every setting as it applies now."),
    ("check-config", "valerie check-config

Check the settings file and every plugin, and print what's wrong."),
    ("llm-guide", "valerie llm-guide

Print the guide that lets an AI assistant change Valerie."),
    ("strings", "valerie strings

Print Valerie's words, ready to translate into strings/<language>.yaml."),
    ("plugins", "valerie plugins [search <words> | install <name> | on <name> | off <name> | share <name>] [--extension]

The plugin marketplace: list it, search it, install from it, turn a plugin on or off, or share yours."),
    ("extensions", "valerie extensions [add <app | Chrome Web Store link | id>]

List browser extensions and what won't work in each, or add one."),
    ("check-agents", "valerie check-agents

Ask each AI app on this computer for an answer, to see which work (it uses a little of your plan)."),
    ("triage", "valerie triage

Something's wrong: your AI helps find why, even if Valerie won't open."),
    ("changes", "valerie changes [back <id>]

List every change to your settings and looks, or put them back as they were at one."),
    ("saved-settings", "valerie saved-settings [save <name> | switch <name> | delete <name>]

List your saved settings, or save, switch to or delete one."),
    ("paths", "valerie paths

Print where the settings and data are."),
];

fn asks_for_help(arg: &str) -> bool {
    arg == "--help" || arg == "-h"
}

/// What to print instead of running the command, when any part of the line asks for help.
pub fn help(args: &[String]) -> Option<String> {
    let first = args.first()?.as_str();
    let (name, rest) = if first == "help" { (args.get(1)?.as_str(), &args[2..]) } else { (first, &args[1..]) };
    if first != "help" && !args.iter().any(|a| asks_for_help(a)) {
        return None;
    }
    if name == "call" {
        return Some(match rest.iter().find(|a| !asks_for_help(a)) {
            Some(t) if !t.starts_with('-') => tool_help(t, |_| true),
            _ => format!("valerie call <tool> [json]\n\nRun one of Valerie's tools and print its answer as JSON. The tools (? = you can leave it out):\n\n{}\n\nvalerie call <tool> --help explains one.", tool_list(|_| true)),
        });
    }
    // Anything else with --help gets the overview: never the command, and never a window.
    Some(COMMANDS.iter().find(|c| c.0 == name).map_or_else(|| crate::HELP.to_string(), |c| c.1.to_string()))
}

/// Every tool on a line: its name, what it takes and its first few words.
pub fn tool_list(offered: impl Fn(&str) -> bool) -> String {
    let mut out: Vec<String> = Vec::new();
    for t in crate::mcp::tools().iter().filter(|t| t["name"].as_str().is_some_and(&offered)) {
        let must: Vec<&str> = t["inputSchema"]["required"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
        let mut takes: Vec<String> = must.iter().map(|m| m.to_string()).collect();
        let mut more: Vec<&String> = t["inputSchema"]["properties"].as_object().into_iter().flatten().map(|(k, _)| k).filter(|k| !must.contains(&k.as_str())).collect();
        let extra = more.len().saturating_sub(6);
        more.truncate(6);
        takes.extend(more.iter().map(|k| format!("{k}?")));
        if extra > 0 {
            takes.push("…".into());
        }
        let says = t["description"].as_str().unwrap_or("");
        let says = says.split(['.', ':', ';', '(']).next().unwrap_or("").trim();
        out.push(format!("{}({}) {}", t["name"].as_str().unwrap_or(""), takes.join(", "), says.chars().take(80).collect::<String>()));
    }
    out.join("\n")
}

pub fn tool_help(name: &str, offered: impl Fn(&str) -> bool) -> String {
    let tools = crate::mcp::tools();
    let Some(t) = tools.iter().find(|t| t["name"] == *name && offered(name)) else {
        return format!("There's no tool called {name}. `valerie call --help` lists them.");
    };
    let mut out = format!("valerie call {name} [json]\n\n{}\n", t["description"].as_str().unwrap_or(""));
    let must = t["inputSchema"]["required"].as_array().cloned().unwrap_or_default();
    for (k, v) in t["inputSchema"]["properties"].as_object().into_iter().flatten() {
        let kind = v["type"].as_str().unwrap_or("any");
        let need = if must.contains(&json!(k)) { ", needed" } else { "" };
        out.push_str(&format!("\n  {k} ({kind}{need})  {}", v["description"].as_str().unwrap_or("")));
    }
    out
}

/// What `valerie read` calls: a tab's number reads that tab, anything else is an address, nothing is the active tab.
fn read_call(args: &[String]) -> Result<(&'static str, Value)> {
    let (mut a, mut what) = (json!({}), None);
    let mut it = args.iter();
    while let Some(x) = it.next() {
        match x.as_str() {
            "--focus" => a["focus"] = json!(it.next().ok_or_else(|| anyhow::anyhow!("--focus needs words"))?),
            "--max" => a["max_chars"] = json!(it.next().and_then(|n| n.parse::<u64>().ok()).ok_or_else(|| anyhow::anyhow!("--max needs a number"))?),
            s if s.starts_with("--") => bail!("{}", help(&["help".into(), "read".into()]).unwrap_or_default()),
            s => what = Some(s.to_string()),
        }
    }
    Ok(match what {
        None => {
            a["format"] = json!("markdown");
            ("read_page", a)
        }
        Some(t) if t.chars().all(|c| c.is_ascii_digit()) => {
            a["tab"] = json!(t.parse::<u64>()?);
            a["format"] = json!("markdown");
            ("read_page", a)
        }
        Some(url) => {
            a["url"] = json!(url);
            ("fetch_page", a)
        }
    })
}

fn open_call(args: &[String]) -> Result<Value> {
    let usage = || anyhow::anyhow!("usage: valerie open <url> [--show] [--space NAME]");
    let mut a = json!({ "hidden": true });
    let mut it = args.iter();
    while let Some(x) = it.next() {
        match x.as_str() {
            "--show" => a["hidden"] = json!(false),
            "--space" => a["space"] = json!(it.next().ok_or_else(usage)?),
            s if s.starts_with("--") => return Err(usage()),
            s => a["url"] = json!(s),
        }
    }
    if a["url"].is_null() { Err(usage()) } else { Ok(a) }
}

/// Run a tool as an agent would over MCP: its answer in words, which are fewer than the JSON that `valerie call` prints.
fn words(port: u16, tool: &str, args: Value) -> Result<String> {
    let v = crate::mcp::ask_tool(port, tool, args)?;
    let text = v["content"].as_array().into_iter().flatten().filter_map(|c| c["text"].as_str()).collect::<Vec<_>>().join("\n");
    if v["isError"] == true { bail!("{text}") } else { Ok(text) }
}

/// Print, quietly stopping if the reader has gone (`valerie read … | head`).
fn say(text: &str) {
    use std::io::Write;
    if let Err(e) = writeln!(std::io::stdout(), "{text}") {
        std::process::exit(if e.kind() == std::io::ErrorKind::BrokenPipe { 0 } else { 1 });
    }
}

/// The subcommands that live here; None for any other.
pub fn run(args: &[String], config: &crate::config::Config) -> Option<Result<()>> {
    let port = config.mcp.port;
    let rest = args.get(1..).unwrap_or_default();
    Some(match args.first()?.as_str() {
        "open" => (|| {
            let a = open_call(rest)?;
            let opened: Value = serde_json::from_str(&words(port, "open_tab", a)?)?;
            say(&format!("tab {}", opened["tab"]));
            say(&words(port, "snapshot", json!({ "tab": opened["tab"] }))?);
            Ok(())
        })(),
        "read" => read_call(rest).and_then(|(tool, a)| words(port, tool, a)).map(|t| say(&t)),
        "script" => (|| {
            let tab = rest.iter().position(|a| a == "--tab").map(|i| rest.get(i + 1).and_then(|n| n.parse::<u64>().ok()).ok_or_else(|| anyhow::anyhow!("--tab needs a number"))).transpose()?;
            let file = rest.iter().enumerate().find(|(i, a)| *a != "--tab" && (*i == 0 || rest[i - 1] != "--tab")).map(|(_, a)| a.as_str());
            let script = match file {
                None | Some("-") => std::io::read_to_string(std::io::stdin())?,
                Some(f) => std::fs::read_to_string(f).map_err(|e| anyhow::anyhow!("{f}: {e}"))?,
            };
            let mut a = json!({ "script": script });
            if let Some(t) = tab {
                a["tab"] = json!(t);
            }
            say(&words(port, "run_script", a)?);
            Ok(())
        })(),
        "record" => record(rest, port),
        "project" => project_call(rest).and_then(|a| words(port, "run_command", json!({ "command": a }))).map(|t| say(t.trim_matches('"'))),
        "programs" => programs(rest, port),
        "remote" => crate::remote::cli(rest, port),
        "skills" => crate::skills::cli(rest),
        _ => return None,
    })
}

fn project_call(args: &[String]) -> Result<Value> {
    let usage = || anyhow::anyhow!("usage: valerie project [folder] [--behind]");
    let folders: Vec<&String> = args.iter().filter(|a| *a != "--behind").collect();
    if folders.len() > 1 || folders.iter().any(|f| f.starts_with("--")) {
        return Err(usage());
    }
    // Valerie runs elsewhere, so it needs the whole path.
    let folder = std::path::absolute(folders.first().map_or(".", |f| f.as_str()))?;
    Ok(json!({ "cmd": "open_project", "folder": folder, "show": folders.len() == args.len() }))
}

/// What `valerie record` was asked: (address or tab, script file, seconds, options for the start, where to save).
#[derive(Debug, Default, PartialEq)]
struct Record {
    page: String,
    script: Option<String>,
    seconds: u64,
    start: Value,
    save_to: Option<String>,
}

fn record_call(args: &[String]) -> Result<Record> {
    let usage = || anyhow::anyhow!("usage: valerie record <url | tab> [--script file] [--seconds N] [--width W] [--plain] [-o file.mp4]");
    let mut r = Record { seconds: 5, start: json!({ "action": "start" }), ..Default::default() };
    let mut it = args.iter();
    while let Some(x) = it.next() {
        let number = |v: Option<&String>| v.and_then(|v| v.parse::<u64>().ok()).ok_or_else(usage);
        match x.as_str() {
            "--script" => r.script = Some(it.next().ok_or_else(usage)?.clone()),
            "--seconds" => r.seconds = number(it.next())?,
            "--width" => r.start["width"] = json!(number(it.next())?),
            "--plain" => r.start["captions"] = json!(false),
            "-o" | "--output" => r.save_to = Some(it.next().ok_or_else(usage)?.clone()),
            s if s.starts_with("--") || !r.page.is_empty() => return Err(usage()),
            s => r.page = s.to_string(),
        }
    }
    if r.page.is_empty() { Err(usage()) } else { Ok(r) }
}

fn record(args: &[String], port: u16) -> Result<()> {
    let r = record_call(args)?;
    let script = match r.script.as_deref() {
        None => None,
        Some("-") => Some(std::io::read_to_string(std::io::stdin())?),
        Some(f) => Some(std::fs::read_to_string(f).map_err(|e| anyhow::anyhow!("{f}: {e}"))?),
    };
    // Valerie runs elsewhere, so a path here has to be a whole one.
    let save_to = match &r.save_to {
        Some(p) => std::path::absolute(p)?,
        None => std::env::current_dir()?,
    };
    let (tab, opened) = match r.page.parse::<u64>() {
        Ok(t) => (t, false),
        Err(_) => {
            let v: Value = serde_json::from_str(&words(port, "open_tab", json!({ "url": r.page, "hidden": true }))?)?;
            (v["tab"].as_u64().ok_or_else(|| anyhow::anyhow!("the page didn't open"))?, true)
        }
    };
    let film = || -> Result<(Result<String>, String)> {
        let mut start = r.start.clone();
        start["tab"] = json!(tab);
        words(port, "record_video", start)?;
        let did = match &script {
            Some(s) => words(port, "run_script", json!({ "script": format!("const tab = {tab};\nreturn await (async () => {{\n{s}\n}})();"), "timeout_seconds": 600 })),
            None => {
                std::thread::sleep(std::time::Duration::from_secs(r.seconds));
                Ok(String::new())
            }
        };
        Ok((did, words(port, "record_video", json!({ "tab": tab, "action": "stop", "save_to": save_to }))?))
    };
    let filmed = film();
    if opened {
        let _ = words(port, "close_tab", json!({ "tab": tab }));
    }
    let (did, made) = filmed?;
    let made: Value = serde_json::from_str(&made)?;
    if let Ok(said) = &did {
        if script.is_some() {
            eprintln!("{said}");
        }
    }
    say(made["saved"].as_str().unwrap_or_default());
    // The video of a step that failed is worth having too.
    did.map(|_| ())
}

fn programs(args: &[String], port: u16) -> Result<()> {
    let name = args.get(1..).map(|a| a.join(" ")).unwrap_or_default();
    match args.first().map(String::as_str) {
        None | Some("list") => {
            let v = crate::mcp::ask_app(port, "programs", json!({}))?;
            let list = v["programs"].as_array().cloned().unwrap_or_default();
            if list.is_empty() {
                println!("No AI app or script has used Valerie yet.");
            }
            for p in list {
                let may = match (v["paused"] == true || p["stopped"] == true, p["access"].as_str()) {
                    (true, _) => "stopped",
                    (_, Some("allow")) => "allowed",
                    (_, Some("read_only")) => "only reading",
                    (_, Some("refuse")) => "not allowed",
                    _ => "asks",
                };
                println!("{:<28} {may:<13} {}", p["name"].as_str().unwrap_or(""), if p["working"] == true { "using Valerie now" } else { "" });
            }
            for a in v["asks"].as_array().into_iter().flatten() {
                println!("{:<28} waiting for your answer in Valerie", a["name"].as_str().unwrap_or(""));
            }
            Ok(())
        }
        Some("stop") => crate::mcp::ask_app(port, "stop", json!({ "name": name })).map(|_| println!("Stopped {}.", if name.is_empty() { "every agent" } else { &name })),
        Some("refuse") if !name.is_empty() => crate::mcp::ask_app(port, "refuse", json!({ "name": name })).map(|_| println!("{name} is no longer let in.")),
        Some("allow") => bail!("letting a program in is up to a person: open Agents from Valerie's command bar"),
        _ => bail!("{}", help(&["help".into(), "programs".into()]).unwrap_or_default()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(l: &str) -> Vec<String> {
        l.split(' ').map(str::to_string).collect()
    }

    #[test]
    fn asking_for_help_never_runs_the_command() {
        // main() runs nothing once this answers, so a subcommand without help here is one that --help would run.
        let main = include_str!("main.rs");
        let known: Vec<&str> = main[main.find("fn main()").unwrap()..].lines().filter_map(|l| l.strip_prefix("        Some(\"")?.split_once("\") => ").map(|(n, _)| n)).filter(|n| n.chars().all(|c| c.is_ascii_lowercase() || c == '-') && *n != "version").collect();
        assert!(known.contains(&"connect") && known.contains(&"triage"), "{known:?}");
        for c in known.into_iter().chain(["open", "read", "script", "programs", "remote", "skills"]) {
            for l in [format!("{c} --help"), format!("{c} -h"), format!("{c} --help --undo"), format!("help {c}")] {
                let h = help(&line(&l)).unwrap_or_default();
                assert!(h.starts_with(&format!("valerie {c}")), "{l}: {h}");
            }
        }
        assert!(help(&line("connect")).is_none() && help(&line("https://example.com")).is_none());
        assert_eq!(help(&line("made-up --help")).as_deref(), Some(crate::HELP));
        // Help comes before the settings are read and before any command.
        let body = &main[main.find("fn main()").unwrap()..];
        assert!(body.find("cli::help(").unwrap() < body.find("Config::load_with_base").unwrap());
    }

    #[test]
    fn call_help_is_short_and_explains_one_tool() {
        let all = help(&line("call --help")).unwrap();
        for t in ["click(", "open_tab(", "web_search("] {
            assert!(all.contains(&format!("\n{t}")), "{t}");
        }
        assert!(all.len() < 12_000, "{} characters", all.len());
        let one = help(&line("call open_tab --help")).unwrap();
        assert!(one.contains("hidden") && one.contains("url"), "{one}");
        assert!(help(&line("call nothing --help")).unwrap().contains("no tool called nothing"));
    }

    #[test]
    fn read_and_open_take_what_people_type() {
        assert_eq!(read_call(&line("12")).unwrap(), ("read_page", json!({ "tab": 12, "format": "markdown" })));
        assert_eq!(read_call(&line("example.com --focus prices --max 500")).unwrap(), ("fetch_page", json!({ "url": "example.com", "focus": "prices", "max_chars": 500 })));
        assert_eq!(read_call(&[]).unwrap().0, "read_page");
        assert!(read_call(&line("--nope")).is_err());
        assert_eq!(open_call(&line("example.com --space clean")).unwrap(), json!({ "url": "example.com", "hidden": true, "space": "clean" }));
        assert!(open_call(&line("--show")).is_err());
    }
}
