//! The octopus, decoded from the same .ico the installer uses.

pub struct Rgba {
    pub pixels: Vec<u8>,
    pub width: u32,
    pub height: u32,
}

/// The icon image closest to `size` pixels.
pub fn octopus(size: u32) -> Rgba {
    let icon = ico::IconDir::read(std::io::Cursor::new(include_bytes!("../../assets/octomcp.ico")))
        .expect("the bundled icon is valid");
    let entry = icon
        .entries()
        .iter()
        .min_by_key(|entry| entry.width().abs_diff(size))
        .expect("the bundled icon has images");
    let image = entry.decode().expect("the bundled icon decodes");
    Rgba { pixels: image.rgba_data().to_vec(), width: image.width(), height: image.height() }
}
