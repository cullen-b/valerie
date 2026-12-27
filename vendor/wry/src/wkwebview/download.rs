use std::{env::current_dir, ptr::null_mut};

use objc2::{rc::Retained, runtime::ProtocolObject, DeclaredClass};
use objc2_foundation::{NSData, NSError, NSString, NSURLResponse, NSURL};
use objc2_web_kit::{WKDownload, WKNavigationAction, WKNavigationResponse};

#[cfg(target_os = "ios")]
use crate::wkwebview::ios::WKWebView::WKWebView;
#[cfg(target_os = "macos")]
use objc2_web_kit::WKWebView;

use super::class::{
  wry_download_delegate::WryDownloadDelegate, wry_navigation_delegate::WryNavigationDelegate,
};

thread_local! {
  /// WebKit holds a download's delegate weakly, and the page that started it may close first: each stays here until its
  /// download has ended.
  static UNDER_WAY: std::cell::RefCell<Vec<(usize, Retained<WryDownloadDelegate>)>> = const { std::cell::RefCell::new(Vec::new()) };
}

unsafe fn follow(download: &WKDownload, delegate: &Retained<WryDownloadDelegate>) {
  let proto_delegate = ProtocolObject::from_ref(&**delegate);
  download.setDelegate(Some(proto_delegate));
  UNDER_WAY.with_borrow_mut(|u| u.push((download as *const _ as usize, delegate.clone())));
}

fn ended(download: &WKDownload) -> Option<Retained<WryDownloadDelegate>> {
  let id = download as *const _ as usize;
  UNDER_WAY.with_borrow_mut(|u| u.iter().position(|(d, _)| *d == id).map(|i| u.swap_remove(i).1))
}

/// The address a download came from; empty if WebKit doesn't say.
unsafe fn address(download: &WKDownload) -> String {
  let url = download.originalRequest().and_then(|r| r.URL()).and_then(|u| u.absoluteString());
  url.map(|u| u.to_string()).unwrap_or_default()
}

// Download action handler
pub(crate) fn navigation_download_action(
  this: &WryNavigationDelegate,
  _webview: &WKWebView,
  _action: &WKNavigationAction,
  download: &WKDownload,
) {
  unsafe {
    if let Some(delegate) = &this.ivars().download_delegate {
      follow(download, delegate);
    }
  }
}

// Download response handler
pub(crate) fn navigation_download_response(
  this: &WryNavigationDelegate,
  _webview: &WKWebView,
  _response: &WKNavigationResponse,
  download: &WKDownload,
) {
  unsafe {
    if let Some(delegate) = &this.ivars().download_delegate {
      follow(download, delegate);
    }
  }
}

pub(crate) fn download_policy(
  this: &WryDownloadDelegate,
  download: &WKDownload,
  _response: &NSURLResponse,
  suggested_filename: &NSString,
  completion_handler: &block2::Block<dyn Fn(*const NSURL)>,
) {
  unsafe {
    let url = address(download);
    let suggested_filename = super::text(suggested_filename);
    let mut download_destination =
      dirs::download_dir().unwrap_or_else(|| current_dir().unwrap_or_default());

    download_destination.push(&suggested_filename);

    let (suggested_filename, ext) = suggested_filename
      .split_once('.')
      .map(|(base, ext)| (base, format!(".{ext}")))
      .unwrap_or((&suggested_filename, "".to_string()));

    // WebView2 does not overwrite files but appends numbers
    let mut counter = 1;
    while download_destination.exists() {
      download_destination.set_file_name(format!("{suggested_filename} ({counter}){ext}"));
      counter += 1;
    }

    let started_fn = &this.ivars().started;
    if let Some(started_fn) = started_fn {
      match started_fn(url, &mut download_destination) {
        true => {
          let path = NSString::from_str(&download_destination.display().to_string());
          let ns_url = NSURL::fileURLWithPath_isDirectory(&path, false);
          (*completion_handler).call((Retained::as_ptr(&ns_url),))
        }
        false => (*completion_handler).call((null_mut(),)),
      };
    } else {
      #[cfg(feature = "tracing")]
      tracing::warn!("WebView instance is dropped! This navigation handler shouldn't be called.");
      (*completion_handler).call((null_mut(),));
    }
  }
}

pub(crate) fn download_did_finish(this: &WryDownloadDelegate, download: &WKDownload) {
  let _until_done = ended(download);
  unsafe {
    let url = address(download);
    if let Some(completed_fn) = this.ivars().completed.clone() {
      completed_fn(url, None, true);
    }
  }
}

pub(crate) fn download_did_fail(
  this: &WryDownloadDelegate,
  download: &WKDownload,
  error: &NSError,
  _resume_data: &NSData,
) {
  let _until_done = ended(download);
  unsafe {
    #[cfg(debug_assertions)]
    {
      let description = error.localizedDescription().to_string();
      eprintln!("Download failed with error: {description}");
    }

    let url = address(download);
    if let Some(completed_fn) = this.ivars().completed.clone() {
      completed_fn(url, None, false);
    }
  }
}
