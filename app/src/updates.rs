//! Checking GitHub for a newer OctoMCP release, and starting an update.

const LATEST_RELEASE: &str = "https://api.github.com/repos/petmar20/OctoMCP/releases/latest";
const RELEASES_PAGE: &str = "https://github.com/petmar20/OctoMCP/releases";

#[derive(Clone, PartialEq)]
pub enum UpdateState {
    NotChecked,
    Checking,
    UpToDate,
    Available(String),
    CheckFailed,
}

/// The tag of the latest release, such as "v0.4.0".
pub fn latest_release() -> Result<String, String> {
    #[derive(serde::Deserialize)]
    struct Release {
        tag_name: String,
    }

    // The system's TLS, so certificates the computer trusts (such as a company proxy's) work.
    let tls = ureq::tls::TlsConfig::builder()
        .provider(ureq::tls::TlsProvider::NativeTls)
        .root_certs(ureq::tls::RootCerts::PlatformVerifier)
        .build();
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .tls_config(tls)
        .timeout_global(Some(std::time::Duration::from_secs(15)))
        .build()
        .into();

    let release: Release = agent
        .get(LATEST_RELEASE)
        .header("User-Agent", "OctoMCP-app")
        .call()
        .map_err(|error| error.to_string())?
        .body_mut()
        .read_json()
        .map_err(|error| error.to_string())?;
    Ok(release.tag_name)
}

pub fn state_for(installed: &str, latest: Result<String, String>) -> UpdateState {
    match latest {
        Ok(latest) if latest != installed => UpdateState::Available(latest),
        Ok(_) => UpdateState::UpToDate,
        Err(_) => UpdateState::CheckFailed,
    }
}

/// Runs update.ps1, which asks for administrator rights and shows how it went.
#[cfg(windows)]
pub fn start_update(version: &str) {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;

    let script = crate::install::install_dir().join("update.ps1");
    let _ = std::process::Command::new("powershell.exe")
        .args(["-NoProfile", "-ExecutionPolicy", "Bypass", "-File"])
        .arg(script)
        .args(["-Gui", "-Confirmed", "-Version", version])
        .creation_flags(CREATE_NO_WINDOW)
        .spawn();
}

/// Other systems don't have an updater yet, so open the releases page.
#[cfg(not(windows))]
pub fn start_update(_version: &str) {
    let opener = if cfg!(target_os = "macos") { "open" } else { "xdg-open" };
    let _ = std::process::Command::new(opener).arg(RELEASES_PAGE).spawn();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compares_versions() {
        assert!(matches!(state_for("v0.3.0", Ok("v0.4.0".into())), UpdateState::Available(v) if v == "v0.4.0"));
        assert!(state_for("v0.4.0", Ok("v0.4.0".into())) == UpdateState::UpToDate);
        assert!(state_for("v0.4.0", Err("offline".into())) == UpdateState::CheckFailed);
    }

    // Needs the internet: cargo test -- --ignored --nocapture
    #[test]
    #[ignore]
    fn reaches_github() {
        println!("{:?}", latest_release());
    }
}
