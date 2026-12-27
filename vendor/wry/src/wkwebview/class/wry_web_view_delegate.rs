// Copyright 2020-2024 Tauri Programme within The Commons Conservancy
// SPDX-License-Identifier: Apache-2.0
// SPDX-License-Identifier: MIT

use std::{ffi::CStr, panic::AssertUnwindSafe};

use http::Request;
use objc2::{
  define_class, msg_send,
  rc::Retained,
  runtime::{AnyObject, NSObject, ProtocolObject},
  DeclaredClass, MainThreadOnly,
};
use objc2_foundation::{ns_string, MainThreadMarker, NSObjectProtocol, NSString, NSURLRequest};
use objc2_web_kit::{WKFrameInfo, WKScriptMessage, WKScriptMessageHandler, WKUserContentController};

pub const IPC_MESSAGE_HANDLER_NAME: &str = "ipc";

pub struct WryWebViewDelegateIvars {
  pub controller: Retained<WKUserContentController>,
  pub ipc_handler: Box<dyn Fn(Request<String>)>,
}

define_class!(
  #[unsafe(super(NSObject))]
  #[thread_kind = MainThreadOnly]
  #[ivars = WryWebViewDelegateIvars]
  pub struct WryWebViewDelegate;

  unsafe impl NSObjectProtocol for WryWebViewDelegate {}

  unsafe impl WKScriptMessageHandler for WryWebViewDelegate {
    // Function for ipc handler
    #[unsafe(method(userContentController:didReceiveScriptMessage:))]
    fn did_receive(
      this: &WryWebViewDelegate,
      _controller: &WKUserContentController,
      msg: &WKScriptMessage,
    ) {
      // Safety: objc runtime calls are unsafe
      unsafe {
        #[cfg(feature = "tracing")]
        let _span = tracing::info_span!(parent: None, "wry::ipc::handle").entered();

        let ipc_handler = &this.ivars().ipc_handler;
        // Valerie: any page can send `undefined` (no body), and a panic in here ends the app.
        let body: Option<Retained<AnyObject>> = msg_send![msg, body];
        if let Some(Ok(body)) = body.map(|b| b.downcast::<NSString>()) {
          let js = crate::wkwebview::text(&body);

          let frame_info: Option<Retained<WKFrameInfo>> = msg_send![msg, frameInfo];
          let Some(frame_info) = frame_info else { return };
          let request: Option<Retained<NSURLRequest>> = msg_send![&*frame_info, request];
          // Valerie: an empty frame's request can come without an address.
          let absolute_url = request.and_then(|r| r.URL()).and_then(|u| u.absoluteString()).unwrap_or_default();
          let url_utf8 = absolute_url.UTF8String();
          if url_utf8.is_null() {
            return;
          }

          if let Ok(url) = CStr::from_ptr(url_utf8).to_str() {
            // Valerie: a pop-up shares its opener's handler, so say which web view sent this.
            let mut builder = Request::builder().uri(url);
            if let Some(view) = msg.webView() {
              builder = builder.header("valerie-view", Retained::as_ptr(&view) as usize);
            }
            // Valerie: and which frame, when it wasn't the page itself (alive only while the handler runs).
            if !frame_info.isMainFrame() {
              builder = builder.header("valerie-frame", Retained::as_ptr(&frame_info) as usize);
            }
            if let Ok(r) = builder.body(js) {
              ipc_handler(r);
            } else {
              #[cfg(feature = "tracing")]
              tracing::warn!("WebView received invalid IPC request");
            }
            return;
          }
        }

        #[cfg(feature = "tracing")]
        tracing::warn!("WebView received invalid IPC call.");
      }
    }
  }
);

impl WryWebViewDelegate {
  pub fn new(
    controller: Retained<WKUserContentController>,
    ipc_handler: Box<dyn Fn(Request<String>)>,
    mtm: MainThreadMarker,
  ) -> Retained<Self> {
    let delegate = mtm
      .alloc::<WryWebViewDelegate>()
      .set_ivars(WryWebViewDelegateIvars {
        ipc_handler,
        controller,
      });

    let delegate: Retained<Self> = unsafe { msg_send![super(delegate), init] };

    let proto_delegate = ProtocolObject::from_ref(&*delegate);
    unsafe {
      // this will increase the retain count of the delegate
      let _res = objc2::exception::catch(AssertUnwindSafe(|| {
        delegate
          .ivars()
          .controller
          .addScriptMessageHandler_name(proto_delegate, ns_string!(IPC_MESSAGE_HANDLER_NAME));
      }));
    }

    delegate
  }
}
