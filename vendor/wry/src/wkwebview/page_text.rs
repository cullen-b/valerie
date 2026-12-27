//! Valerie: reading what a page made, which can be anything.

use objc2::{class, msg_send, rc::Retained, runtime::AnyObject, AnyThread};
use objc2_foundation::{NSData, NSString, NSUTF8StringEncoding};

/// A page's text can hold half a character, which has no UTF-8: `NSString::to_string` can't take it.
pub fn text(s: &NSString) -> String {
  if !s.UTF8String().is_null() {
    return s.to_string();
  }
  let length: usize = unsafe { msg_send![s, length] };
  let units: Vec<u16> = (0..length)
    .map(|i| unsafe { msg_send![s, characterAtIndex: i] })
    .collect();
  String::from_utf16_lossy(&units)
}

/// A script's answer as JSON, "" for one that JSON can't hold. The page can make it anything, also a date or half a character.
pub fn json(value: &AnyObject) -> String {
  unsafe {
    let list: Retained<AnyObject> = msg_send![class!(NSArray), arrayWithObject: value];
    let fits: bool = msg_send![class!(NSJSONSerialization), isValidJSONObject: &*list];
    if !fits {
      return String::new();
    }
    let write = |value: &AnyObject| -> Option<String> {
      const FRAGMENTS_ALLOWED: usize = 1 << 2;
      let nowhere: *mut *mut AnyObject = std::ptr::null_mut();
      let data: Option<Retained<NSData>> = msg_send![class!(NSJSONSerialization), dataWithJSONObject: value, options: FRAGMENTS_ALLOWED, error: nowhere];
      NSString::initWithData_encoding(NSString::alloc(), &*data?, NSUTF8StringEncoding).map(|s| s.to_string())
    };
    write(value)
      .or_else(|| write(&NSString::from_str(&text(value.downcast_ref::<NSString>()?))))
      .unwrap_or_default()
  }
}
