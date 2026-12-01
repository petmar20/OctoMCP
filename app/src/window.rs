//! The OctoMCP window: status, connection details and the agent's activity.

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use eframe::egui::{self, Color32, RichText, TextStyle};
use egui_extras::{Column, TableBuilder};

use crate::activity::{ActivityLog, Outcome};
use crate::connection;
use crate::install;
use crate::services::{self, Services, State};
use crate::updates::{self, UpdateState};

/// Status colors for the current theme. The window follows Windows' light or dark mode, like its title bar.
struct Palette {
    good: Color32,
    bad: Color32,
    running: Color32,
    text: Color32,
    muted: Color32,
}

fn palette(ui: &egui::Ui) -> Palette {
    let visuals = ui.visuals();
    if visuals.dark_mode {
        Palette {
            good: Color32::from_rgb(74, 222, 128),
            bad: Color32::from_rgb(248, 113, 113),
            running: Color32::from_rgb(96, 165, 250),
            text: visuals.text_color(),
            muted: visuals.weak_text_color(),
        }
    } else {
        Palette {
            good: Color32::from_rgb(22, 163, 74),
            bad: Color32::from_rgb(220, 38, 38),
            running: Color32::from_rgb(37, 99, 235),
            text: visuals.text_color(),
            muted: visuals.weak_text_color(),
        }
    }
}

pub fn run() -> eframe::Result {
    if crate::instance::ask_existing_to_show("window") {
        return Ok(());
    }

    let icon = crate::icon::octopus(64);
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_title("OctoMCP")
            .with_inner_size([820.0, 780.0])
            .with_min_inner_size([640.0, 520.0])
            .with_icon(egui::IconData { rgba: icon.pixels, width: icon.width, height: icon.height }),
        wgpu_options: graphics(),
        ..Default::default()
    };
    eframe::run_native("OctoMCP", options, Box::new(|cc| Ok(Box::new(Window::new(&cc.egui_ctx)))))
}

/// On Windows, DirectX 12 only: it falls back to Windows' software renderer, so the window also
/// draws in virtual machines whose OpenGL or Vulkan drivers don't work.
#[cfg(windows)]
fn graphics() -> eframe::egui_wgpu::WgpuConfiguration {
    use eframe::egui_wgpu::{WgpuConfiguration, WgpuSetup, WgpuSetupCreateNew};
    let mut setup = WgpuSetupCreateNew::without_display_handle();
    setup.instance_descriptor.backends = eframe::wgpu::Backends::DX12;
    WgpuConfiguration { wgpu_setup: WgpuSetup::CreateNew(setup), ..Default::default() }
}

#[cfg(not(windows))]
fn graphics() -> eframe::egui_wgpu::WgpuConfiguration {
    Default::default()
}

struct Window {
    drawn: bool,
    logo: egui::TextureHandle,
    hosts: Vec<String>,
    host: usize,
    agent_user: String,
    launcher: String,
    services: Arc<Mutex<Option<Services>>>,
    update: Arc<Mutex<UpdateState>>,
    activity: ActivityLog,
    copied: Option<(&'static str, Instant)>,
}

impl Window {
    fn new(ctx: &egui::Context) -> Self {
        set_style(ctx);

        let logo = crate::icon::octopus(256);
        let logo = ctx.load_texture(
            "octopus",
            egui::ColorImage::from_rgba_unmultiplied([logo.width as usize, logo.height as usize], &logo.pixels),
            egui::TextureOptions::LINEAR,
        );

        // A later launch brings this window to the front.
        let show_ctx = ctx.clone();
        crate::instance::listen("window", move || {
            log::info!("Asked to show the window");
            show_ctx.send_viewport_cmd(egui::ViewportCommand::Visible(true));
            show_ctx.send_viewport_cmd(egui::ViewportCommand::Minimized(false));
            show_ctx.send_viewport_cmd(egui::ViewportCommand::Focus);
            show_ctx.request_repaint();
        });

        let window = Self {
            drawn: false,
            logo,
            hosts: connection::hosts(),
            host: 0,
            agent_user: install::agent_user(),
            launcher: install::launcher(),
            services: Arc::new(Mutex::new(None)),
            update: Arc::new(Mutex::new(UpdateState::NotChecked)),
            activity: ActivityLog::new(install::activity_log()),
            copied: None,
        };
        window.watch_services(ctx);
        window.check_for_updates(ctx);
        window
    }

