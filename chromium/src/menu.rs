//! The right-click menu of a page in Chromium's full browser (full.rs). Chromium would show it in the window that nobody sees,
//! and offers things there that only Chrome has: this keeps what works here and shows it as a menu of Valerie's window.
use cef::*;
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, NSObject};
use objc2::{class, define_class, msg_send, sel, ClassType};
use objc2_foundation::{NSPoint, NSRect, NSString};
use std::cell::{Cell, RefCell};

/// What stays of Chrome's own menu, by the ids in cef_command_ids.h: back, forward, reload, source, print; spelling; extensions'
/// items; copying a picture; what a film or sound can do; editing and Look Up; leaving full screen; reloading a frame.
const KEPT: &[(i32, i32)] = &[
    (33000, 33002), (35002, 35003), (41000, 41005), (41110, 41110), (41112, 41112), (49000, 50099), (50122, 50122), (50132, 50133), (50137, 50141), (50150, 50158), (50165, 50165),
    (50167, 50167), (50177, 50177), (50180, 50180),
];

struct Waiting {
    view: Retained<AnyObject>,
    menu: Retained<AnyObject>,
    x: f64,
    y: f64,
    answer: RunContextMenuCallback,
}

thread_local! {
    static WAITING: RefCell<Option<Waiting>> = const { RefCell::new(None) };
    static PICKED: Cell<Option<i32>> = const { Cell::new(None) };
    static TARGET: Retained<MenuTarget> = unsafe { msg_send![MenuTarget::class(), new] };
}

define_class!(
    #[unsafe(super(NSObject))]
    #[name = "ValerieChromiumMenuTarget"]
    struct MenuTarget;

    impl MenuTarget {
        #[unsafe(method(pick:))]
        fn pick(&self, item: *mut AnyObject) {
            let id: isize = unsafe { msg_send![item, tag] };
            PICKED.set(Some(id as i32));
        }

        /// The menu runs until it closes, so not inside a call of Chromium's.
        #[unsafe(method(show:))]
        fn show(&self, _: *mut AnyObject) {
            let Some(w) = WAITING.take() else { return };
            PICKED.set(None);
            unsafe {
                let flipped: bool = msg_send![&*w.view, isFlipped];
                let bounds: NSRect = msg_send![&*w.view, bounds];
                let at = NSPoint::new(w.x, if flipped { w.y } else { bounds.size.height - w.y });
                let _: bool = msg_send![&*w.menu, popUpMenuPositioningItem: std::ptr::null::<AnyObject>(), atLocation: at, inView: &*w.view];
            }
            match PICKED.take() {
                Some(id) => w.answer.cont(id, EventFlags::default()),
                None => w.answer.cancel(),
            }
        }
    }
);

/// Takes out what doesn't work here. Valerie's own entries come after this.
pub fn tidy(model: &MenuModel) {
    for i in (0..model.count()).rev() {
        let id = model.command_id_at(i);
        if model.type_at(i) != MenuItemType::SEPARATOR && !KEPT.iter().any(|(from, to)| (*from..=*to).contains(&id)) {
            model.remove_at(i);
        }
    }
    let line = |i: usize| model.type_at(i) == MenuItemType::SEPARATOR;
    for i in (0..model.count()).rev() {
        if line(i) && (i == 0 || i + 1 == model.count() || line(i + 1)) {
            model.remove_at(i);
        }
    }
}

pub fn show(view: Retained<AnyObject>, x: i32, y: i32, model: &MenuModel, answer: &RunContextMenuCallback) {
    let menu = TARGET.with(|t| unsafe { build(model, t) });
    if let Some(before) = WAITING.replace(Some(Waiting { view, menu, x: x.into(), y: y.into(), answer: answer.clone() })) {
        before.answer.cancel();
    }
    TARGET.with(|t| {
        let _: () = unsafe { msg_send![&**t, performSelector: sel!(show:), withObject: std::ptr::null::<AnyObject>(), afterDelay: 0.0f64] };
    });
}

unsafe fn build(model: &MenuModel, target: &MenuTarget) -> Retained<AnyObject> {
    let menu: Retained<AnyObject> = msg_send![class!(NSMenu), new];
    let _: () = msg_send![&*menu, setAutoenablesItems: false];
    let mut after_line = true;
    for i in (0..model.count()).filter(|i| model.is_visible_at(*i) != 0) {
        let kind = model.type_at(i);
        if std::mem::replace(&mut after_line, kind == MenuItemType::SEPARATOR) && after_line {
            continue;
        }
        if kind == MenuItemType::SEPARATOR {
            let line: Retained<AnyObject> = msg_send![class!(NSMenuItem), separatorItem];
            let _: () = msg_send![&*menu, addItem: &*line];
            continue;
        }
        let label = CefString::from(&model.label_at(i)).to_string();
        let item: Retained<AnyObject> = msg_send![&*menu, addItemWithTitle: &*NSString::from_str(&plain(&label)), action: sel!(pick:), keyEquivalent: &*NSString::from_str("")];
        let _: () = msg_send![&*item, setTarget: target];
        let _: () = msg_send![&*item, setTag: model.command_id_at(i) as isize];
        let _: () = msg_send![&*item, setEnabled: model.is_enabled_at(i) != 0];
        let _: () = msg_send![&*item, setState: (model.is_checked_at(i) != 0) as isize];
        if let Some(sub) = model.sub_menu_at(i).filter(|_| kind == MenuItemType::SUBMENU) {
            let _: () = msg_send![&*item, setSubmenu: &*build(&sub, target)];
        }
    }
    menu
}

/// Chrome marks a letter for the keyboard with &, which a Mac doesn't show.
fn plain(label: &str) -> String {
    label.replace("&&", "\u{0}").replace('&', "").replace('\u{0}', "&")
}

#[cfg(test)]
mod tests {
    #[test]
    fn labels_lose_their_marks() {
        assert_eq!(super::plain("Save &As…"), "Save As…");
        assert_eq!(super::plain("Q&&A"), "Q&A");
    }
}
