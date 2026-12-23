//! Chromium's helper program: every page, the graphics process and the network process run in a copy of it.
//! The same program, started without a process type, is the component's own app and only prints its version.
#[cfg(target_os = "macos")]
fn main() {
    if !std::env::args().any(|a| a.starts_with("--type=")) {
        println!("Valerie's Chromium engine {}", valerie_chromium::VERSION);
        return;
    }
    let args = cef::args::Args::new();
    let mut sandbox = cef::sandbox::Sandbox::new();
    sandbox.initialize(args.as_main_args());
    let loader = cef::library_loader::LibraryLoader::new(&std::env::current_exe().expect("own path"), true);
    if !loader.load() {
        std::process::exit(1);
    }
    let _ = cef::api_hash(cef::sys::CEF_API_VERSION_LAST, 0);
    let mut app = valerie_chromium::page::PageApp::new();
    cef::execute_process(Some(args.as_main_args()), Some(&mut app), std::ptr::null_mut());
}

#[cfg(not(target_os = "macos"))]
fn main() {}