    /// Checking services starts a process, so it runs on its own thread every few seconds.
    fn watch_services(&self, ctx: &egui::Context) {
        let services = Arc::clone(&self.services);
        let ctx = ctx.clone();
        std::thread::spawn(move || loop {
            let latest = services::check();
            *services.lock().unwrap() = Some(latest);
            ctx.request_repaint();
            std::thread::sleep(Duration::from_secs(3));
        });
    }

    fn check_for_updates(&self, ctx: &egui::Context) {
        *self.update.lock().unwrap() = UpdateState::Checking;
        let update = Arc::clone(&self.update);
        let ctx = ctx.clone();
        std::thread::spawn(move || {
            let state = updates::state_for(&install::installed_version(), updates::latest_release());
            *update.lock().unwrap() = state;
            ctx.request_repaint();
        });
    }

    fn status_section(&mut self, ui: &mut egui::Ui) {
        section_heading(ui, "Status");
        let services = *self.services.lock().unwrap();
        let update = self.update.lock().unwrap().clone();
        let installed = install::installed_version();

        egui::Grid::new("status").num_columns(4).spacing([10.0, 8.0]).show(ui, |ui| {
            for (name, state) in [("OpenSSH Server", services.map(|s| s.ssh)), ("TightVNC Server", services.map(|s| s.vnc))] {
                match state {
                    Some(state) => {
                        dot(ui, state == State::Running);
                        ui.label(name);
                        ui.label(state.label());
                    }
                    None => {
                        dot(ui, true);
                        ui.label(name);
                        ui.label(RichText::new("Checking...").color(palette(ui).muted));
                    }
                }
                ui.label("");
                ui.end_row();
            }

            let (text, good) = match &update {
                UpdateState::NotChecked => (installed.clone(), true),
                UpdateState::Checking => (format!("{installed}. Checking for updates..."), true),
                UpdateState::UpToDate => (format!("{installed}. Up to date."), true),
                UpdateState::Available(latest) => (format!("{installed}. {latest} is available."), false),
                UpdateState::CheckFailed => (format!("{installed}. Couldn't check for updates."), true),
            };
            dot(ui, good);
            ui.label("OctoMCP");
            ui.label(text);
            match &update {
                UpdateState::Available(latest) => {
                    if ui.button(format!("Update to {latest}")).clicked() {
                        updates::start_update(latest);
                    }
                }
                UpdateState::Checking => {
                    ui.add_enabled(false, egui::Button::new("Check for updates"));
                }
                _ => {
                    if ui.button("Check for updates").clicked() {
                        self.check_for_updates(ui.ctx());
                    }
                }
            }
            ui.end_row();
        });
    }

    fn connect_section(&mut self, ui: &mut egui::Ui) {
        section_heading(ui, "Connect the agent");
        ui.horizontal(|ui| {
            ui.label(format!("Account: {}.", self.agent_user));
            ui.add_space(12.0);
            ui.label("Connect using:");
            egui::ComboBox::from_id_salt("host")
                .selected_text(self.hosts[self.host].as_str())
                .show_ui(ui, |ui| {
                    for (index, host) in self.hosts.iter().enumerate() {
                        ui.selectable_value(&mut self.host, index, host.as_str());
                    }
                });
        });
        ui.add_space(6.0);

        let commands = connection::commands(&self.agent_user, &self.hosts[self.host], &self.launcher);
        ui.label("On the agent's computer:");
        self.command_row(ui, "install", "1. Install octomcp-connect, which keeps the agent connected when this computer restarts:", commands.install);
        self.command_row(ui, "first", "2. Connect once to accept this computer's key:", &commands.first_connect);
        self.command_row(ui, "claude", "3. Add OctoMCP to Claude Code:", &commands.claude_code);
        self.command_row(ui, "json", "For other MCP clients, add this stdio server:", &commands.json);
    }

