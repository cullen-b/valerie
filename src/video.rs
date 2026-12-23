//! A video of a tab while an agent works in it (the record_video tool, `valerie record`): proof that a change works.
//! Each frame is WebKit's own picture of the page, so hidden tabs record too and nothing on the user's screen is
//! filmed. The address goes above the page and the step being done below it, drawn into the video and never into the page.
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

/// How long the pointer takes to reach a control.
pub const GLIDE: Duration = Duration::from_millis(350);
/// How long each step stays in view before the next one.
pub const HOLD: Duration = Duration::from_millis(650);
#[cfg(target_os = "macos")]
const RIPPLE: f64 = 0.45;
/// Time between frames.
pub const EVERY: Duration = Duration::from_millis(50);

/// What the tools say about the step under way.
#[derive(Clone, Default)]
struct Step {
    words: String,
    /// In the page's CSS pixels.
    from: Option<(f64, f64)>,
    to: Option<(f64, f64)>,
    moved: Option<Instant>,
    pressed: Option<Instant>,
}

static STEPS: Mutex<BTreeMap<u64, Step>> = Mutex::new(BTreeMap::new());
/// So every tool call can ask at no cost.
static ANY: AtomicBool = AtomicBool::new(false);

fn steps() -> MutexGuard<'static, BTreeMap<u64, Step>> {
    STEPS.lock().unwrap_or_else(|e| e.into_inner())
}

pub fn any() -> bool {
    ANY.load(Ordering::Relaxed)
}

pub fn on(tab: u64) -> bool {
    any() && steps().contains_key(&tab)
}

fn begin(tab: u64) {
    let mut s = steps();
    s.insert(tab, Step::default());
    ANY.store(true, Ordering::Relaxed);
}

fn end(tab: u64) {
    let mut s = steps();
    s.remove(&tab);
    ANY.store(!s.is_empty(), Ordering::Relaxed);
}

/// The words under the page from now on.
pub fn say(tab: u64, words: &str) {
    if let Some(s) = steps().get_mut(&tab) {
        s.words = words.split_whitespace().collect::<Vec<_>>().join(" ");
    }
}

/// Send the pointer to a spot (it takes `GLIDE`).
pub fn point(tab: u64, x: f64, y: f64) {
    if let Some(s) = steps().get_mut(&tab) {
        s.from = s.to.or(Some((x, y)));
        s.to = Some((x, y));
        s.moved = Some(Instant::now());
    }
}

/// A click where the pointer is.
pub fn press(tab: u64) {
    if let Some(s) = steps().get_mut(&tab) {
        s.pressed = Some(Instant::now());
    }
}

/// Where the pointer is `t` of the way (0 to 1): it starts and stops gently.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn between(from: (f64, f64), to: (f64, f64), t: f64) -> (f64, f64) {
    let t = t.clamp(0.0, 1.0);
    let k = t * t * (3.0 - 2.0 * t);
    (from.0 + (to.0 - from.0) * k, from.1 + (to.1 - from.1) * k)
}

/// An address as the video shows it: no `https://`, and no `?…` or `#…`, which can hold keys.
pub fn address(url: &str) -> String {
    let Ok(u) = url::Url::parse(url) else { return String::new() };
    match (u.scheme(), u.host_str()) {
        ("http" | "https", Some(host)) => {
            let port = u.port().map(|p| format!(":{p}")).unwrap_or_default();
            format!("{host}{port}{}", u.path().trim_end_matches('/'))
        }
        ("file", _) => u.path_segments().and_then(|mut s| s.next_back()).unwrap_or("").to_string(),
        _ => String::new(),
    }
}

/// The video's measures for a page `view` points big: (width, bar above, page height, bar below), all even numbers,
/// because H.264 takes no odd ones.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn measures(view: (f64, f64), width: f64, bars: bool) -> (usize, usize, usize, usize) {
    let even = |n: f64| ((n / 2.0).round() as usize).max(1) * 2;
    let w = width.clamp(320.0, 1920.0);
    let page = (view.1 * w / view.0.max(1.0)).clamp(100.0, 2160.0);
    let s = (w / 1280.0).max(0.6);
    if bars { (even(w), even(34.0 * s), even(page), even(46.0 * s)) } else { (even(w), 0, even(page), 0) }
}

#[cfg(target_os = "macos")]
pub use mac::Recorder;

