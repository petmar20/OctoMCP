//! The tray icon: opens the window, and checks for updates twice a day.

use std::time::Duration;

use tray_icon::menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem};
use tray_icon::{MouseButton, TrayIcon, TrayIconBuilder, TrayIconEvent};
use winit::application::ApplicationHandler;
use winit::event::{StartCause, WindowEvent};
use winit::event_loop::{ActiveEventLoop, EventLoop, EventLoopProxy};
use winit::window::WindowId;

use crate::install;
use crate::updates::{self, UpdateState};

const CHECK_EVERY: Duration = Duration::from_secs(12 * 60 * 60);

enum TrayEvent {
    Icon(TrayIconEvent),
    Menu(MenuEvent),
    UpdateChecked(UpdateState),
}

pub fn run() {
    if crate::instance::ask_existing_to_show("tray") {
        return;
    }
    // A second tray launch (such as signing in again) just opens the window.
    crate::instance::listen("tray", open_window);

    let event_loop = EventLoop::<TrayEvent>::with_user_event().build().expect("event loop");
    let proxy = event_loop.create_proxy();

    let icon_proxy = proxy.clone();
    TrayIconEvent::set_event_handler(Some(move |event| {
        let _ = icon_proxy.send_event(TrayEvent::Icon(event));
    }));
    let menu_proxy = proxy.clone();
    MenuEvent::set_event_handler(Some(std::sync::Arc::new(move |event| {
        let _ = menu_proxy.send_event(TrayEvent::Menu(event));
    })));

    let mut tray = Tray::new(proxy);
    let _ = event_loop.run_app(&mut tray);
}

/// Opens the window, or brings it to the front if it's already open.
fn open_window() {
    if crate::instance::ask_existing_to_show("window") {
        return;
    }
    if let Ok(exe) = std::env::current_exe() {
        let _ = std::process::Command::new(exe).spawn();
    }
}

struct Tray {
    proxy: EventLoopProxy<TrayEvent>,
    icon: Option<TrayIcon>,
    open: MenuItem,
    update: MenuItem,
    quit: MenuItem,
}

impl Tray {
    fn new(proxy: EventLoopProxy<TrayEvent>) -> Self {
        Self {
            proxy,
            icon: None,
            open: MenuItem::new("Open OctoMCP", true, None),
            update: MenuItem::new("", false, None),
            quit: MenuItem::new("Quit", true, None),
        }
    }

    /// Created once the event loop runs, as macOS requires.
    fn create_icon(&mut self) {
        let menu = Menu::new();
        let _ = menu.append_items(&[&self.open, &PredefinedMenuItem::separator(), &self.quit]);

        let image = crate::icon::octopus(32);
        let icon = tray_icon::Icon::from_rgba(image.pixels, image.width, image.height).expect("tray icon");
        self.icon = TrayIconBuilder::new()
            .with_menu(Box::new(menu))
            .with_menu_on_left_click(false)
            .with_tooltip(format!("OctoMCP {}", install::installed_version()))
            .with_icon(icon)
            .build()
            .ok();
    }

    fn start_update_checks(&self) {
        let proxy = self.proxy.clone();
        std::thread::spawn(move || loop {
            let state = updates::state_for(&install::installed_version(), updates::latest_release());
            if proxy.send_event(TrayEvent::UpdateChecked(state)).is_err() {
                return;
            }
            std::thread::sleep(CHECK_EVERY);
        });
    }

    fn show_update(&mut self, state: UpdateState) {
        let Some(icon) = &self.icon else { return };
        let installed = install::installed_version();
        if let UpdateState::Available(latest) = state {
            let _ = icon.set_tooltip(Some(format!("OctoMCP {installed}. {latest} is available.")));
            self.update.set_text(format!("Update to {latest}..."));
            self.update.set_enabled(true);
            if let Some(menu) = icon_menu(&self.open, &self.update, &self.quit) {
                icon.set_menu(Some(Box::new(menu)));
            }
        } else {
            let _ = icon.set_tooltip(Some(format!("OctoMCP {installed}")));
        }
    }
}

fn icon_menu(open: &MenuItem, update: &MenuItem, quit: &MenuItem) -> Option<Menu> {
    let menu = Menu::new();
    menu.append_items(&[open, update, &PredefinedMenuItem::separator(), quit]).ok()?;
    Some(menu)
}

impl ApplicationHandler<TrayEvent> for Tray {
    fn new_events(&mut self, _event_loop: &ActiveEventLoop, cause: StartCause) {
        if cause == StartCause::Init {
            self.create_icon();
            self.start_update_checks();
        }
    }

    fn resumed(&mut self, _event_loop: &ActiveEventLoop) {}

    fn window_event(&mut self, _event_loop: &ActiveEventLoop, _window: WindowId, _event: WindowEvent) {}

    fn user_event(&mut self, event_loop: &ActiveEventLoop, event: TrayEvent) {
        match event {
            TrayEvent::Icon(TrayIconEvent::DoubleClick { button: MouseButton::Left, .. }) => open_window(),
            TrayEvent::Icon(_) => {}
            TrayEvent::Menu(event) if event.id == *self.open.id() => open_window(),
            // The window shows the update, with its button.
            TrayEvent::Menu(event) if event.id == *self.update.id() => open_window(),
            TrayEvent::Menu(event) if event.id == *self.quit.id() => {
                self.icon = None;
                event_loop.exit();
            }
            TrayEvent::Menu(_) => {}
            TrayEvent::UpdateChecked(state) => self.show_update(state),
        }
    }
}
