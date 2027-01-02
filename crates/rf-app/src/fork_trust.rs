//! Prototype fork package trust. No publishing or installed-app migration is enabled by this module.
use std::io::Read;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};
use sha2::{Digest, Sha256};
use velopack::{Error, VelopackAsset};

const REPOSITORY: &str = "Himpq/rustyfiles";
const WORKFLOW: &str = "Himpq/rustyfiles/.github/workflows/candidate.yml";
const SOURCE_REF: &str = "refs/heads/automation";
const VERIFY_TIMEOUT: Duration = Duration::from_secs(30);

fn rejected(reason: &str) -> Error {
    Error::Other(format!("Fork update rejected: {reason}"))
}

/// Resolve the machine-installed GitHub CLI using Windows' known folder, never a working directory or PATH lookup.
fn trusted_gh() -> Result<PathBuf, Error> {
    use windows::Win32::System::Com::CoTaskMemFree;
    use windows::Win32::UI::Shell::{FOLDERID_ProgramFiles, KF_FLAG_DEFAULT, SHGetKnownFolderPath};
    let path = unsafe {
        let p = SHGetKnownFolderPath(&FOLDERID_ProgramFiles, KF_FLAG_DEFAULT, None)
            .map_err(|_| rejected("Program Files unavailable"))?;
        let out = p.to_string();
        CoTaskMemFree(Some(p.0 as *const _));
        out.map_err(|_| rejected("Program Files unavailable"))?
    };
    let gh = PathBuf::from(path).join("GitHub CLI").join("gh.exe");
    let signatures = rf_win::signature::read(&gh).ok_or_else(|| rejected("Install the official GitHub CLI"))?;
    if signatures.verdict.is_err() || !signatures.list.first().is_some_and(|s| s.signer == "GitHub, Inc.") {
        return Err(rejected("GitHub CLI publisher signature is not trusted"));
    }
    Ok(gh)
}

/// Verify real Sigstore/GitHub provenance for the actual bytes. Nonzero exit, timeout, missing CLI, missing login,
/// TLS failures or wrong signer all fail closed. No shell, untrusted flags, prompt, or user-configured verifier path.
pub(super) fn verify_attestation(path: &Path) -> Result<(), Error> {
    let gh = trusted_gh()?;
    let absolute = path.canonicalize()?;
    let start = Instant::now();
    let mut child = Command::new(gh)
        .args(["attestation", "verify"]).arg(absolute)
        .args(["--repo", REPOSITORY, "--signer-workflow", WORKFLOW, "--source-ref", SOURCE_REF, "--deny-self-hosted-runners"])
        .env("GH_HOST", "github.com")
        .env("GH_PROMPT_DISABLED", "1")
        .env("GH_NO_UPDATE_NOTIFIER", "1")
        .env_remove("GH_TOKEN").env_remove("GITHUB_TOKEN").env_remove("GH_ENTERPRISE_TOKEN").env_remove("GITHUB_ENTERPRISE_TOKEN")
        .env_remove("GH_CONFIG_DIR").env_remove("GH_FORCE_TTY")
        .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null())
        .creation_flags(0x08000000) // CREATE_NO_WINDOW
        .spawn()?;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return if status.success() { Ok(()) } else { Err(rejected("GitHub provenance verification failed")) },
            Ok(None) if start.elapsed() < VERIFY_TIMEOUT => std::thread::sleep(Duration::from_millis(100)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(rejected("GitHub provenance verification did not complete"));
            }
        }
    }
}

fn sha256(path: &Path) -> Result<String, Error> {
    let mut file = std::fs::File::open(path)?;
    let mut hash = Sha256::new();
    let mut bytes = [0; 65536];
    loop {
        let n = file.read(&mut bytes)?;
        if n == 0 { break; }
        hash.update(&bytes[..n]);
    }
    Ok(format!("{:x}", hash.finalize()))
}

pub(super) fn valid_full(asset: &VelopackAsset, current: &str, from_feed: bool) -> bool {
    asset.Type.eq_ignore_ascii_case("Full")
        && asset.PackageId == "rustyfiles"
        && super::release_version(&format!("v{}", asset.Version)).is_some()
        && super::newer_than_waiting(&asset.Version, current)
        && asset.FileName == format!("rustyfiles-{}-full.nupkg", asset.Version)
        && !asset.FileName.contains(['/', '\\', ':'])
        && asset.Size > 0
        && (!from_feed || (asset.SHA256.len() == 64 && asset.SHA256.bytes().all(|b| b.is_ascii_hexdigit())))
}

/// A real file with the exact feed digest can be re-used only after attestation.
/// A definite digest/size mismatch can be quarantined; a verifier/network failure must leave
/// the file untouched, fail closed, and allow the user to retry verification later.
pub(super) fn reuse_cached_release(path: &Path, asset: &VelopackAsset, current: &str) -> Result<bool, Error> {
    if !valid_full(asset, current, true) { return Err(rejected("invalid cached release metadata")); }
    use std::os::windows::fs::MetadataExt;
    let meta = std::fs::symlink_metadata(path)?;
    if !meta.is_file() || meta.file_type().is_symlink() || meta.file_attributes() & 0x400 != 0 {
        return Err(rejected("cached package is not an ordinary file"));
    }
    if meta.len() != asset.Size || !sha256(path)?.eq_ignore_ascii_case(&asset.SHA256) { return Ok(false); }
    verify_full(path, asset, current, true)?;
    Ok(true)
}

