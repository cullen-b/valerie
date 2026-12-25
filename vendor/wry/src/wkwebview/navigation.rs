use objc2::DeclaredClass;
use objc2_foundation::{NSObjectProtocol, NSString};
use objc2_web_kit::{
  WKNavigation, WKNavigationAction, WKNavigationActionPolicy, WKNavigationResponse,
  WKNavigationResponsePolicy,
};

#[cfg(target_os = "ios")]
use crate::wkwebview::ios::WKWebView::WKWebView;
#[cfg(target_os = "macos")]
use objc2_web_kit::WKWebView;

use crate::PageLoadEvent;

use super::class::wry_navigation_delegate::WryNavigationDelegate;

/// What an app hears about every web view's pages, on the main thread, with the view itself (as a WKWebView object).
pub struct PageHooks {
  /// A page (`true`) or an iframe (`false`) is about to load this address. Scripts added now run in it.
  pub navigating: fn(&objc2::runtime::AnyObject, &str, bool),
  /// A new page replaced the one before.
  pub opened: fn(&objc2::runtime::AnyObject),
  /// A page is about to send a form again to come back to its answer; `true` stops that.
  pub resubmitting: fn(&objc2::runtime::AnyObject, &str, bool) -> bool,
  /// A content rule stopped this address from loading.
  pub blocked: fn(&objc2::runtime::AnyObject, &str),
  /// A page hasn't reacted to the mouse or the keyboard for some seconds.
  pub stuck: fn(&objc2::runtime::AnyObject),
  /// A page is about to be shown or hidden, or it closes (`None`). `true`: it's left as it is.
  pub showing: fn(&objc2::runtime::AnyObject, Option<bool>) -> bool,
  /// A server answered for a page (not an iframe) with this HTTP status.
  pub answered: fn(&objc2::runtime::AnyObject, isize),
}

thread_local!(static PAGE_NAVIGATING: std::cell::Cell<bool> = const { std::cell::Cell::new(false) });

/// Inside a navigation handler: whether the page itself goes somewhere, and not an iframe in it.
pub fn is_page_navigating() -> bool {
  PAGE_NAVIGATING.get()
}

/// For a web view of another kind that shares the handler.
pub fn set_page_navigating(page: bool) {
  PAGE_NAVIGATING.set(page);
}

static PAGE_HOOKS: std::sync::OnceLock<PageHooks> = std::sync::OnceLock::new();

/// Can be set once, before the first web view.
pub fn set_page_hooks(hooks: PageHooks) {
  let _ = PAGE_HOOKS.set(hooks);
}

pub(crate) fn showing(webview: &WKWebView, on: Option<bool>) -> bool {
  PAGE_HOOKS.get().is_some_and(|h| (h.showing)(webview, on))
}

pub(crate) fn rule_performed(
  webview: &WKWebView,
  action: &objc2::runtime::AnyObject,
  url: &objc2_foundation::NSURL,
) {
  let Some(hooks) = PAGE_HOOKS.get() else { return };
  let stopped: bool = unsafe {
    let can: bool = objc2::msg_send![action, respondsToSelector: objc2::sel!(blockedLoad)];
    can && objc2::msg_send![action, blockedLoad]
  };
  if let (true, Some(url)) = (stopped, url.absoluteString()) {
    (hooks.blocked)(webview, &url.to_string());
  }
}

pub(crate) fn became_unresponsive(webview: &WKWebView) {
  if let Some(hooks) = PAGE_HOOKS.get() {
    (hooks.stuck)(webview);
  }
}

pub(crate) fn did_commit_navigation(
  this: &WryNavigationDelegate,
  webview: &WKWebView,
  _navigation: &WKNavigation,
) {
  if let Some(hooks) = PAGE_HOOKS.get() {
    (hooks.opened)(webview);
  }
  unsafe {
    // Call on_load_handler
    if let Some(on_page_load) = &this.ivars().on_page_load_handler {
      on_page_load(PageLoadEvent::Started);
    }

    // Inject scripts
    let mut pending_scripts = this.ivars().pending_scripts.lock().unwrap();
    if let Some(scripts) = &*pending_scripts {
      for script in scripts {
        webview.evaluateJavaScript_completionHandler(&NSString::from_str(script), None);
      }
      *pending_scripts = None;
    }
  }
}

