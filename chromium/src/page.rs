//! What runs inside each page's process: Valerie's page scripts at document start, and `window.ipc`, the same
//! channel WebKit pages have.
use cef::*;
use serde_json::Value;
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::Rc;

/// (source, main frame only) for each script, in order.
type Scripts = std::rc::Rc<Vec<(String, bool)>>;

thread_local! {
    static SCRIPTS: RefCell<HashMap<i32, Scripts>> = RefCell::new(HashMap::new());
    /// The frames whose page still waits for its scripts: they run once it has an <html>.
    static RAN: RefCell<HashMap<String, Rc<Cell<bool>>>> = RefCell::new(HashMap::new());
}

wrap_app! {
    pub struct PageApp;

    impl App {
        fn render_process_handler(&self) -> Option<RenderProcessHandler> {
            Some(Page::new())
        }
    }
}

wrap_render_process_handler! {
    struct Page;

    impl RenderProcessHandler {
        fn on_browser_created(&self, browser: Option<&mut Browser>, extra_info: Option<&mut DictionaryValue>) {
            let (Some(browser), Some(extra)) = (browser, extra_info) else { return };
            let json = CefString::from(&extra.string(Some(&"scripts".into()))).to_string();
            let Ok(Value::Array(list)) = serde_json::from_str::<Value>(&json) else { return };
            let scripts = list.iter().map(|s| (s[0].as_str().unwrap_or_default().to_string(), s[1].as_bool().unwrap_or(false))).collect();
            SCRIPTS.with(|m| m.borrow_mut().insert(browser.identifier(), std::rc::Rc::new(scripts)));
        }

        fn on_browser_destroyed(&self, browser: Option<&mut Browser>) {
            if let Some(b) = browser {
                SCRIPTS.with(|m| m.borrow_mut().remove(&b.identifier()));
            }
        }

        fn load_handler(&self) -> Option<LoadHandler> {
            Some(PageLoad::new())
        }

        /// A question that a page on its way out can still answer: Chromium holds DevTools calls back for the next one.
        fn on_process_message_received(&self, _browser: Option<&mut Browser>, frame: Option<&mut Frame>, _source_process: ProcessId, message: Option<&mut ProcessMessage>) -> i32 {
            let (Some(frame), Some(message)) = (frame, message) else { return 0 };
            match CefString::from(&message.name()).to_string().as_str() {
                "ask" => {}
                "process" => return tell_process(frame, ""),
                _ => return 0,
            }
            let Some(args) = message.argument_list() else { return 1 };
            let (mut value, mut error) = (None, None);
            let js = CefString::from(&args.string(1));
            if let Some(context) = frame.v8_context() {
                context.eval(Some(&js), None, 0, Some(&mut value), Some(&mut error));
            }
            let value = value.filter(|v| v.is_string() != 0).map(|v| CefString::from(&v.string_value()).to_string());
            send(frame, "answer", &serde_json::json!({ "req": args.int(0), "value": value }).to_string());
            1
        }

        fn on_context_created(&self, browser: Option<&mut Browser>, frame: Option<&mut Frame>, context: Option<&mut V8Context>) {
            let (Some(browser), Some(frame), Some(context)) = (browser, frame, context) else { return };
            // Each extension has a world of its own in the page. Valerie's scripts belong in the page's.
            if frame.v8_context().is_none_or(|mut page| context.is_same(Some(&mut page)) == 0) {
                return;
            }
            // A frame says it too if the page itself is in another process.
            let origin = origin(context);
            if frame.is_main() != 0 || browser.main_frame().is_none() {
                tell_process(frame, &origin);
            }
            let Some(scripts) = SCRIPTS.with(|m| m.borrow().get(&browser.identifier()).cloned()) else { return };
            let ran = Rc::new(Cell::new(false));
            RAN.with(|r| r.borrow_mut().insert(name(frame), ran.clone()));
            start(frame, context, scripts, origin, ran);
        }
    }
}

fn name(frame: &Frame) -> String {
    CefString::from(&frame.identifier()).to_string()
}

/// Gives a page `window.ipc`, and Valerie's scripts once it has an <html>.
fn start(frame: &Frame, context: &V8Context, scripts: Scripts, origin: String, ran: Rc<Cell<bool>>) {
    let mut run = RunScripts::new(frame.clone(), scripts, ran);
    let mut post = Post::new(frame.clone(), origin);
    let (Some(run), Some(post)) = (v8_value_create_function(Some(&"run".into()), Some(&mut run)), v8_value_create_function(Some(&"postMessage".into()), Some(&mut post))) else { return };
    let (mut start, mut error) = (None, None);
    // Like WebKit's document start: after <html> exists and before anything of the page's own runs.
    let code = "(function (post, run) {\
        Object.defineProperty(window, 'ipc', { configurable: true, writable: true, value: Object.freeze({ postMessage: post }) });\
        if (document.documentElement) return run();\
        const o = new MutationObserver(() => { if (document.documentElement) { o.disconnect(); run(); } });\
        o.observe(document, { childList: true });\
    })";
    if context.eval(Some(&code.into()), None, 0, Some(&mut start), Some(&mut error)) != 0 {
        if let Some(start) = start {
            start.execute_function(None, Some(&[Some(post), Some(run)]));
        }
    }
}