/// Use the verified package's own embedded manifest to bind it to the version the manager is about to apply.
/// Reverify cached packages even when Velopack skipped downloading an existing file; no unsigned receipt bypass.
pub(super) fn verify_full(path: &Path, asset: &VelopackAsset, current: &str, from_feed: bool) -> Result<(), Error> {
    if !valid_full(asset, current, from_feed) || path.metadata()?.len() != asset.Size {
        return Err(rejected("invalid package id, version, name, size or missing SHA-256"));
    }
    if from_feed && !sha256(path)?.eq_ignore_ascii_case(&asset.SHA256) {
        return Err(rejected("package SHA-256 mismatch"));
    }
    // The attestation binds the full package SHA independently of the unauthenticated manifest.
    verify_attestation(path)?;
    let mut bundle = velopack::bundle::load_bundle_from_file(path)?;
    let manifest = bundle.read_manifest()?;
    if manifest.id != asset.PackageId || manifest.version.to_string() != asset.Version || manifest.main_exe != "rustyfiles.exe"
        || manifest.channel != "win" || manifest.os != "win" || manifest.machine_architecture != "x64" {
        return Err(rejected("signed package metadata does not match update"));
    }
    Ok(())
}

pub(super) fn pending_path(asset: &VelopackAsset) -> Result<PathBuf, Error> {
    if asset.FileName.contains(['/', '\\', ':']) { return Err(rejected("invalid cached file name")); }
    let locator = velopack::locator::auto_locate_app_manifest(velopack::locator::LocationContext::FromCurrentExe)?;
    Ok(locator.get_packages_dir().join(&asset.FileName))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_bad_feed_metadata_and_downgrades() {
        let mut asset = VelopackAsset { PackageId: "rustyfiles".into(), Version: "1.3.6-beta.4".into(), Type: "Full".into(), FileName: "rustyfiles-1.3.6-beta.4-full.nupkg".into(), SHA256: "a".repeat(64), Size: 5, ..Default::default() };
        assert!(valid_full(&asset, "1.3.6-beta.3", true));
        assert!(!valid_full(&asset, "1.3.6-beta.4", true));
        assert!(!valid_full(&asset, "1.3.6", true));
        asset.SHA256.clear();
        assert!(!valid_full(&asset, "1.3.5", true));
        // Cached packages lack a feed digest: attestation is required independently.
        assert!(valid_full(&asset, "1.3.5", false));
        asset.FileName = "../rustyfiles-1.3.6-beta.4-full.nupkg".into();
        assert!(!valid_full(&asset, "1.3.5", false));
    }

    #[test]
    #[ignore = "requires official gh, network, and an explicitly supplied isolated candidate directory"]
    fn genuine_candidate_and_tampered_fixture() {
        let dir = PathBuf::from(std::env::var_os("RF_TEST_FORK_FIXTURE").expect("isolated candidate fixture directory"));
        let feed: velopack::VelopackAssetFeed = serde_json::from_slice(&std::fs::read(dir.join("releases.win.json")).expect("verified feed fixture")).expect("valid feed json");
        assert_eq!(feed.Assets.len(), 1, "fixture must be one full package");
        let asset = feed.Assets.into_iter().next().unwrap();
        let current = std::env::var("RF_TEST_CURRENT_VERSION").unwrap_or_else(|_| "1.3.5".into());
        assert!(valid_full(&asset, &current, true), "fixture metadata must be valid and newer");
        let path = dir.join(&asset.FileName);
        let bad = dir.join("negative-tampered.nupkg");
        assert!(trusted_gh().is_ok(), "trusted official CLI required");
        verify_full(&path, &asset, &current, true).expect("actual pinned candidate must verify");
        assert!(reuse_cached_release(&path, &asset, &current).expect("matching verified cache"));
        assert!(!reuse_cached_release(&bad, &asset, &current).expect("tampered bytes differ"));
        assert!(verify_full(&bad, &asset, &current, true).is_err());
        // The pending package does not carry a feed digest; the attestation still rejects changed bytes.
        assert!(verify_full(&bad, &asset, &current, false).is_err());
        let mut wrong_version = asset.clone();
        wrong_version.Version = "999999.0.0".into();
        wrong_version.FileName = "rustyfiles-999999.0.0-full.nupkg".into();
        assert!(verify_full(&path, &wrong_version, &current, true).is_err());
    }

    #[test]
    #[ignore = "requires installed official gh and network; uses fixture only"]
    fn unsigned_fixture_cannot_verify() {
        assert!(trusted_gh().is_ok(), "the machine's GitHub CLI must be valid to test rejection");
        let fixture = std::env::temp_dir().join(format!("rf-fork-unsigned-{}", std::process::id()));
        std::fs::write(&fixture, b"unsigned isolated fork trust test").unwrap();
        let result = verify_attestation(&fixture);
        std::fs::remove_file(fixture).unwrap();
        assert!(result.is_err());
    }
}