pub(crate) fn did_finish_navigation(
  this: &WryNavigationDelegate,
  _webview: &WKWebView,
  _navigation: &WKNavigation,
) {
  if let Some(on_page_load) = &this.ivars().on_page_load_handler {
    on_page_load(PageLoadEvent::Finished);
  }
}

// Navigation handler
pub(crate) fn navigation_policy(
  this: &WryNavigationDelegate,
  webview: &WKWebView,
  action: &WKNavigationAction,
  handler: &block2::Block<dyn Fn(WKNavigationActionPolicy)>,
) {
  unsafe {
    // <https://developer.apple.com/documentation/webkit/wknavigationaction/shouldperformdownload>
    // Available: macOS 11.3+, iOS 14.5+
    let can_download = action.respondsToSelector(objc2::sel!(shouldPerformDownload));
    let should_download: bool = if can_download {
      action.shouldPerformDownload()
    } else {
      false
    };
    let request = action.request();
    let url = request.URL().and_then(|u| u.absoluteString()).unwrap_or_default();

    if should_download {
      let has_download_handler = this.ivars().has_download_handler;
      if has_download_handler {
        (*handler).call((WKNavigationActionPolicy::Download,));
      } else {
        (*handler).call((WKNavigationActionPolicy::Cancel,));
      }
    } else {
      // WKNavigationTypeFormResubmitted
      let kind: isize = objc2::msg_send![action, navigationType];
      if let (4, Some(hooks), Some(frame)) = (kind, PAGE_HOOKS.get(), action.targetFrame()) {
        if (hooks.resubmitting)(webview, &url.to_string(), frame.isMainFrame()) {
          return (*handler).call((WKNavigationActionPolicy::Cancel,));
        }
      }
      set_page_navigating(action.targetFrame().is_some_and(|f| f.isMainFrame()));
      let function = &this.ivars().navigation_policy_function;
      match function(url.to_string()) {
        true => {
          if let (Some(hooks), Some(frame)) = (PAGE_HOOKS.get(), action.targetFrame()) {
            (hooks.navigating)(webview, &url.to_string(), frame.isMainFrame());
          }
          (*handler).call((WKNavigationActionPolicy::Allow,))
        }
        false => (*handler).call((WKNavigationActionPolicy::Cancel,)),
      };
    }
  }
}

// Navigation handler
pub(crate) fn navigation_policy_response(
  this: &WryNavigationDelegate,
  webview: &WKWebView,
  response: &WKNavigationResponse,
  handler: &block2::Block<dyn Fn(WKNavigationResponsePolicy)>,
) {
  unsafe {
    let can_show_mime_type = response.canShowMIMEType();
    // Safari saves a "Content-Disposition: attachment" response even when it could show it (a PDF, a picture);
    // without this a hidden iframe's file (Google Sheets' File → Download) loads where no one sees it.
    let http = response
      .response()
      .downcast::<objc2_foundation::NSHTTPURLResponse>()
      .ok();
    if let (Some(hooks), Some(r), true) = (PAGE_HOOKS.get(), &http, response.isForMainFrame()) {
      (hooks.answered)(webview, r.statusCode());
    }
    let attachment = http
      .and_then(|r| r.valueForHTTPHeaderField(&NSString::from_str("Content-Disposition")))
      .is_some_and(|v| v.to_string().trim_start().to_ascii_lowercase().starts_with("attachment"));

    if !can_show_mime_type || attachment {
      let has_download_handler = this.ivars().has_download_handler;
      if has_download_handler {
        (*handler).call((WKNavigationResponsePolicy::Download,));
        return;
      }
    }

    (*handler).call((WKNavigationResponsePolicy::Allow,));
  }
}

pub(crate) fn web_content_process_did_terminate(
  this: &WryNavigationDelegate,
  _webview: &WKWebView,
) {
  if let Some(on_web_content_process_terminate) =
    &this.ivars().on_web_content_process_terminate_handler
  {
    on_web_content_process_terminate();
  }
}
