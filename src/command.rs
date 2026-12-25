use serde::{Deserialize, Serialize};

pub type TabId = u64;

/// The single action vocabulary: keybindings, sidebar, command bar, vim motions and MCP all dispatch these.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "cmd", rename_all = "snake_case")]
pub enum Command {
    OpenCommandBar {
        #[serde(default)]
        mode: BarMode,
    },
    CloseCommandBar,
    NewTab {
        #[serde(default)]
        url: Option<String>,
        #[serde(default)]
        space: Option<String>,
        #[serde(default)]
        background: bool,
    },
    /// Open user input (URL or search terms) from the command bar.
    Go {
        input: String,
        #[serde(default)]
        new_tab: bool,
    },
    Navigate {
        url: String,
        #[serde(default)]
        tab: Option<TabId>,
    },
    CloseTab {
        #[serde(default)]
        tab: Option<TabId>,
    },
    ReopenClosedTab,
    ActivateTab {
        tab: TabId,
    },
    NextTab,
    PrevTab,
    GoToTab {
        #[serde(default)]
        index: usize,
        /// The last tab in the list, whatever its number (⌘9 in other browsers).
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        last: bool,
    },
    TogglePin {
        #[serde(default)]
        tab: Option<TabId>,
    },
    ToggleFavorite {
        #[serde(default)]
        tab: Option<TabId>,
    },
    DuplicateTab,
    MoveTab {
        tab: TabId,
        /// "pinned" | "kept" | "today" (overrides `pinned`).
        #[serde(default)]
        section: Option<String>,
        #[serde(default)]
        favorite: bool,
        #[serde(default)]
        space: Option<String>,
        #[serde(default)]
        folder: Option<TabId>,
        #[serde(default)]
        pinned: Option<bool>,
        #[serde(default)]
        index: Option<usize>,
    },
    /// Move tabs and folders together (ids of either), in order: like move_tab, for a group dragged in the sidebar.
    MoveItems {
        ids: Vec<TabId>,
        #[serde(default)]
        section: Option<String>,
        #[serde(default)]
        favorite: bool,
        #[serde(default)]
        space: Option<String>,
        #[serde(default)]
        folder: Option<TabId>,
        #[serde(default)]
        index: Option<usize>,
    },
    RenameTab {
        tab: TabId,
        title: String,
    },
    NewFolder {
        #[serde(default)]
        name: Option<String>,
        /// "kept" (default) or "pinned".
        #[serde(default)]
        section: Option<String>,
    },
    /// Move a tab into (or out of) the Kept list under the pinned tabs.
    ToggleKeep {
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Step the sidebar through full → medium → compact.
    CycleSidebarSize,
    ToggleFolder {
        folder: TabId,
    },
    RenameFolder {
        folder: TabId,
        name: String,
    },
    DeleteFolder {
        folder: TabId,
    },
    /// Remove these tabs from the sidebar for good (pinned ones too) and these folders with everything in them.
    DeleteItems {
        #[serde(default)]
        tabs: Vec<TabId>,
        #[serde(default)]
        folders: Vec<TabId>,
        /// Leave the folders' tabs in the sidebar instead.
        #[serde(default)]
        keep_tabs: bool,
    },
    ClearTodayTabs,
    RestoreArchived {
        index: usize,
    },
    Back {
        #[serde(default)]
        tab: Option<TabId>,
    },
    Forward {
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// A menu of the tab's earlier pages (or later ones, `forward`), at (x, y) in the window; picking one goes there.
    HistoryMenu {
        #[serde(default)]
        forward: bool,
        #[serde(default)]
        x: Option<f64>,
        #[serde(default)]
        y: Option<f64>,
    },
    /// Go this many pages back (negative) or forward in the tab's history.
    GoHistory {
        steps: i64,
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Put a picture from the web on the clipboard (macOS).
    CopyImage {
        url: String,
    },
    /// Save a picture from the web to the downloads folder.
    SaveImage {
        url: String,
    },
    Reload {
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Reload from the server, skipping the cache.
    HardReload {
        #[serde(default)]
        tab: Option<TabId>,
    },
    Stop,
    /// Pick files on this computer and open each in a new tab.
    OpenFile,
    /// Save the page's HTML to the downloads folder.
    SavePage,
    /// Start an email with the page's title and address.
    EmailLink,
    /// The page's HTML source, in a new tab.
    ViewSource,
    /// The system's share menu for the page (macOS): Mail, Messages, AirDrop, Notes…
    SharePage,
    CopyUrl {
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Take a tab out of the sidebar until `until` (as in snooze_chat); without it, a menu asks (tabs.snooze).
    SnoozeTab {
        #[serde(default)]
        tab: Option<TabId>,
        #[serde(default)]
        until: Option<String>,
        #[serde(default)]
        x: Option<f64>,
        #[serde(default)]
        y: Option<f64>,
    },
    /// Show the page at another size, as on a phone: a name from pages.sizes, a width, or WIDTHxHEIGHT. The same one again, or
    /// "full", ends it; without a size a menu asks.
    PageSize {
        #[serde(default)]
        tab: Option<TabId>,
        #[serde(default)]
        size: Option<String>,
        #[serde(default)]
        x: Option<f64>,
        #[serde(default)]
        y: Option<f64>,
    },
    /// The snoozed tabs, to bring one back early.
    SnoozedTabs,
    /// Everything that runs on this computer and answers with a page.
    LocalSites,
    /// Your open pull requests on GitHub and the ones that wait for your review, with their checks.
    PullRequests,
    /// The page you're on in the project's other places: its other copies here, the previews of its branches, production.
    SamePage,
    /// From a localhost page to its branch's pull request, and from a pull request to the site that runs its branch here.
    SwitchSiteAndPullRequest,
    WakeTab {
        tab: TabId,
    },
    /// Open a tab's page on another device of yours, through sync (sent_tabs.rs). `to`: its id or name.
    SendTab {
        #[serde(default)]
        tab: Option<TabId>,
        #[serde(default)]
        to: Option<String>,
        #[serde(default)]
        x: Option<f64>,
        #[serde(default)]
        y: Option<f64>,
    },
    ToggleSidebar,
    ToggleTabBarPosition,
    NextSpace,
    PrevSpace,
    SwitchSpace {
        #[serde(default)]
        index: Option<usize>,
        #[serde(default)]
        name: Option<String>,
    },
    NewSpace {
        #[serde(default)]
        name: Option<String>,
    },
    /// A space for a project's folder, with its local servers, pull request and T3 Code thread. Without `folder`, a
    /// folder window asks.
    OpenProject {
        #[serde(default)]
        folder: Option<String>,
        /// Go to it (false: it's made and filled behind the space you're in).
        #[serde(default = "yes")]
        show: bool,
        /// Also T3 Code, which only the person may open (agents' calls set it to false).
        #[serde(default = "yes")]
        t3: bool,
    },
    RenameSpace {
        name: String,
        /// The space to rename (default: the one you're in).
        #[serde(default)]
        space: Option<String>,
    },
    /// Move a space to another place among the spaces (`to` counts from 0, as they are now); config.yaml follows.
    MoveSpace {
        to: usize,
        /// The space to move (default: the one you're in).
        #[serde(default)]
        name: Option<String>,
    },
    /// Remove a space; its tabs are archived (still searchable). Spaces from config.yaml are taken out of it too.
    DeleteSpace {
        #[serde(default)]
        name: Option<String>,
        /// Ask first ("Remove the space …?").
        #[serde(default)]
        confirm: bool,
    },
    /// `space`: default the one you're in.
    SetSpaceTheme {
        theme: String,
        #[serde(default)]
        space: Option<String>,
    },
    /// Pick a color for each space, starting with `space` (default the one you're in).
    SpaceColors {
        #[serde(default)]
        space: Option<String>,
    },
    /// Show `tab` beside `with` (default: the tab you're on) in split view; they stay a group in the sidebar.
    SplitView {
        #[serde(default)]
        tab: Option<TabId>,
        #[serde(default)]
        with: Option<TabId>,
    },
    /// Split up the split-view group holding `tab` (default: the tab you're on).
    Unsplit {
        #[serde(default)]
        tab: Option<TabId>,
    },
    FocusNextPane,
    /// Move focus to the split-view pane on the left/right; outside split view, go back/forward.
    FocusPane {
        direction: String,
    },
    ZoomIn,
    ZoomOut,
    ZoomReset,
    DevTools,
    OpenLittleWindow {
        url: String,
    },
    /// Close the window you're in, as its close button does (with app.keep_running_when_closed, Valerie stays running).
    CloseWindow,
    /// An empty little window asking where to go (bind it under global_keybindings to open one from any app).
    NewLittleWindow,
    /// Move a tab (default: the one you're on) out of the sidebar into a little window.
    MoveToLittleWindow {
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Move a little window (or a Peek) into the main window, optionally into a named space.
    MoveToMainWindow {
        #[serde(default)]
        space: Option<String>,
    },
    /// Preview a link in a floating panel over the page (like Arc's Peek).
    Peek {
        url: String,
    },
    ClosePeek,
    OpenConfig,
    ReloadConfig,
    Sync,
    Import {
        source: String,
    },
    /// Take back what an import added (the newest one that isn't kept yet).
    UndoImport {
        #[serde(default)]
        source: Option<String>,
    },
    /// Done looking: the import goes to your other devices, and can't be undone any more.
    KeepImport {
        #[serde(default)]
        source: Option<String>,
    },
    /// What came over from another browser, and what didn't.
    ImportReceipt {
        #[serde(default)]
        source: Option<String>,
    },
    /// Run a headless agent: a configured job by name, or an ad-hoc prompt.
    RunAgent {
        #[serde(default)]
        name: Option<String>,
        #[serde(default)]
        prompt: Option<String>,
        #[serde(default)]
        agent: Option<String>,
    },
    ShowAgentRun {
        index: usize,
    },
    StopAgent {
        name: String,
    },
    /// What an outside program may do here: allow, read_only or refuse (programs.rs).
    AnswerProgram {
        name: String,
        access: String,
    },
    /// End what an outside program is doing and keep it out until you let it carry on.
    StopProgram {
        name: String,
    },
    /// The same for every AI app and script, and every chat and task of Valerie's own.
    StopAllAgents,
    LetAgentsCarryOn {
        #[serde(default)]
        name: Option<String>,
    },
    /// The Agents page: what AI apps may do here, and what they did (valerie://page/agents).
    ShowAgents,
    ToggleSiteBlocking,
    /// Keep this site's tabs loaded: never put to sleep to free memory (`sites: { <site>: { unload: false } }`).
    ToggleKeepAwake,
    /// Open this site in Chromium, or in WebKit, from now on (`sites: { <site>: { engine: chromium } }`).
    OpenSiteInChromium,
    OpenSiteInWebkit,
    /// Open every site in Chromium, or in WebKit, from now on (`pages: { engine: chromium }`).
    OpenEverySiteInChromium,
    OpenEverySiteInWebkit,
    /// Get Chromium, or take it off this computer with what its sites kept.
    DownloadChromium,
    RemoveChromium,
    /// Make a pinned / kept / favorite tab's home the page it's on now.
    SetPinnedUrl {
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Go back to a pinned / kept / favorite tab's home page.
    ResetPinnedUrl {
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Ask for a line of text in the command bar, then run `then` with the text in its `field`.
    Prompt {
        label: String,
        #[serde(default)]
        value: String,
        then: serde_json::Value,
        field: String,
    },
    /// Switch back to the tab you were on before this one (in this space).
    LastTab,
    /// Mute or unmute everything a tab plays.
    ToggleMute {
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Play or pause a tab's video/audio (the one it played last).
    ToggleMedia {
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Jump a tab's video/audio (the one it played last) by this many seconds; negative goes back.
    /// Show a layout (`layouts/<name>.yaml`); without a name, the next one.
    SwitchLayout {
        #[serde(default)]
        name: Option<String>,
    },
    NextLayout,
    /// Back to the classic window, whatever a layout did.
    ResetLayout,
    /// Copy a layout into `layouts/` to edit, and show the copy.
    DuplicateLayout {
        #[serde(default)]
        name: Option<String>,
        #[serde(default, rename = "as")]
        copy_as: Option<String>,
    },
    /// Copy one of Valerie's own windows into a plugin to edit, and draw it from there.
    DuplicateWindow {
        window: String,
    },
    /// The Plugins window, at its layout gallery.
    LayoutGallery,
    /// Show one block of a stack in the layout on screen.
    SelectBlock {
        stack: String,
        child: String,
    },
    /// Tell a panel on screen something (`valerie.on("command", …)`).
    PanelCommand {
        panel: String,
        command: String,
    },
    /// Open a plugin's panel as a pop-up over the window; opening it again closes it.
    OpenPanel {
        panel: String,
        #[serde(default)]
        props: Option<serde_json::Value>,
        #[serde(default)]
        x: Option<f64>,
        #[serde(default)]
        y: Option<f64>,
        #[serde(default)]
        width: Option<f64>,
        #[serde(default)]
        height: Option<f64>,
    },
    ClosePanel {
        panel: String,
    },
    /// Show or hide a block of the layout on screen.
    ToggleBlock {
        id: String,
    },
    /// Set a block's size in the layout on screen, in pixels.
    ResizeBlock {
        id: String,
        px: f64,
    },
    SkipMedia {
        seconds: f64,
        #[serde(default)]
        tab: Option<TabId>,
    },
    /// Show the page's article as clean, readable text (again to go back).
    ReaderView,
    /// Pick an element on the page (hover, ↑ for its parent, click) to hide it on this site for good.
    HideElement,
    /// Pick an element on the page and copy what a coding agent needs to know about it: component, source file, selector, styles,
    /// HTML and a picture.
    CopyElement,
    /// Cover emails, phone numbers, keys and your own words on screen (the `streaming` settings).
    ToggleStreamingMode,
    /// Bring back everything hidden with hide_element on this site.
    ShowHiddenElements,
    ForgetCookieChoice,
    /// Open the page in the translation service from `translate`.
    TranslatePage,
    /// Copy "[title](url)" for the current page.
    CopyMarkdownLink,
    /// Copy a link that scrolls to and highlights the selected text.
    CopyLinkToHighlight,
    /// Search the web for the selected text in a new tab.
    SearchSelection,
    /// Open the URL (or search for the text) on the clipboard in a new tab.
    PasteAndGo,
    /// Open the print dialog for the current page.
    Print,
    /// The Chats space: conversations with your agents (left of the first space).
    OpenChats,
    /// Show or hide the terminal panel (in a coding chat it opens on that chat's project).
    ToggleTerminal,
    /// A new shell in the terminal panel: in `folder`, else the open coding chat's project, else terminal_panel.folder.
    NewTerminal {
        #[serde(default)]
        folder: Option<String>,
    },
    /// The terminal panel on a coding chat's project (its shell is started if it has none).
    OpenTerminal {
        #[serde(default)]
        chat: Option<String>,
    },
    /// Start a chat, optionally asking something right away.
    NewChat {
        #[serde(default)]
        prompt: Option<String>,
        #[serde(default)]
        agent: Option<String>,
        /// A project folder for the agent to work in.
        #[serde(default)]
        folder: Option<String>,
        /// In Chats, start it in the open chat's project folder (when it has one and `folder` isn't given).
        #[serde(default)]
        in_project: bool,
        /// Send it to the Chats space without showing it, so the user keeps browsing (Shift+Enter in the command bar).
        #[serde(default)]
        background: bool,
        /// Open it as a tab in this space and go there (Cmd+Shift+Enter in the command bar).
        #[serde(default)]
        go_to_tab: bool,
    },
    /// The project folder a chat's agent works in ("" = none), before its first message.
    SetChatFolder {
        #[serde(default)]
        chat: Option<String>,
        folder: String,
    },
    /// Pick a chat's project folder in a folder window.
    PickChatFolder {
        #[serde(default)]
        chat: Option<String>,
    },
    /// Answer an Ask-first chat's question about an action.
    AnswerChatAsk {
        id: String,
        allow: bool,
        #[serde(default)]
        always: bool,
        /// Don't ask again on the site it's about (mcp.always_allow_sites).
        #[serde(default)]
        site: bool,
    },
    /// Look again at what's changed in a chat's project folder.
    ChatChanges {
        #[serde(default)]
        chat: Option<String>,
    },
    /// Show the changes in a chat's project folder (one file, or all).
    ChatDiff {
        #[serde(default)]
        chat: Option<String>,
        #[serde(default)]
        path: Option<String>,
    },
    /// Open a file from a coding chat's project folder in your editor (the `editor` setting).
    OpenChatFile {
        #[serde(default)]
        chat: Option<String>,
        path: String,
    },
    /// Carry on a chat from another AI app (Claude Code, Codex, OpenCode, T3 Code) in Valerie.
    OpenOtherChat {
        source: String,
        id: String,
    },
    /// Take another AI app's chat off Valerie's list (to Closed); the app itself keeps it.
    CloseOtherChat {
        source: String,
        id: String,
    },
    /// Search every chat, Valerie's and the other apps', for these words ("" ends the search).
    SearchChats {
        #[serde(default)]
        query: String,
    },
    /// Show or hide one app's chats in the Chats sidebar (chats.show).
    ToggleChatApp {
        app: String,
        #[serde(default)]
        only: bool,
    },
    /// The agent new chats use (agents.use.chat).
    SetNewChatAgent {
        agent: String,
    },
    /// T3 Code's own app in a tab, signed in. `from`: the button it grows out of (x, y, width, height).
    OpenT3 {
        #[serde(default)]
        from: Option<Vec<f64>>,
        #[serde(default)]
        thread: Option<String>,
    },
    /// Bring a closed chat back from the Closed list.
    ReopenChat {
        chat: String,
    },
    /// Ask the last question in a chat again.
    RetryChat {
        #[serde(default)]
        chat: Option<String>,
    },
    /// Send a message in a chat (the open one if none is given; a new one if none is open).
    SendChat {
        #[serde(default)]
        chat: Option<String>,
        text: String,
        #[serde(default)]
        agent: Option<String>,
        /// Options picked in the composer before the chat existed.
        #[serde(default)]
        model: Option<String>,
        #[serde(default)]
        effort: Option<String>,
        #[serde(default)]
        access: Option<String>,
        #[serde(default)]
        plan: Option<bool>,
        /// Files pasted into the composer (saved by Valerie first).
        #[serde(default)]
        files: Vec<String>,
    },
    StopChat {
        #[serde(default)]
        chat: Option<String>,
    },
    CloseChat {
        #[serde(default)]
        chat: Option<String>,
    },
    TogglePinChat {
        #[serde(default)]
        chat: Option<String>,
    },
    /// Show a chat in this space's sidebar ("" = only in Chats).
    MoveChat {
        chat: String,
        #[serde(default)]
        space: String,
    },
    ActivateChat {
        chat: String,
    },
    RenameChat {
        chat: String,
        title: String,
    },
    /// Which agent a chat talks to from now on.
    /// Change a chat's agent, model, reasoning effort, access ("read" | "ask" | "full") or plan mode.
    #[serde(alias = "set_chat_agent")]
    SetChatOptions {
        chat: String,
        #[serde(default)]
        agent: Option<String>,
        #[serde(default)]
        model: Option<String>,
        #[serde(default)]
        effort: Option<String>,
        #[serde(default)]
        access: Option<String>,
        #[serde(default)]
        plan: Option<bool>,
    },
    /// Snooze a chat: "hour" | "three_hours" | "evening" | "tomorrow" | "next_week" | "wake".
    SnoozeChat {
        #[serde(default)]
        chat: Option<String>,
        until: String,
    },
    MarkChatUnread {
        chat: String,
    },
    /// Copy chat:<id>; pasted into another chat it brings this chat's conversation along.
    CopyChatId {
        #[serde(default)]
        chat: Option<String>,
    },
    /// Create a task: what an agent should do and when, in plain words (asked for when missing).
    #[serde(alias = "new_brief")]
    NewTask {
        #[serde(default)]
        want: Option<String>,
        #[serde(default, alias = "at")]
        when: Option<String>,
    },
    /// Run a task now instead of waiting for its time.
    #[serde(alias = "run_brief")]
    RunTask {
        name: String,
    },
    /// Show a task's result (its page or chat).
    #[serde(alias = "open_brief")]
    OpenTask {
        name: String,
    },
    /// Run one of the `ai_actions` from the config.
    AiAction {
        name: String,
        #[serde(default)]
        input: Option<String>,
    },
    /// Have an agent check this page in the background until something happens.
    WatchPage {
        #[serde(default)]
        condition: Option<String>,
    },
    StopWatching {
        id: String,
    },
    /// Quit and open again (to use a newly installed version).
    Restart,
    /// Look for a newer Valerie now, and install it (or open its download page where Valerie can't update itself).
    CheckForUpdates,
    /// The welcome guide: AI, sync, describing your browser in your own words, and a tour of what Valerie does.
    Welcome,
    /// The welcome guide's icon step on its own: pick one of Valerie's icons, use a picture of your own, or have your AI draw one.
    MakeIcon,
    /// The plugin marketplace: browse, install and remove plugins and extensions people shared, and share yours.
    PluginMarketplace,
    /// Share one of your plugins or extensions in the marketplace (opens a pull request from your GitHub account).
    SharePlugin {
        #[serde(default)]
        name: Option<String>,
    },
    /// scripts/install-macos.sh says a new version is in /Applications.
    UpdateInstalled,
    /// Allow or stop notifications from the site you're on.
    ToggleSiteNotifications,
    /// Allow or stop the site you're on from knowing your location.
    ToggleSiteLocation,
    /// Make the site you're on ask again before using the camera and microphone.
    ForgetSiteCamera,
    /// Install (if needed) and sign in to an agent CLI in one step.
    SetUpAgent {
        agent: String,
    },
    /// Close Today tabs showing the same page as another tab in this space.
    CloseDuplicateTabs,
    /// Close this space's Today tabs except one (pinned and kept tabs stay); `below`: only the ones listed after it.
    CloseOtherTabs {
        #[serde(default)]
        tab: Option<TabId>,
        #[serde(default)]
        below: bool,
    },
    /// Switch this computer between test builds (every change as soon as it's built) and stable releases.
    ToggleTestBuilds,
    /// Ask about pinned, kept and favorite tabs you haven't opened in `tabs.ask_to_keep_unused_days`.
    ReviewSavedTabs,
    /// Turn Valerie's dark mode for light websites on or off for this site.
    ToggleDarkPage,
    /// Sign in to GitHub and sync settings and tabs through a private repo (created if needed).
    SetUpSync,
    /// Choose the sync passphrase (first machine) or type it (every other one); tabs, chats and passwords sync
    /// encrypted with it.
    SyncPassphrase,
    /// Ask about plugins and AI programs that arrived from another machine and are waiting to be allowed here.
    AllowFromOtherMachines,
    /// Copy text to the clipboard (the command bar's calculator uses this).
    CopyText {
        text: String,
    },
    /// Screenshot the visible page: copied to the clipboard and/or saved to Downloads (see `capture` settings).
    CapturePage,
    /// The whole page, top to bottom, as a picture (clipboard and Downloads, like capture_page).
    CaptureFullPage,
    /// Put the `valerie` command on PATH so a terminal can use it.
    InstallCommandLineTool,
    /// Add Valerie to the AI apps on this computer (Claude Code, Codex, Cursor, …) so their agents can use it.
    ConnectAiApps,
    /// Choose whether Valerie may count you, and see exactly what it would send.
    UsageNumbers,
    /// The What's New page: what each update brought (valerie://page/whats-new).
    WhatsNew,
    /// Open a file from the downloads list (the command bar shows them). Never available to pages or agents.
    OpenDownload {
        index: usize,
    },
    ShowDownloads,
    /// The Downloads page: every file you've downloaded (valerie://page/downloads).
    Downloads,
    /// The History page: every page you've visited (valerie://page/history).
    History,
    /// A page from the config folder's pages/ (or a built-in one) at valerie://page/<name>.
    OpenPage {
        name: String,
    },
    /// Clear cookies, caches and storage for the current site (signs you out of it).
    ClearSiteData,
    /// Clear every site's cache in the current tab's profile (keeps you signed in).
    ClearCache,
    /// Clear every site's cache, cookies and storage in the current tab's profile, after asking (signs you out everywhere).
    ClearCacheAndCookies,
    /// Clear history, cookies, storage and caches of every profile, and what removed profiles left, after asking.
    ClearEverything,
    /// Open this page in Safari, where passkeys work, then offer to bring the login back.
    SignInWithSafari,
    /// Copy this site's login (its cookies) from Safari into this tab's profile, then reload.
    BringLoginFromSafari,
    SetDefaultBrowser,
    /// Make Valerie the app Markdown files (.md) open in (macOS).
    SetDefaultMarkdownApp,
    /// Run a command defined by a plugin in `<config dir>/plugins/<plugin>/plugin.yaml`.
    Plugin {
        plugin: String,
        command: String,
        /// What was right-clicked (link, selection, image, page): passed to the command as VALERIE_LINK and so on.
        #[serde(default, skip_serializing_if = "std::collections::BTreeMap::is_empty")]
        context: std::collections::BTreeMap<String, String>,
    },
    /// Ask the user's AI assistant to change Valerie itself (edits config and plugins).
    Customize {
        request: String,
    },
    /// Copy a saved password to the clipboard (cleared after 45s). Never available to pages or agents.
    CopyPassword {
        vault: String,
        origin: String,
        username: String,
    },
    /// Save a login by hand: Valerie asks for the site, the username and the password (never a command's argument).
    AddPassword {
        #[serde(default)]
        site: Option<String>,
        #[serde(default)]
        username: Option<String>,
    },
    /// Fill a saved login into the sign-in boxes on screen, whatever site it was saved for, and copy its password.
    /// Without the login, pick one. Never available to pages or agents.
    FillPassword {
        #[serde(default)]
        vault: Option<String>,
        #[serde(default)]
        origin: Option<String>,
        #[serde(default)]
        username: Option<String>,
    },
    DeletePassword {
        vault: String,
        origin: String,
        username: String,
    },
    /// Add a one-time-code key to a saved login. Without the login, pick one; the key itself is only ever pasted into
    /// the box Valerie opens (never a command's argument, a setting or a command line).
    AddOneTimeCode {
        #[serde(default)]
        vault: Option<String>,
        #[serde(default)]
        origin: Option<String>,
        #[serde(default)]
        username: Option<String>,
    },
    /// Copy a saved login's current one-time code to the clipboard. Never available to pages or agents.
    CopyOneTimeCode {
        vault: String,
        origin: String,
        username: String,
    },
    RemoveOneTimeCode {
        vault: String,
        origin: String,
        username: String,
    },
    FindInPage {
        #[serde(default)]
        query: Option<String>,
    },
    /// The next match of the last find (the bar opens again if it was closed).
    FindNext,
    FindPrevious,
    /// Open a link the way Valerie's link menu does: new_tab | background_tab | split | peek | little_window.
    OpenLink {
        url: String,
        #[serde(default)]
        mode: String,
    },
    /// A key of a key sequence ("CmdOrCtrl+K CmdOrCtrl+S") was pressed; Valerie waits for the rest.
    KeySequence {
        first: String,
        #[serde(default)]
        next: Option<String>,
    },
    /// A window of its own for a page (or the command bar's new tab page when there's none).
    NewWindow {
        #[serde(default)]
        url: Option<String>,
    },
    /// A private window: its cookies and storage last only while it's open, and it records no history.
    NewPrivateWindow {
        #[serde(default)]
        url: Option<String>,
    },
    /// The Change History page: every state of the settings, plugins and looks (valerie://page/changes).
    ChangeHistory,
    /// Put the settings, plugins and looks back exactly as they were at a change in the history.
    GoBackToChange {
        id: String,
    },
    /// Put Valerie's settings, plugins and styles back the way they were before the last change an AI made.
    UndoCustomization,
    /// Keep the settings in use under a name, to switch back to later; without a name, ask for one.
    SaveSettings {
        #[serde(default)]
        name: Option<String>,
    },
    /// Use saved settings; without a name, the next saved ones.
    SwitchSettings {
        #[serde(default)]
        name: Option<String>,
    },
    /// Forget saved settings (the settings in use stay as they are).
    DeleteSavedSettings {
        name: String,
    },
    /// The Saved Settings page: save, switch and delete sets of settings (valerie://page/saved-settings).
    SavedSettings,
    /// The Task Manager page: each tab's memory and CPU, Valerie's own processes (valerie://page/task-manager).
    TaskManager,
    /// Casino and card games drawn as pixel art (valerie://page/casino; also on the "You're offline" page), one per command.
    PlayBlackjack,
    PlayPoker,
    PlayBaccarat,
    PlayRoulette,
    PlaySlots,
    PlayHearts,
    PlaySpades,
    PlayBridge,
    PlayGermanWhist,
    /// Every shortcut as it is set now, in a list over the window until a key or click (again: away).
    KeyboardShortcuts,
    /// A chat where the user's AI helps find out what went wrong (the triage playbook).
    ReportProblem,
    /// A form that sends a bug report straight to GitHub: this page's address, open tabs if wanted, the recent log.
    SubmitIssue,
    /// The browser extensions Valerie loaded (and their buttons).
    Extensions,
    /// The Extensions window: turn extensions on and off, open their popups and options, add and remove them.
    ManageExtensions,
    /// Open an extension's popup or options page.
    ExtensionAction {
        name: String,
        #[serde(default)]
        options: bool,
    },
    /// Add the Safari extension that comes with an installed app (by the app's name), or a Chrome Web Store link or ID.
    AddExtension {
        app: String,
    },
    /// Turn a plugin or browser extension on or off.
    TogglePlugin {
        name: String,
        /// Set it to this; without it, switch to the other state.
        #[serde(default)]
        on: Option<bool>,
        /// It's an extension, when a plugin has the same name.
        #[serde(default)]
        extension: bool,
    },
    Quit,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BarMode {
    #[default]
    NewTab,
    /// Edit the current tab's URL in place.
    Current,
}

impl Command {
    /// Build a command from a name with no args, e.g. "new_tab".
    pub fn from_name(name: &str) -> Option<Command> {
        serde_json::from_value(serde_json::json!({ "cmd": name })).ok()
    }

    /// Commands that expose or destroy secrets or open local files; agents (MCP) may not run them.
    pub fn agent_forbidden(&self) -> bool {
        matches!(
            self,
            Command::CopyPassword { .. }
                | Command::DeletePassword { .. }
                // Agents have a tool for this (add_password), which asks the person first.
                | Command::AddPassword { .. }
                | Command::FillPassword { .. }
                | Command::AddOneTimeCode { .. }
                | Command::CopyOneTimeCode { .. }
                | Command::RemoveOneTimeCode { .. }
                | Command::OpenDownload { .. }
                | Command::OpenFile
                | Command::BringLoginFromSafari
                // An agent starting agents could loop forever; setting one up installs software.
                | Command::NewChat { .. }
                | Command::SendChat { .. }
                | Command::RetryChat { .. }
                // Only the person answers a chat's questions and picks the folder its agent works in.
                | Command::AnswerChatAsk { .. }
                | Command::SetChatFolder { .. }
                | Command::PickChatFolder { .. }
                | Command::OpenChatFile { .. }
                | Command::AiAction { .. }
                | Command::WatchPage { .. }
                | Command::NewTask { .. }
                | Command::RunTask { .. }
                | Command::RunAgent { .. }
                | Command::Customize { .. }
                | Command::SetUpAgent { .. }
                | Command::CheckForUpdates
                | Command::Welcome
                | Command::MakeIcon
                | Command::PluginMarketplace
                | Command::ManageExtensions
                | Command::SharePlugin { .. }
                // Only the person at the computer lets in what another machine sent, or handles the passphrase.
                | Command::AllowFromOtherMachines
                // Changes other apps' settings: the person's call.
                | Command::ConnectAiApps
                // Only a person opts in.
                | Command::UsageNumbers
                // It sends the import to the person's other devices, and ends Undo.
                | Command::KeepImport { .. }
                // Who may use Valerie is decided by the person, not by the programs that would like to.
                | Command::AnswerProgram { .. }
                | Command::StopProgram { .. }
                | Command::StopAllAgents
                | Command::LetAgentsCarryOn { .. }
                // It signs a page in to T3 Code, which runs agents with the person's access.
                | Command::OpenT3 { .. }
                // It asks the person at the computer which tabs to remove.
                | Command::ReviewSavedTabs
                // Which builds this computer runs is the person's choice.
                | Command::ToggleTestBuilds
                | Command::SyncPassphrase
        )
    }

    /// Commands a web page may trigger through injected vim motions. None of these can read or redirect other tabs.
    pub fn page_safe(&self) -> bool {
        use Command::*;
        matches!(
            self,
            OpenCommandBar { .. }
                | NewTab { url: None, space: None, .. }
                | CloseTab { tab: None }
                | CloseWindow
                | ReopenClosedTab
                | NextTab
                | PrevTab
                | GoToTab { .. }
                | Back { tab: None }
                | Forward { tab: None }
                | Reload { tab: None }
                | HardReload { tab: None }
                | CopyUrl { tab: None }
                | ToggleSidebar
                | NextSpace
                | PrevSpace
                | FocusNextPane
                | FocusPane { .. }
                | ClosePeek
                | ZoomIn
                | ZoomOut
                | ZoomReset
                | LastTab
                | ToggleMute { tab: None }
                | ToggleMedia { tab: None }
                | SkipMedia { tab: None, .. }
                | ReaderView
                | FindNext
                | FindPrevious
                | HideElement
                | CopyElement
                | CopyMarkdownLink
                | CopyLinkToHighlight
                | SearchSelection
                | ToggleDarkPage
                | TranslatePage
                | Print
        )
    }
}

/// Whether a command works on this computer: some use parts only macOS has (Safari, its share sheet, its location service).
pub fn on_this_system(name: &str) -> bool {
    cfg!(target_os = "macos") || !matches!(name, "sign_in_with_safari" | "bring_login_from_safari" | "toggle_site_location" | "forget_site_camera" | "share_page" | "copy_image" | "open_site_in_chromium" | "open_site_in_webkit" | "open_every_site_in_chromium" | "open_every_site_in_webkit" | "keyboard_shortcuts" | "download_chromium" | "remove_chromium" | "local_sites" | "same_page" | "switch_site_and_pull_request")
}

/// Whether agents are refused the command called `name` (`Command::agent_forbidden`), tried with and without options.
pub fn forbidden_name(name: &str) -> bool {
    let bare = serde_json::json!({ "cmd": name });
    let filled = serde_json::json!({ "cmd": name, "request": "", "name": "", "url": "", "prompt": "", "chat": "", "text": "", "id": "",
        "access": "", "vault": "", "origin": "", "username": "", "path": "", "folder": "", "answer": "", "code": "", "key": "", "index": 0, "tab": 0 });
    [bare, filled].into_iter().any(|v| serde_json::from_value::<Command>(v).is_ok_and(|c| c.agent_forbidden()))
}

fn yes() -> bool {
    true
}

/// Human titles for no-argument commands, used by the command bar and the native menu.
pub const CATALOG: &[(&str, &str)] = &[
    ("new_tab", "New Tab"),
    ("close_tab", "Close Tab"),
    ("reopen_closed_tab", "Reopen Closed Tab"),
    ("duplicate_tab", "Duplicate Tab"),
    ("toggle_pin", "Pin / Unpin Tab"),
    ("toggle_keep", "Keep / Unkeep Tab"),
    ("cycle_sidebar_size", "Sidebar Size: Full / Medium / Compact"),
    ("toggle_favorite", "Add / Remove Favorite"),
    ("new_folder", "New Folder"),
    ("clear_today_tabs", "Clear Today Tabs"),
    ("next_tab", "Next Tab"),
    ("prev_tab", "Previous Tab"),
    ("copy_url", "Copy URL"),
    ("send_tab", "Send Tab to Another Device"),
    ("snooze_tab", "Snooze Tab… (it leaves the sidebar and comes back later)"),
    ("snoozed_tabs", "Snoozed Tabs…"),
    ("reload", "Reload Page"),
    ("hard_reload", "Hard Reload (skip the cache)"),
    ("back", "Back"),
    ("forward", "Forward"),
    ("toggle_sidebar", "Toggle Sidebar"),
    ("toggle_tab_bar_position", "Toggle Sidebar / Top Bar"),
    ("next_space", "Next Space"),
    ("prev_space", "Previous Space"),
    ("new_space", "New Space"),
    ("open_project", "Open Project in a Space…"),
    ("local_sites", "Local Sites… (what runs on this computer, by project and branch)"),
    ("pull_requests", "Pull Requests… (yours and the ones waiting for your review, with their checks)"),
    ("same_page", "This Page on Localhost, Preview or Production…"),
    ("switch_site_and_pull_request", "Switch Between Local Site and Pull Request"),
    ("delete_space", "Remove Space (archives its tabs)"),
    ("split_view", "Split View"),
    ("unsplit", "Close Split View"),
    ("focus_next_pane", "Focus Next Split Pane"),
    ("zoom_in", "Zoom In"),
    ("zoom_out", "Zoom Out"),
    ("zoom_reset", "Actual Size"),
    ("page_size", "Page Size… (see how a page looks on a phone or tablet)"),
    ("dev_tools", "Developer Tools"),
    ("new_little_window", "New Little Window"),
    ("close_window", "Close Window"),
    ("move_to_little_window", "Move Tab to Little Window"),
    ("move_to_main_window", "Move Little Window to Main Window"),
    ("find_in_page", "Find in Page"),
    ("find_next", "Find Next"),
    ("find_previous", "Find Previous"),
    ("stop", "Stop Loading"),
    ("open_file", "Open File…"),
    ("save_page", "Save Page to Downloads"),
    ("email_link", "Email Link to This Page"),
    ("view_source", "View Page Source"),
    ("share_page", "Share… (send the page with Mail, Messages, AirDrop…)"),
    ("last_tab", "Switch to Last Tab"),
    ("toggle_mute", "Mute / Unmute Tab"),
    ("toggle_media", "Play / Pause Media"),
    ("reader_view", "Reader View"),
    ("hide_element", "Hide an Element on This Site…"),
    ("show_hidden_elements", "Show Hidden Elements on This Site"),
    ("forget_cookie_choice", "Forget My Cookie Pop-up Answer on This Site"),
    ("translate_page", "Translate Page"),
    ("copy_markdown_link", "Copy Link as Markdown"),
    ("copy_link_to_highlight", "Copy Link to Highlighted Text"),
    ("copy_element", "Copy Element for Your Agent… (click any part of a page)"),
    ("search_selection", "Search Selected Text"),
    ("paste_and_go", "Paste and Go"),
    ("close_duplicate_tabs", "Close Duplicate Tabs"),
    ("close_other_tabs", "Close Other Tabs"),
    ("toggle_test_builds", "Toggle Test Builds (get every change as soon as it's made, or go back to stable releases)"),
    ("review_saved_tabs", "Review Saved Tabs (pinned and kept ones you haven't opened in a while)"),
    ("print", "Print Page…"),
    ("open_chats", "Chats"),
    ("toggle_terminal", "Terminal (show or hide the terminal panel)"),
    ("layout_gallery", "Layouts (gallery: browse, use and share whole-window layouts)"),
    ("next_layout", "Next Layout"),
    ("reset_layout", "Back to the Classic Layout"),
    ("duplicate_layout", "Duplicate This Layout to Edit"),
    ("new_terminal", "New Terminal"),
    ("new_chat", "New Chat"),
    ("open_t3", "T3 Code (open its app in a tab, signed in)"),
    ("stop_chat", "Stop the Agent in This Chat"),
    ("close_chat", "Close Chat"),
    ("toggle_pin_chat", "Pin / Unpin Chat"),
    ("copy_chat_id", "Copy Chat ID (share its context with another chat)"),
    ("watch_page", "Watch This Page… (an agent tells you when something changes)"),
    ("restart", "Restart Valerie (use a newly installed version)"),
    ("check_for_updates", "Check for Updates"),
    ("import_receipt", "Import Receipt (what came over from your old browser, and what didn't)"),
    ("undo_import", "Undo Import (take back everything it added)"),
    ("keep_import", "Keep Import (send it to your other devices; ends Undo)"),
    ("welcome", "Welcome Tour (set up AI and sync, make Valerie yours, see what it does)"),
    ("space_colors", "Space Colors… (pick a color for each space)"),
    ("make_icon", "Change App Icon… (pick one, use your own picture, or have your AI draw it)"),
    ("whats_new", "What's New (features and improvements in the latest updates)"),
    ("usage_numbers", "Usage Numbers… (choose whether Valerie may count you; off unless you opt in)"),
    ("plugin_marketplace", "Plugins (marketplace: browse, install and share plugins and extensions)"),
    ("share_plugin", "Share Plugin (put one of your plugins or extensions in the marketplace)"),
    ("toggle_site_notifications", "Notifications from This Site: Allow / Block"),
    ("toggle_site_location", "Location for This Site: Allow / Block"),
    ("forget_site_camera", "Camera and Microphone for This Site: Ask Again"),
    ("new_task", "Create Task… (an agent does something for you: a morning brief, joining meetings, opening pages…)"),
    ("toggle_streaming_mode", "Streaming Mode (cover emails, phone numbers and keys on screen)"),
    ("toggle_dark_page", "Dark Mode for This Site"),
    ("capture_page", "Capture Page (screenshot)"),
    ("capture_full_page", "Capture Full Page (screenshot of the whole page)"),
    ("install_command_line_tool", "Install Command Line Tool (valerie in your terminal)"),
    ("connect_ai_apps", "Connect AI Apps (let Claude Code, Codex, Cursor… use Valerie)"),
    ("downloads", "Downloads (every file you've downloaded: open, show in folder, clear)"),
    ("history", "History (every page you've visited, by day; search and forget)"),
    ("show_downloads", "Show Downloads Folder"),
    ("toggle_site_blocking", "Toggle Ad Blocking for This Site"),
    ("toggle_keep_awake", "Keep This Site Awake (its tabs never sleep to free memory)"),
    ("open_site_in_chromium", "Open This Site in Chromium"),
    ("open_site_in_webkit", "Open This Site in WebKit"),
    ("open_every_site_in_chromium", "Open Every Site in Chromium"),
    ("open_every_site_in_webkit", "Open Every Site in WebKit"),
    ("download_chromium", "Download Chromium… (for sites that work better in it)"),
    ("remove_chromium", "Remove Chromium… (and what its sites kept)"),
    ("clear_site_data", "Clear Site Data for This Site (signs you out of it)"),
    ("clear_cache", "Clear Cache (keeps you signed in)"),
    ("clear_cache_and_cookies", "Clear Cache and Cookies… (signs you out of every site)"),
    ("clear_everything", "Clear Everything in Every Profile… (history, cookies and cache)"),
    ("sign_in_with_safari", "Sign In with Safari (for passkeys)"),
    ("bring_login_from_safari", "Bring Login from Safari"),
    ("add_password", "Add Password…"),
    ("fill_password", "Fill In Password…"),
    ("add_one_time_code", "Add One-Time Code… (to a saved login)"),
    ("set_default_browser", "Make Valerie the Default Browser"),
    ("set_default_markdown_app", "Open Markdown Files in Valerie"),
    ("open_config", "Open Config File"),
    ("reload_config", "Reload Config"),
    ("sync", "Sync Now"),
    ("set_up_sync", "Set Up Sync (sign in to GitHub)"),
    ("sync_passphrase", "Sync Passphrase (set, enter or change the one that encrypts your synced tabs, chats and passwords)"),
    ("allow_from_other_machines", "Allow Plugins from Other Machines"),
    ("new_window", "New Window"),
    ("new_private_window", "New Private Window"),
    ("keyboard_shortcuts", "Keyboard Shortcuts (all of them, as they are set now)"),
    ("report_problem", "Triage: Report a Problem… (your AI finds what went wrong, fixes your setup or files the bug for review)"),
    ("submit_issue", "Submit a Ticket / Issue… (send a bug report to GitHub with this page's address and Valerie's recent log)"),
    ("undo_customization", "Undo Last Customization (put settings back as they were before the AI changed them)"),
    ("change_history", "Change History (every change to your settings and looks; go back to any of them)"),
    ("save_settings", "Save Settings As… (keep these settings under a name to switch back to)"),
    ("switch_settings", "Switch to the Next Saved Settings"),
    ("saved_settings", "Saved Settings (save, switch between and delete sets of settings)"),
    ("show_agents", "Agents (what AI apps may do here, and what they did)"),
    ("stop_all_agents", "Stop All Agents"),
    ("let_agents_carry_on", "Let Agents Carry On (after Stop All Agents)"),
    ("task_manager", "Task Manager (what each tab uses: memory and CPU; end a runaway tab)"),
    ("play_blackjack", "Play Blackjack"),
    ("play_poker", "Play Poker"),
    ("play_baccarat", "Play Baccarat"),
    ("play_roulette", "Play Roulette"),
    ("play_slots", "Play Slots"),
    ("play_hearts", "Play Hearts"),
    ("play_spades", "Play Spades"),
    ("play_bridge", "Play Bridge"),
    ("play_german_whist", "Play German Whist"),
    ("extensions", "Extensions"),
    ("manage_extensions", "Manage Extensions (turn them on and off, add and remove them)"),
    ("quit", "Quit Valerie"),
];

/// Commands that take options, with their shapes (shared by the MCP tool description and the LLM guide).
pub const WITH_ARGS: &[(&str, &str)] = &[
    ("share_plugin", "{ name? }  (a folder in plugins/, else in extensions/; without one, the marketplace opens on yours)"),
    ("open_command_bar", "{ mode: new_tab | current }"),
    ("new_tab", "{ url?, space?, background? }"),
    ("go", "{ input, new_tab? }  (URL or search terms, like typing in the command bar)"),
    ("navigate", "{ url, tab? }"),
    ("close_tab", "{ tab? }"),
    ("close_other_tabs", "{ tab?, below? }  (Today tabs only; below: true closes just the ones listed after it)"),
    ("activate_tab", "{ tab }"),
    ("go_to_tab", "{ index }  (0-based, favorites first), or { last: true } for the last tab"),
    ("toggle_pin", "{ tab? }"),
    ("toggle_favorite", "{ tab? }"),
    ("move_tab", "{ tab, section?: pinned | kept | today, space?, folder?, index?, favorite? }"),
    ("move_items", "{ ids: [tab or folder], section?: pinned | kept | today, space?, folder?, index?, favorite? }  (moves them together, in order; folders bring their tabs)"),
    ("toggle_keep", "{ tab? }"),
    ("copy_url", "{ tab? }"),
    ("send_tab", "{ tab?, to?, x?, y? }  (opens the page on another device that syncs with this one; to: that device's name, the one heard from last if several have it; without it, the only one there is, or a menu asks. Needs sync with a passphrase)"),
    ("set_pinned_url", "{ tab? }  (a pinned/kept/favorite tab's home becomes its current page)"),
    ("reset_pinned_url", "{ tab? }  (go back to the tab's pinned page)"),
    ("rename_tab", "{ tab, title }"),
    ("new_folder", "{ name, section?: kept | pinned }  (without a name it asks the user in the command bar)"),
    ("delete_items", "{ tabs?: [tab], folders?: [folder], keep_tabs? }  (closes the tabs for good, pinned ones too; folders go with their tabs unless keep_tabs)"),
    ("switch_space", "{ index? | name? }"),
    ("new_space", "{ name? }"),
    ("open_project", "{ folder?, show? }  (a space for that project folder, with its running localhost sites and its pull request as tabs; show: false leaves the user where they are)"),
    ("rename_space", "{ name, space? }"),
    ("move_space", "{ to, name? }  (to: its new place among the spaces, 0 = first; name: default the one you're in)"),
    ("delete_space", "{ name?, confirm? }  (its tabs are archived)"),
    ("set_space_theme", "{ theme, space? }  (a theme's name; space: default the one you're in)"),
    ("split_view", "{ tab?, with? }  (show tab beside with, default the tab you're on)"),
    ("unsplit", "{ tab? }"),
    ("focus_pane", "{ direction: left | right }  (outside split view: back / forward)"),
    ("open_little_window", "{ url }"),
    ("move_to_little_window", "{ tab? }"),
    ("move_to_main_window", "{ space? }"),
    ("peek", "{ url }"),
    ("import", "{ source: arc | ardia | chrome | helium | brave | edge | vivaldi | chromium | dia | safari | firefox | zen }"),
    ("undo_import", "{ source: arc, or nothing for the newest import that isn't kept yet }"),
    ("keep_import", "{ source: arc, or nothing for the newest import }"),
    ("import_receipt", "{ source: arc, or nothing for the newest import }"),
    ("find_in_page", "{ query? }"),
    ("add_password", "{ site?, username? }  (asks for what's left, and always for the password itself; the user's command only: agents use the add_password tool)"),
    ("toggle_mute", "{ tab? }"),
    ("copy_text", "{ text }"),
    ("history_menu", "{ forward?, x?, y? }  (a menu of the tab's earlier pages, or later ones with forward: true; the back and forward buttons show it on right-click or press and hold)"),
    ("go_history", "{ steps, tab? }  (go back (negative) or forward this many pages in the tab's history)"),
    ("copy_image", "{ url }  (put the picture at this address on the clipboard; Mac)"),
    ("save_image", "{ url }  (save the picture at this address to the downloads folder)"),
    ("new_terminal", "{ folder? }  (a shell in the terminal panel; default: the open coding chat's project)"),
    ("open_terminal", "{ chat? }  (the terminal panel on a coding chat's project)"),
    ("new_chat", "{ prompt?, agent?, folder?, in_project?, background? }  (ask an agent something in a new chat; it can see and use the browser; background: true sends it to Chats and stays put)"),
    ("send_chat", "{ text, chat?, agent? }"),
    ("activate_chat", "{ chat }"),
    ("open_other_chat", "{ source, id }  (carry on a chat from another AI app in Valerie; source: claude | codex | opencode | t3)"),
    ("close_other_chat", "{ source, id }  (take another AI app's chat off the Chats list, to Closed; the app itself keeps it)"),
    ("search_chats", "{ query }  (search every chat, Valerie's and the other AI apps', in the Chats sidebar)"),
    ("toggle_chat_app", "{ app, only? }  (show or hide one app's chats in the Chats sidebar; only: true shows just that app)"),
    ("set_new_chat_agent", "{ agent }  (the agent new chats use, a name under agents.available)"),
    ("open_t3", "{ thread? }  (T3 Code's own app in a tab, signed in; thread opens that thread)"),
    ("close_chat", "{ chat? }  (it moves to the Closed list)"),
    ("move_chat", "{ chat, space }  (show the chat in that space's sidebar; space \"\" leaves it only in Chats)"),
    ("reopen_chat", "{ chat }  (from the Closed list)"),
    ("rename_chat", "{ chat, title }"),
    ("set_chat_options", "{ chat, agent?, model?, effort?: low|medium|high|max, access?: read|ask|full, plan? }"),
    ("snooze_tab", "{ tab?, until? }  (until: checks | news (a pull request on GitHub: when its checks finish, or when something happens on it) | hour | three_hours | evening | tomorrow | next_week | a length of time like 45m, 2h30m, 3 days, 1w; without it a menu asks)"),
    ("page_size", "{ tab?, size? }  (size: a name from pages.sizes such as phone, a width like 600, 600x900, or full; without it a menu asks)"),
    ("wake_tab", "{ tab }  (bring a snoozed tab back now, by its id)"),
    ("snooze_chat", "{ chat?, until: hour | three_hours | evening | tomorrow | next_week | wake | a length of time like 45m, 2h30m, 3 days, 1w }"),
    ("copy_chat_id", "{ chat? }"),
    ("ai_action", "{ name, input? }  (run one of the ai_actions from the config)"),
    ("watch_page", "{ condition? }"),
    ("new_task", "{ want?, when? }  (what to do, and when in plain words: \"every day at 8am\", \"every 5 minutes\", \"when Valerie starts\")"),
    ("run_task", "{ name }"),
    ("open_task", "{ name }"),
    ("stop_watching", "{ id }"),
    ("stop_program", "{ name }  (end what an AI app is doing here and keep it out until let_agents_carry_on)"),
    ("let_agents_carry_on", "{ name? }  (an AI app you stopped; without a name, all that stop_all_agents stopped)"),
    ("answer_program", "{ name, access: allow | read_only | refuse }  (what an AI app or script may do here)"),
    ("set_up_agent", "{ agent: claude | codex | opencode | pi | cursor | hermes }  (install if needed, then sign in)"),
    ("toggle_media", "{ tab? }  (play / pause)"),
    ("switch_layout", "{ name? }  (show this layout; no name: the next one)"),
    ("duplicate_layout", "{ name?, as? }  (copy a layout into layouts/ to edit, and show the copy)"),
    ("duplicate_window", "{ window: sidebar | command_bar | chats | terminal | little_window | answer | welcome | plugins }  (copy that window into plugins/my-windows to edit, and draw it from there)"),
    ("select_block", "{ stack, child }  (show that block of a stack in the layout on screen)"),
    ("panel_command", "{ panel, command }  (tell a panel on screen something; it hears it with valerie.on(\"command\"))"),
    ("open_panel", "{ panel, props?, x?, y?, width?, height? }  (a plugin's panel as a pop-up over the window; again closes it)"),
    ("close_panel", "{ panel }"),
    ("toggle_block", "{ id }  (show or hide a block of the layout on screen)"),
    ("resize_block", "{ id, px }  (a block's size in the layout on screen)"),
    ("skip_media", "{ seconds, tab? }  (jump the video or audio by this many seconds; negative goes back)"),
    ("run_agent", "{ name? | prompt?, agent? }"),
    ("customize", "{ request }  (have the user's AI assistant change Valerie's settings or plugins)"),
    ("new_window", "{ url? }  (a separate window for one page)"),
    ("new_private_window", "{ url? }  (a window whose cookies and storage last only while it's open; no history)"),
    ("extension_action", "{ name, options? }  (open a browser extension's popup, or its options page)"),
    ("add_extension", "{ app }  (add the Safari extension that comes with this installed app, e.g. Bitwarden, or a Chrome Web Store link or extension ID; Valerie asks before loading it)"),
    ("toggle_plugin", "{ name, on?, extension? }  (turn a plugin or browser extension on or off; without `on`, switch it; `extension: true` when a plugin has the same name)"),
    ("save_settings", "{ name? }  (keep the settings in use, the whole config.yaml, under this name; replaces one by that name; no name: asks)"),
    ("switch_settings", "{ name? }  (use these saved settings: config.yaml becomes a copy of them; no name: the next saved ones; `valerie saved-settings` lists them)"),
    ("delete_saved_settings", "{ name }  (forget these saved settings; the settings in use stay as they are)"),
    ("go_back_to_change", "{ id }  (put the settings, plugins and looks back exactly as they were at a change; `valerie changes` lists the ids; undoable the same way)"),
    ("open_page", "{ name }  (a page from the config folder's pages/, e.g. one an agent made with show_page; or downloads, history)"),
    ("plugin", "{ plugin, command, context? }  (run a plugin command by its title; context: { link?, selection?, image?, page? })"),
];

pub fn title_for(name: &str) -> String {
    CATALOG
        .iter()
        .find(|(n, _)| *n == name)
        .map(|(_, t)| t.to_string())
        .unwrap_or_else(|| name.replace('_', " "))
}