#[cfg(target_os = "macos")]
mod mac {
    use super::*;
    use objc2::encode::{Encode, Encoding, RefEncode};
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2::{class, msg_send};
    use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
    use serde_json::{json, Value};
    use std::cell::RefCell;
    use std::ffi::c_void;
    use std::path::{Path, PathBuf};
    use std::rc::Rc;
    use std::sync::Arc;

    macro_rules! opaque {
        ($name:ident, $enc:literal) => {
            #[repr(C)]
            struct $name {
                _p: [u8; 0],
            }
            unsafe impl RefEncode for $name {
                const ENCODING_REF: Encoding = Encoding::Pointer(&Encoding::Struct($enc, &[]));
            }
        };
    }
    opaque!(CGImage, "CGImage");
    opaque!(CGContext, "CGContext");
    opaque!(CVBuffer, "__CVBuffer");
    opaque!(CVPool, "__CVPixelBufferPool");

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CMTime {
        value: i64,
        timescale: i32,
        flags: u32,
        epoch: i64,
    }
    unsafe impl Encode for CMTime {
        const ENCODING: Encoding = Encoding::Struct("?", &[i64::ENCODING, i32::ENCODING, u32::ENCODING, i64::ENCODING]);
    }
    fn at(seconds: f64) -> CMTime {
        CMTime { value: (seconds * 1000.0).round() as i64, timescale: 1000, flags: 1, epoch: 0 }
    }

    #[link(name = "AVFoundation", kind = "framework")]
    extern "C" {
        static AVFileTypeMPEG4: *const NSString;
        static AVMediaTypeVideo: *const NSString;
        static AVVideoCodecKey: *const NSString;
        static AVVideoCodecTypeH264: *const NSString;
        static AVVideoWidthKey: *const NSString;
        static AVVideoHeightKey: *const NSString;
        static AVVideoCompressionPropertiesKey: *const NSString;
        static AVVideoAverageBitRateKey: *const NSString;
        static AVVideoMaxKeyFrameIntervalDurationKey: *const NSString;
        static AVVideoColorPropertiesKey: *const NSString;
        static AVVideoColorPrimariesKey: *const NSString;
        static AVVideoColorPrimaries_ITU_R_709_2: *const NSString;
        static AVVideoTransferFunctionKey: *const NSString;
        static AVVideoTransferFunction_ITU_R_709_2: *const NSString;
        static AVVideoYCbCrMatrixKey: *const NSString;
        static AVVideoYCbCrMatrix_ITU_R_709_2: *const NSString;
    }
    #[link(name = "CoreMedia", kind = "framework")]
    extern "C" {}
    #[link(name = "CoreVideo", kind = "framework")]
    extern "C" {
        static kCVPixelBufferPixelFormatTypeKey: *const NSString;
        static kCVPixelBufferWidthKey: *const NSString;
        static kCVPixelBufferHeightKey: *const NSString;
        fn CVPixelBufferPoolCreatePixelBuffer(allocator: *const c_void, pool: *mut CVPool, out: *mut *mut CVBuffer) -> i32;
        fn CVPixelBufferLockBaseAddress(b: *mut CVBuffer, flags: u64) -> i32;
        fn CVPixelBufferUnlockBaseAddress(b: *mut CVBuffer, flags: u64) -> i32;
        fn CVPixelBufferGetBaseAddress(b: *mut CVBuffer) -> *mut c_void;
        fn CVPixelBufferGetBytesPerRow(b: *mut CVBuffer) -> usize;
        fn CVPixelBufferRelease(b: *mut CVBuffer);
    }
    #[link(name = "CoreGraphics", kind = "framework")]
    extern "C" {
        static kCGColorSpaceSRGB: *const c_void;
        fn CGColorSpaceCreateWithName(name: *const c_void) -> *mut c_void;
        fn CGColorSpaceRelease(s: *mut c_void);
        fn CGBitmapContextCreate(data: *mut c_void, w: usize, h: usize, bits: usize, row: usize, space: *mut c_void, info: u32) -> *mut CGContext;
        fn CGContextRelease(c: *mut CGContext);
        fn CGContextSetRGBFillColor(c: *mut CGContext, r: f64, g: f64, b: f64, a: f64);
        fn CGContextSetRGBStrokeColor(c: *mut CGContext, r: f64, g: f64, b: f64, a: f64);
        fn CGContextSetLineWidth(c: *mut CGContext, w: f64);
        fn CGContextFillRect(c: *mut CGContext, r: NSRect);
        fn CGContextStrokeEllipseInRect(c: *mut CGContext, r: NSRect);
        fn CGContextFillEllipseInRect(c: *mut CGContext, r: NSRect);
        fn CGContextDrawImage(c: *mut CGContext, r: NSRect, image: *mut CGImage);
        fn CGContextSetInterpolationQuality(c: *mut CGContext, q: i32);
        fn CGContextBeginPath(c: *mut CGContext);
        fn CGContextMoveToPoint(c: *mut CGContext, x: f64, y: f64);
        fn CGContextAddLineToPoint(c: *mut CGContext, x: f64, y: f64);
        fn CGContextClosePath(c: *mut CGContext);
        /// 3: fill and stroke.
        fn CGContextDrawPath(c: *mut CGContext, mode: i32);
        fn CGContextSetLineJoin(c: *mut CGContext, join: i32);
    }