    fn command_row(&mut self, ui: &mut egui::Ui, key: &'static str, caption: &str, command: &str) {
        ui.add_space(4.0);
        ui.label(caption);
        ui.horizontal(|ui| {
            let copied = matches!(self.copied, Some((copied, at)) if copied == key && at.elapsed() < Duration::from_millis(1500));
            let button_width = 70.0;
            let mut text = command;
            ui.add(
                egui::TextEdit::singleline(&mut text)
                    .font(TextStyle::Monospace)
                    .desired_width(ui.available_width() - button_width - 8.0),
            );
            let button = egui::Button::new(if copied { "Copied" } else { "Copy" }).min_size(egui::vec2(button_width, 0.0));
            if ui.add(button).clicked() {
                ui.ctx().copy_text(command.to_string());
                self.copied = Some((key, Instant::now()));
            }
        });
    }

    fn activity_section(&mut self, ui: &mut egui::Ui) {
        section_heading(ui, "Agent activity");
        if self.activity.is_empty() {
            ui.label(RichText::new("Nothing yet. What the agent does on this computer shows up here.").color(palette(ui).muted));
            return;
        }

        let colors = palette(ui);
        TableBuilder::new(ui)
            .striped(true)
            .column(Column::exact(70.0))
            .column(Column::exact(90.0))
            .column(Column::remainder().clip(true))
            .column(Column::exact(200.0).clip(true))
            .max_scroll_height(f32::INFINITY)
            .header(22.0, |mut header| {
                for title in ["Time", "Action", "Details", "Result"] {
                    header.col(|ui| {
                        ui.strong(title);
                    });
                }
            })
            .body(|mut body| {
                for row in self.activity.rows() {
                    let (result, color) = match &row.outcome {
                        Outcome::Running => ("Running...".to_string(), colors.running),
                        Outcome::Done(duration) => (format!("Done in {}", format_duration(*duration)), colors.text),
                        Outcome::Failed(message) => (format!("Failed: {message}"), colors.bad),
                    };
                    body.row(22.0, |mut table_row| {
                        table_row.col(|ui| {
                            ui.label(RichText::new(row.started.format("%H:%M:%S").to_string()).color(color));
                        });
                        table_row.col(|ui| {
                            ui.label(RichText::new(row.action).color(color));
                        });
                        table_row.col(|ui| {
                            ui.label(RichText::new(&row.detail).color(color)).on_hover_text(&row.detail);
                        });
                        table_row.col(|ui| {
                            ui.label(RichText::new(&result).color(color)).on_hover_text(&result);
                        });
                    });
                }
            });
    }
}

impl eframe::App for Window {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        if !self.drawn {
            log::info!("Drawing the window");
            self.drawn = true;
        }
        self.activity.poll();
        ui.ctx().request_repaint_after(Duration::from_secs(1));

        egui::CentralPanel::default()
            .frame(egui::Frame::central_panel(&ui.ctx().global_style()).inner_margin(24.0))
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.add(egui::Image::new(&self.logo).fit_to_exact_size(egui::vec2(52.0, 52.0)));
                    ui.add_space(8.0);
                    ui.vertical(|ui| {
                        ui.label(RichText::new("OctoMCP").heading());
                        ui.label(RichText::new("Lets an AI agent see and use this computer.").color(palette(ui).muted));
                    });
                });
                self.status_section(ui);
                self.connect_section(ui);
                self.activity_section(ui);
            });
    }
}

fn set_style(ctx: &egui::Context) {
    ctx.all_styles_mut(|style| {
        style.text_styles.insert(TextStyle::Heading, egui::FontId::proportional(24.0));
        style.text_styles.insert(TextStyle::Body, egui::FontId::proportional(14.0));
        style.text_styles.insert(TextStyle::Button, egui::FontId::proportional(14.0));
        style.text_styles.insert(TextStyle::Monospace, egui::FontId::monospace(13.0));
        style.spacing.item_spacing = egui::vec2(8.0, 6.0);
        style.spacing.button_padding = egui::vec2(10.0, 4.0);
    });
}

fn section_heading(ui: &mut egui::Ui, title: &str) {
    ui.add_space(18.0);
    ui.label(RichText::new(title).size(17.0).strong());
    ui.add_space(4.0);
}

fn dot(ui: &mut egui::Ui, good: bool) {
    let colors = palette(ui);
    ui.label(RichText::new("●").color(if good { colors.good } else { colors.bad }));
}

fn format_duration(duration: chrono::Duration) -> String {
    let milliseconds = duration.num_milliseconds().max(0);
    if milliseconds >= 1000 {
        format!("{:.1} s", milliseconds as f64 / 1000.0)
    } else {
        format!("{milliseconds} ms")
    }
}
