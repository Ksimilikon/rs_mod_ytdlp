use std::{
    fs,
    io::{self, Write},
    path::{Path, PathBuf},
};

macro_rules! bundle_path {
    ($name:literal) => {
        concat!(
            env!("YTDLP_BUNDLE_DIR", "Use scripts/build-windows.ps1 -Bundled"),
            "/",
            $name
        )
    };
}

const TOOLS: [(&str, &[u8]); 4] = [
    ("yt-dlp.exe", include_bytes!(bundle_path!("yt-dlp.exe"))),
    ("deno.exe", include_bytes!(bundle_path!("deno.exe"))),
    ("ffmpeg.exe", include_bytes!(bundle_path!("ffmpeg.exe"))),
    ("ffprobe.exe", include_bytes!(bundle_path!("ffprobe.exe"))),
];

pub(crate) fn prepare(cache: &Path) -> Result<PathBuf, String> {
    let bundle_id = include_str!(bundle_path!("bundle-id.txt")).trim();
    let dir = cache.join("rs_mod_ytdlp").join("tools").join(bundle_id);
    fs::create_dir_all(&dir).map_err(|e| {
        format!(
            "can't create bundled tools directory {}: {e}",
            dir.display()
        )
    })?;
    for (name, bytes) in TOOLS {
        install(&dir, name, bytes)
            .map_err(|e| format!("can't extract bundled {name} to {}: {e}", dir.display()))?;
    }
    Ok(dir)
}

fn install(dir: &Path, name: &str, bytes: &[u8]) -> io::Result<()> {
    let path = dir.join(name);
    let ready = || fs::metadata(&path).is_ok_and(|m| m.is_file() && m.len() == bytes.len() as u64);
    if ready() {
        return Ok(());
    }

    // Publish only complete executables. Another worker or player process
    // may finish extracting the same tool first.
    let mut temp = tempfile::NamedTempFile::new_in(dir)?;
    temp.write_all(bytes)?;
    match temp.persist(&path) {
        Ok(_) => Ok(()),
        Err(_) if ready() => Ok(()),
        Err(e) => Err(e.error),
    }
}