wrap_load_handler! {
    struct PageLoad;

    impl LoadHandler {
        fn on_load_start(&self, browser: Option<&mut Browser>, frame: Option<&mut Frame>, _transition_type: TransitionType) {
            let (Some(browser), Some(frame)) = (browser, frame) else { return };
            let before = RAN.with(|r| r.borrow_mut().remove(&name(frame)));
            // A page without scripts gets no context by itself, and then Valerie's keys and hints would be missing there.
            let Some(context) = frame.v8_context() else { return };
            let Some(ran) = before.filter(|ran| !ran.get() && RAN.with(|r| !r.borrow().contains_key(&name(frame)))) else { return };
            // A pop-up's first page takes over the window of the empty one it opened on. Scripts that still waited there
            // would wait for ever: they watched the empty document.
            let Some(scripts) = SCRIPTS.with(|m| m.borrow().get(&browser.identifier()).cloned()) else { return };
            if context.enter() != 0 {
                let origin = origin(&context);
                start(frame, &context, scripts, origin, ran);
                context.exit();
            }
        }
    }
}

wrap_v8_handler! {
    struct RunScripts {
        frame: Frame,
        scripts: Scripts,
        ran: Rc<Cell<bool>>,
    }

    impl V8Handler {
        fn execute(&self, _name: Option<&CefString>, _object: Option<&mut V8Value>, _arguments: Option<&[Option<V8Value>]>, _retval: Option<&mut Option<V8Value>>, _exception: Option<&mut CefString>) -> i32 {
            let Some(context) = v8_context_get_current_context() else { return 1 };
            if self.ran.replace(true) {
                return 1;
            }
            RAN.with(|r| {
                let mut r = r.borrow_mut();
                if r.get(&name(&self.frame)).is_some_and(|ran| Rc::ptr_eq(ran, &self.ran)) {
                    r.remove(&name(&self.frame));
                }
            });
            let main = self.frame.is_main() != 0;
            for (source, _) in self.scripts.iter().filter(|(_, main_only)| main || !main_only) {
                let (mut value, mut error) = (None, None);
                // Each runs in the page's global scope, as WebKit runs them, so one that fails doesn't stop the rest.
                if context.eval(Some(&source.as_str().into()), None, 0, Some(&mut value), Some(&mut error)) == 0 {
                    if let Some(e) = error {
                        let text = CefString::from(&e.message()).to_string();
                        send(&self.frame, "script-error", &format!("{text} (line {})", e.line_number()));
                    }
                }
            }
            1
        }
    }
}

wrap_v8_handler! {
    struct Post {
        frame: Frame,
        origin: String,
    }

    impl V8Handler {
        fn execute(&self, _name: Option<&CefString>, _object: Option<&mut V8Value>, arguments: Option<&[Option<V8Value>]>, _retval: Option<&mut Option<V8Value>>, _exception: Option<&mut CefString>) -> i32 {
            if let Some(Some(v)) = arguments.and_then(|a| a.first()).filter(|v| v.as_ref().is_some_and(|v| v.is_string() != 0)) {
                say(&self.frame, "ipc", &[&CefString::from(&v.string_value()).to_string(), &self.origin]);
            }
            1
        }
    }
}

/// Which process this is, for the Task Manager, and whose page starts in it.
fn tell_process(frame: &Frame, origin: &str) -> i32 {
    say(frame, "process", &[&std::process::id().to_string(), origin]);
    1
}

/// Whose page this is, asked before any script of its own runs. "null" for a frame that its page shut off from its site.
fn origin(context: &V8Context) -> String {
    let (mut value, mut error) = (None, None);
    context.eval(Some(&"String(self.origin)".into()), None, 0, Some(&mut value), Some(&mut error));
    value.filter(|v| v.is_string() != 0).map(|v| CefString::from(&v.string_value()).to_string()).unwrap_or_default()
}

fn send(frame: &Frame, name: &str, text: &str) {
    say(frame, name, &[text]);
}

fn say(frame: &Frame, name: &str, texts: &[&str]) {
    let Some(mut m) = process_message_create(Some(&name.into())) else { return };
    if let Some(args) = m.argument_list() {
        for (i, text) in texts.iter().enumerate() {
            args.set_string(i, Some(&(*text).into()));
        }
    }
    frame.send_process_message(ProcessId::BROWSER, Some(&mut m));
}