    const BGRA: u32 = 0x4247_5241;
    /// Premultiplied alpha first, little-endian: BGRA in memory.
    const BITMAP: u32 = 2 | (2 << 12);

    fn rect(x: f64, y: f64, w: f64, h: f64) -> NSRect {
        NSRect::new(NSPoint::new(x, y), NSSize::new(w, h))
    }

    unsafe fn number(n: f64) -> *mut AnyObject {
        msg_send![class!(NSNumber), numberWithDouble: n]
    }

    /// A dictionary of these keys and values (autoreleased).
    unsafe fn dict(pairs: &[(*const NSString, *mut AnyObject)]) -> *mut AnyObject {
        let d: *mut AnyObject = msg_send![class!(NSMutableDictionary), dictionary];
        for (k, v) in pairs {
            let _: () = msg_send![d, setObject: *v, forKey: *k as *mut AnyObject];
        }
        d
    }

    type Done = Box<dyn FnOnce(Result<Value, String>) + Send>;

    /// The file being written, and what goes around each picture of the page.
    pub(super) struct Film {
        writer: Retained<AnyObject>,
        input: Retained<AnyObject>,
        adaptor: Retained<AnyObject>,
        size: (usize, usize, usize, usize),
        path: PathBuf,
        /// The last frame, held for a moment at the end.
        last: *mut CVBuffer,
        last_at: f64,
        frames: usize,
    }

    impl Drop for Film {
        fn drop(&mut self) {
            unsafe { CVPixelBufferRelease(self.last) };
        }
    }

    /// What one frame shows besides the page.
    pub(super) struct Around<'a> {
        pub address: &'a str,
        pub words: &'a str,
        pub seconds: f64,
        /// In points of the page, from its top left.
        pub pointer: Option<(f64, f64)>,
        /// Seconds since the last click.
        pub pressed: Option<f64>,
        /// The page's size in points.
        pub view: (f64, f64),
    }

    impl Film {
        pub(super) fn new(path: &Path, size: (usize, usize, usize, usize)) -> Result<Self, String> {
            let (w, h) = (size.0, size.1 + size.2 + size.3);
            unsafe {
                let file = NSString::from_str(&path.to_string_lossy());
                let url: *mut AnyObject = msg_send![class!(NSURL), fileURLWithPath: &*file];
                let mut error: *mut AnyObject = std::ptr::null_mut();
                let writer: Option<Retained<AnyObject>> = msg_send![class!(AVAssetWriter), assetWriterWithURL: url, fileType: AVFileTypeMPEG4, error: &mut error];
                let writer = writer.ok_or_else(|| format!("couldn't start the video: {}", words(error)))?;
                // Text on a page needs more than a film does, and a page that stands still costs next to nothing.
                let rate = (w * h) as f64 * 5.0;
                let compression = dict(&[(AVVideoAverageBitRateKey, number(rate)), (AVVideoMaxKeyFrameIntervalDurationKey, number(4.0))]);
                let color = dict(&[
                    (AVVideoColorPrimariesKey, AVVideoColorPrimaries_ITU_R_709_2 as *mut AnyObject),
                    (AVVideoTransferFunctionKey, AVVideoTransferFunction_ITU_R_709_2 as *mut AnyObject),
                    (AVVideoYCbCrMatrixKey, AVVideoYCbCrMatrix_ITU_R_709_2 as *mut AnyObject),
                ]);
                let settings = dict(&[
                    (AVVideoCodecKey, AVVideoCodecTypeH264 as *mut AnyObject),
                    (AVVideoWidthKey, number(w as f64)),
                    (AVVideoHeightKey, number(h as f64)),
                    (AVVideoCompressionPropertiesKey, compression),
                    (AVVideoColorPropertiesKey, color),
                ]);
                let input: Option<Retained<AnyObject>> = msg_send![class!(AVAssetWriterInput), assetWriterInputWithMediaType: AVMediaTypeVideo, outputSettings: settings];
                let input = input.ok_or("couldn't set up the video")?;
                let _: () = msg_send![&*input, setExpectsMediaDataInRealTime: true];
                let pixels = dict(&[
                    (kCVPixelBufferPixelFormatTypeKey, number(BGRA as f64)),
                    (kCVPixelBufferWidthKey, number(w as f64)),
                    (kCVPixelBufferHeightKey, number(h as f64)),
                ]);
                let adaptor: Option<Retained<AnyObject>> = msg_send![class!(AVAssetWriterInputPixelBufferAdaptor),
                    assetWriterInputPixelBufferAdaptorWithAssetWriterInput: &*input, sourcePixelBufferAttributes: pixels];
                let adaptor = adaptor.ok_or("couldn't set up the video")?;
                let _: () = msg_send![&*writer, addInput: &*input];
                let started: bool = msg_send![&*writer, startWriting];
                if !started {
                    let error: *mut AnyObject = msg_send![&*writer, error];
                    return Err(format!("couldn't start the video: {}", words(error)));
                }
                let _: () = msg_send![&*writer, startSessionAtSourceTime: at(0.0)];
                Ok(Self { writer, input, adaptor, size, path: path.to_path_buf(), last: std::ptr::null_mut(), last_at: -1.0, frames: 0 })
            }
        }

        fn append(&mut self, buffer: *mut CVBuffer, seconds: f64) -> bool {
            unsafe {
                let ready: bool = msg_send![&*self.input, isReadyForMoreMediaData];
                // Two frames can't share a moment.
                if !ready || seconds < self.last_at + 0.002 {
                    return false;
                }
                let took: bool = msg_send![&*self.adaptor, appendPixelBuffer: buffer, withPresentationTime: at(seconds)];
                if took {
                    self.last_at = seconds;
                    self.frames += 1;
                }
                took
            }
        }

        /// One frame: `image` (an NSImage) of the page, with what's around it.
        pub(super) fn frame(&mut self, image: *mut AnyObject, a: &Around) -> bool {
            let (w, top, page, bottom) = self.size;
            unsafe {
                let null: *mut AnyObject = std::ptr::null_mut();
                let cg: *mut CGImage = msg_send![image, CGImageForProposedRect: std::ptr::null_mut::<NSRect>(), context: null, hints: null];
                let pool: *mut CVPool = msg_send![&*self.adaptor, pixelBufferPool];
                if cg.is_null() || pool.is_null() {
                    return false;
                }
                let mut buffer: *mut CVBuffer = std::ptr::null_mut();
                if CVPixelBufferPoolCreatePixelBuffer(std::ptr::null(), pool, &mut buffer) != 0 || buffer.is_null() {
                    return false;
                }
                CVPixelBufferLockBaseAddress(buffer, 0);
                let space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
                let c = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(buffer), w, top + page + bottom, 8, CVPixelBufferGetBytesPerRow(buffer), space, BITMAP);
                CGColorSpaceRelease(space);
                if !c.is_null() {
                    self.draw(c, cg, a);
                    CGContextRelease(c);
                }
                CVPixelBufferUnlockBaseAddress(buffer, 0);
                if c.is_null() || !self.append(buffer, a.seconds) {
                    CVPixelBufferRelease(buffer);
                    return false;
                }
                CVPixelBufferRelease(std::mem::replace(&mut self.last, buffer));
                true
            }
        }

        unsafe fn draw(&self, c: *mut CGContext, page: *mut CGImage, a: &Around) {
            let (w, top, h, bottom) = (self.size.0 as f64, self.size.1 as f64, self.size.2 as f64, self.size.3 as f64);
            CGContextSetRGBFillColor(c, 0.09, 0.09, 0.10, 1.0);
            CGContextFillRect(c, rect(0.0, 0.0, w, top + h + bottom));
            // The page fills its place unless the tab changed shape since the start.
            let k = (w / a.view.0.max(1.0)).min(h / a.view.1.max(1.0));
            let (pw, ph) = (a.view.0 * k, a.view.1 * k);
            let (px, py) = (((w - pw) / 2.0).max(0.0), ((h - ph) / 2.0).max(0.0));
            CGContextSetInterpolationQuality(c, 3);
            CGContextDrawImage(c, rect(px, bottom + h - py - ph, pw, ph), page);
            let s = (w / 1280.0).max(0.6);
            if let Some((x, y)) = a.pointer {
                // Quartz counts from the bottom.
                let (x, y) = (px + x * k, bottom + h - py - y * k);
                if let Some(t) = a.pressed.filter(|t| *t < RIPPLE).map(|t| t / RIPPLE) {
                    let r = (6.0 + 20.0 * t) * s;
                    CGContextSetRGBFillColor(c, 0.15, 0.45, 1.0, 0.25 * (1.0 - t));
                    CGContextFillEllipseInRect(c, rect(x - r, y - r, 2.0 * r, 2.0 * r));
                    CGContextSetRGBStrokeColor(c, 0.15, 0.45, 1.0, 1.0 - t);
                    CGContextSetLineWidth(c, 2.5 * s);
                    CGContextStrokeEllipseInRect(c, rect(x - r, y - r, 2.0 * r, 2.0 * r));
                }
                const ARROW: [(f64, f64); 7] = [(0.0, 0.0), (0.0, 16.5), (3.8, 12.9), (6.5, 19.2), (9.3, 18.0), (6.7, 11.9), (11.8, 11.9)];
                CGContextBeginPath(c);
                for (i, (dx, dy)) in ARROW.iter().enumerate() {
                    let (ax, ay) = (x + dx * 1.35 * s, y - dy * 1.35 * s);
                    if i == 0 { CGContextMoveToPoint(c, ax, ay) } else { CGContextAddLineToPoint(c, ax, ay) }
                }
                CGContextClosePath(c);
                CGContextSetRGBFillColor(c, 0.0, 0.0, 0.0, 1.0);
                CGContextSetRGBStrokeColor(c, 1.0, 1.0, 1.0, 1.0);
                CGContextSetLineWidth(c, 1.8 * s);
                CGContextSetLineJoin(c, 1);
                CGContextDrawPath(c, 3);
            }
            if bottom > 0.0 {
                // Over the pointer, which may hang over the page's edge.
                CGContextSetRGBFillColor(c, 0.09, 0.09, 0.10, 1.0);
                CGContextFillRect(c, rect(0.0, 0.0, w, bottom));
                CGContextFillRect(c, rect(0.0, bottom + h, w, top));
                let _: () = msg_send![class!(NSGraphicsContext), saveGraphicsState];
                let g: *mut AnyObject = msg_send![class!(NSGraphicsContext), graphicsContextWithCGContext: c, flipped: false];
                let _: () = msg_send![class!(NSGraphicsContext), setCurrentContext: g];
                let clock = format!("{}:{:02}", a.seconds as u64 / 60, a.seconds as u64 % 60);
                let (pad, side) = (16.0 * s, 70.0 * s);
                text(a.address, 14.0 * s, false, 0.68, rect(pad, bottom + h, w - 2.0 * pad, top), 0);
                text(a.words, 18.0 * s, true, 1.0, rect(pad, 0.0, w - 2.0 * pad - side, bottom), 0);
                text(&clock, 14.0 * s, false, 0.68, rect(w - pad - side, 0.0, side, bottom), 2);
                let _: () = msg_send![class!(NSGraphicsContext), restoreGraphicsState];
            }
        }

        /// Close the file, with the last frame held for a moment. `done` gets what was made, on another thread.
        pub(super) fn finish(mut self, seconds: f64, done: Done) {
            let end = seconds.max(self.last_at) + 1.2;
            if !self.last.is_null() {
                let last = self.last;
                self.append(last, end - 0.1);
            }
            let (frames, size) = (self.frames, (self.size.0, self.size.1 + self.size.2 + self.size.3));
            unsafe {
                let _: () = msg_send![&*self.input, markAsFinished];
                if frames == 0 {
                    let _: () = msg_send![&*self.writer, cancelWriting];
                    let _ = std::fs::remove_file(&self.path);
                    return done(Err("the page never gave a picture, so there's no video (is the tab loaded?)".into()));
                }
                let _: () = msg_send![&*self.writer, endSessionAtSourceTime: at(end)];
                struct Shared(Retained<AnyObject>);
                // AVAssetWriter may be asked how it went from any thread once it has finished.
                unsafe impl Send for Shared {}
                let writer = Shared(self.writer.clone());
                let path = self.path.clone();
                let done = Mutex::new(Some((writer, done)));
                let block = block2::RcBlock::new(move || {
                    let Some((writer, done)) = done.lock().unwrap_or_else(|e| e.into_inner()).take() else { return };
                    let status: isize = msg_send![&*writer.0, status];
                    // AVAssetWriterStatusCompleted
                    done(if status == 2 {
                        Ok(json!({ "file": path.to_string_lossy(), "seconds": (end * 10.0).round() / 10.0, "frames": frames, "width": size.0, "height": size.1 }))
                    } else {
                        let error: *mut AnyObject = msg_send![&*writer.0, error];
                        Err(format!("couldn't finish the video: {}", words(error)))
                    });
                });
                let _: () = msg_send![&*self.writer, finishWritingWithCompletionHandler: &*block];
            }
        }
    }

    unsafe fn words(error: *mut AnyObject) -> String {
        if error.is_null() {
            return "no reason given".into();
        }
        let s: Option<Retained<NSString>> = msg_send![error, localizedDescription];
        s.map(|s| s.to_string()).unwrap_or_default()
    }

    /// One line of words in the middle of `r`'s height, cut off with … if it's too long. `align`: 0 left, 2 right.
    unsafe fn text(words: &str, size: f64, bold: bool, white: f64, r: NSRect, align: usize) {
        if words.is_empty() {
            return;
        }
        // NSFontWeightMedium / NSFontWeightRegular
        let font: *mut AnyObject = msg_send![class!(NSFont), monospacedDigitSystemFontOfSize: size, weight: if bold { 0.23f64 } else { 0.0 }];
        let color: *mut AnyObject = msg_send![class!(NSColor), colorWithSRGBRed: white, green: white, blue: white, alpha: 1.0f64];
        let style: Retained<AnyObject> = msg_send![class!(NSMutableParagraphStyle), new];
        // NSTextAlignment on macOS: 0 left, 1 center, 2 right. NSLineBreakByTruncatingTail: 4.
        let _: () = msg_send![&*style, setAlignment: align as isize];
        let _: () = msg_send![&*style, setLineBreakMode: 4usize];
        let attrs = dict(&[
            (&*NSString::from_str("NSFont") as *const NSString, font),
            (&*NSString::from_str("NSColor") as *const NSString, color),
            (&*NSString::from_str("NSParagraphStyle") as *const NSString, Retained::as_ptr(&style) as *mut AnyObject),
        ]);
        let s = NSString::from_str(words);
        let drawn: NSSize = msg_send![&*s, sizeWithAttributes: attrs];
        let line = drawn.height.ceil();
        let _: () = msg_send![&*s, drawInRect: rect(r.origin.x, r.origin.y + (r.size.height - line) / 2.0, r.size.width, line), withAttributes: attrs];
    }

    struct Inner {
        film: Option<Film>,
        busy: bool,
        /// Waiting for the last frame, then the file.
        closing: Option<Done>,
    }

    /// One tab's recording. Lives on the main thread.
    pub struct Recorder {
        tab: u64,
        start: Instant,
        limit: Duration,
        inner: Rc<RefCell<Inner>>,
        ticking: Arc<AtomicBool>,
        /// How it went, if it ended by itself (the time limit, the tab closed).
        ended: Arc<Mutex<Option<Result<Value, String>>>>,
        over: bool,
        /// Who asked for it: it ends when the user stops that program.
        pub by: Option<String>,
    }

    fn view_size(view: *mut AnyObject) -> (f64, f64) {
        let b: NSRect = unsafe { msg_send![view, bounds] };
        (b.size.width, b.size.height)
    }

    impl Recorder {
        /// Start filming `view`; `tick` is called from another thread whenever a frame is due.
        pub fn start(tab: u64, view: &impl crate::platform::PageView, width: f64, bars: bool, limit: Duration, by: Option<String>, tick: impl Fn() + Send + 'static) -> Result<Self, String> {
            let size = view_size(view.raw());
            if size.0 < 50.0 || size.1 < 50.0 {
                return Err("the tab's page has no size yet; wait for it to load and start again".into());
            }
            let name = format!("valerie-video-{}-{tab}-{}.mp4", std::process::id(), crate::state::now());
            let film = Film::new(&std::env::temp_dir().join(name), measures(size, width, bars))?;
            super::begin(tab);
            let ticking = Arc::new(AtomicBool::new(true));
            let go = ticking.clone();
            std::thread::spawn(move || while go.load(Ordering::Relaxed) {
                tick();
                std::thread::sleep(EVERY);
            });
            Ok(Self { tab, start: Instant::now(), limit, inner: Rc::new(RefCell::new(Inner { film: Some(film), busy: false, closing: None })), ticking, ended: Default::default(), over: false, by })
        }

        /// Take a frame, unless the last one is still on its way. False once the recording is over.
        pub fn frame(&mut self, view: &impl crate::platform::PageView, url: &str) {
            if self.over {
                return;
            }
            if self.start.elapsed() > self.limit {
                return self.end_early(Some(view), url);
            }
            self.shoot(view.raw(), url);
        }

        fn shoot(&self, view: *mut AnyObject, url: &str) {
            if std::mem::replace(&mut self.inner.borrow_mut().busy, true) {
                return;
            }
            let (inner, start, tab) = (self.inner.clone(), self.start, self.tab);
            let (address, size) = (super::address(url), view_size(view));
            let zoom: f64 = unsafe { msg_send![view, pageZoom] };
            let block = block2::RcBlock::new(move |image: *mut AnyObject, _error: *mut AnyObject| {
                let mut i = inner.borrow_mut();
                i.busy = false;
                let step = super::steps().get(&tab).cloned().unwrap_or_default();
                let pointer = step.to.map(|to| {
                    let t = step.moved.map_or(1.0, |m| m.elapsed().as_secs_f64() / GLIDE.as_secs_f64());
                    let (x, y) = between(step.from.unwrap_or(to), to, t);
                    (x * zoom, y * zoom)
                });
                let seconds = start.elapsed().as_secs_f64();
                if let Some(film) = i.film.as_mut().filter(|_| !image.is_null()) {
                    film.frame(image, &Around { address: &address, words: &step.words, seconds, pointer, pressed: step.pressed.map(|p| p.elapsed().as_secs_f64()), view: size });
                }
                if let Some(done) = i.closing.take() {
                    super::end(tab);
                    if let Some(film) = i.film.take() {
                        film.finish(seconds, done);
                    }
                }
            });
            unsafe {
                let cfg: *mut AnyObject = msg_send![class!(WKSnapshotConfiguration), new];
                // As many pixels as the video has: the picture is made at the screen's scale.
                let window: *mut AnyObject = msg_send![view, window];
                let scale: f64 = if window.is_null() { 1.0 } else { msg_send![window, backingScaleFactor] };
                let width = self.inner.borrow().film.as_ref().map_or(1280.0, |f| f.size.0 as f64);
                let _: () = msg_send![cfg, setSnapshotWidth: number(width / scale.max(1.0))];
                let _: () = msg_send![view, takeSnapshotWithConfiguration: cfg, completionHandler: &*block];
                let _: () = msg_send![cfg, release];
            }
        }

        /// The end, with one last frame if the page is still there.
        fn close(&mut self, view: Option<&impl crate::platform::PageView>, url: &str, done: Done) {
            self.ticking.store(false, Ordering::Relaxed);
            self.over = true;
            if let Some(v) = view {
                self.inner.borrow_mut().closing = Some(done);
                return self.shoot(v.raw(), url);
            }
            super::end(self.tab);
            let film = self.inner.borrow_mut().film.take();
            match film {
                Some(f) => f.finish(self.start.elapsed().as_secs_f64(), done),
                None => done(Err("the video had already ended".into())),
            }
        }

        /// Ended by itself: what came of it waits for `stop`.
        pub fn end_early(&mut self, view: Option<&impl crate::platform::PageView>, url: &str) {
            if !self.over {
                let ended = self.ended.clone();
                self.close(view, url, Box::new(move |r| *ended.lock().unwrap_or_else(|e| e.into_inner()) = Some(r)));
            }
        }

        pub fn stop(mut self, view: Option<&impl crate::platform::PageView>, url: &str, done: impl FnOnce(Result<Value, String>) + Send + 'static) {
            if !self.over {
                return self.close(view, url, Box::new(done));
            }
            let ended = self.ended.clone();
            std::thread::spawn(move || {
                for _ in 0..100 {
                    if let Some(r) = ended.lock().unwrap_or_else(|e| e.into_inner()).take() {
                        return done(r.map(|mut v| {
                            v["ended_early"] = json!(true);
                            v
                        }));
                    }
                    std::thread::sleep(Duration::from_millis(100));
                }
                done(Err("the video ended before this, and its file never finished".into()));
            });
        }
    }

    impl Drop for Recorder {
        fn drop(&mut self) {
            self.ticking.store(false, Ordering::Relaxed);
            if !self.over {
                super::end(self.tab);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_leave_out_what_may_be_secret() {
        assert_eq!(address("http://localhost:3000/settings?token=abc#x"), "localhost:3000/settings");
        assert_eq!(address("https://user:pw@example.com/"), "example.com");
        assert_eq!(address("about:blank"), "");
    }

    #[test]
    fn a_video_has_even_sides_and_room_for_the_words() {
        for (view, width) in [((1281.0, 803.0), 1280.0), ((390.0, 844.0), 393.0), ((1500.0, 901.0), 5000.0)] {
            let (w, top, page, bottom) = measures(view, width, true);
            assert!([w, top, page, bottom].iter().all(|n| n % 2 == 0 && *n > 0), "{view:?}");
            assert!(w <= 1920);
        }
        assert_eq!(measures((1280.0, 800.0), 1280.0, false), (1280, 0, 800, 0));
    }

    #[test]
    fn steps_are_kept_only_for_tabs_being_filmed() {
        const TAB: u64 = 987_001;
        say(TAB, "nobody films this");
        assert!(!on(TAB));
        begin(TAB);
        say(TAB, "Click\n  Save");
        point(TAB, 10.0, 20.0);
        point(TAB, 30.0, 40.0);
        let s = steps().get(&TAB).cloned().unwrap();
        assert_eq!((s.words.as_str(), s.from, s.to), ("Click Save", Some((10.0, 20.0)), Some((30.0, 40.0))));
        end(TAB);
        assert!(!on(TAB));
        assert_eq!(between((0.0, 0.0), (10.0, 20.0), 0.5), (5.0, 10.0));
        assert_eq!(between((0.0, 0.0), (10.0, 20.0), 7.0), (10.0, 20.0));
    }

    /// The whole way to a file that plays: two seconds of a plain picture.
    #[cfg(target_os = "macos")]
    #[test]
    fn it_writes_a_video_that_plays() {
        use objc2::runtime::AnyObject;
        use objc2::{class, msg_send};
        use objc2_foundation::{NSSize, NSString};
        let path = std::env::temp_dir().join(format!("valerie-video-test-{}.mp4", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let mut film = mac::Film::new(&path, measures((640.0, 400.0), 640.0, true)).unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        unsafe {
            let image: *mut AnyObject = msg_send![class!(NSImage), alloc];
            let image: *mut AnyObject = msg_send![image, initWithSize: NSSize::new(640.0, 400.0)];
            let _: () = msg_send![image, lockFocus];
            let green: *mut AnyObject = msg_send![class!(NSColor), systemGreenColor];
            let _: () = msg_send![green, drawSwatchInRect: objc2_foundation::NSRect::new(objc2_foundation::NSPoint::new(0.0, 0.0), NSSize::new(640.0, 400.0))];
            let _: () = msg_send![image, unlockFocus];
            let mut taken = 0;
            for n in 0..20 {
                let around = mac::Around { address: "localhost:3000/settings", words: "Click “Save”", seconds: n as f64 / 10.0, pointer: Some((100.0, 100.0)), pressed: Some(0.1), view: (640.0, 400.0) };
                taken += film.frame(image, &around) as usize;
                std::thread::sleep(Duration::from_millis(20));
            }
            assert!(taken >= 15, "only {taken} of 20 frames were taken");
            film.finish(2.0, Box::new(move |r| { let _ = tx.send(r); }));
        }
        let made = rx.recv_timeout(Duration::from_secs(20)).unwrap().unwrap();
        assert_eq!(made["seconds"], 3.2);
        unsafe {
            let file = NSString::from_str(&path.to_string_lossy());
            let url: *mut AnyObject = msg_send![class!(NSURL), fileURLWithPath: &*file];
            let asset: *mut AnyObject = msg_send![class!(AVURLAsset), assetWithURL: url];
            let playable: bool = msg_send![asset, isPlayable];
            assert!(playable);
        }
        let _ = std::fs::remove_file(&path);
    }
}
