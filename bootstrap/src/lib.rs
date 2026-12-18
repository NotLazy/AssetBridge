//! AssetBridge startup generator. Embedded readers and writers; no external commands.
mod feature;
#[path = "../../common/package_discovery.rs"]
pub mod package_discovery;
use anyhow::{Context, Result, ensure};
use mlua::{Lua, Table, Value};
use serde::{Deserialize, Serialize};
use sha1::{Digest, Sha1};
use sha2::Sha256;
use std::{
    collections::{BTreeMap, HashSet},
    fs::{self, File},
    io::{Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};
pub const VERSION: &str = env!("ASSETBRIDGE_VERSION");
const STEM: &str = "AssetBridgeRuntime_P";
const MARKER: &str = "AssetBridge.generated.json";
const OWNED: [&str; 4] = [
    "AssetBridgeRuntime_P.pak",
    "AssetBridgeRuntime_P.utoc",
    "AssetBridgeRuntime_P.ucas",
    MARKER,
];
const LIMIT: u64 = 64 * 1024 * 1024;
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Entry {
    #[serde(rename = "type")]
    pub kind: String,
    pub id: String,
    pub path: String,
    pub provider: String,
}
#[derive(Serialize, Deserialize)]
struct Cache {
    owner: String,
    version: String,
    fingerprint: String,
    outputs: Vec<(String, String)>,
    assets: Vec<Entry>,
    #[serde(default)]
    diagnostics: Vec<String>,
}
fn warning_line(line: &str) -> bool {
    let line = line.to_lowercase();
    ["skipped", "rejected", "unsupported", "override", "conflict"]
        .iter()
        .any(|word| line.contains(word))
}
fn lua_error(e: impl std::fmt::Display) -> mlua::Error {
    mlua::Error::runtime(e.to_string())
}
fn normalized(path: &Path) -> String {
    path.to_string_lossy().replace('\\', "/")
}
fn bytes(path: &Path, limit: u64) -> Result<Vec<u8>> {
    ensure!(
        fs::metadata(path)?.len() <= limit,
        "File exceeds limit: {}",
        path.display()
    );
    let mut b = Vec::new();
    File::open(path)?.take(limit + 1).read_to_end(&mut b)?;
    ensure!(b.len() as u64 <= limit, "File grew beyond limit");
    Ok(b)
}
fn hash(path: &Path) -> Result<String> {
    let mut h = Sha256::new();
    let mut f = File::open(path)?;
    let mut buf = [0u8; 65536];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    Ok(format!("{:x}", h.finalize()))
}
fn skipped(log: &Arc<Mutex<File>>, path: &Path, error: impl std::fmt::Display) -> Result<()> {
    writeln!(
        log.lock().unwrap(),
        "Skipped mod input {}: {error}",
        path.display()
    )?;
    Ok(())
}
fn inventory(root: &Path, log: &Arc<Mutex<File>>) -> Result<Vec<PathBuf>> {
    fn walk(
        path: &Path,
        depth: u32,
        out: &mut Vec<PathBuf>,
        blocked: &mut HashSet<String>,
        log: &Arc<Mutex<File>>,
    ) -> Result<()> {
        if depth >= 32 {
            skipped(log, path, "Mod folder nesting exceeds limit")?;
            return Ok(());
        }
        if !path.exists() {
            return Ok(());
        }
        let directory = match fs::read_dir(path) {
            Ok(directory) => directory,
            Err(error) if depth > 0 => {
                skipped(log, path, error)?;
                return Ok(());
            }
            Err(error) => return Err(error.into()),
        };
        for e in directory {
            let e = match e {
                Ok(e) => e,
                Err(error) => {
                    skipped(log, path, error)?;
                    continue;
                }
            };
            let name = e.file_name().to_string_lossy().to_lowercase();
            if depth == 0 && name == "assetbridge" {
                continue;
            }
            let ty = match e.file_type() {
                Ok(ty) => ty,
                Err(error) => {
                    blocked.insert(provider_key(&e.path()));
                    skipped(log, &e.path(), error)?;
                    continue;
                }
            };
            if ty.is_symlink() {
                blocked.insert(provider_key(&e.path()));
                skipped(log, &e.path(), "Linked mod paths are not supported")?;
                continue;
            }
            #[cfg(windows)]
            {
                use std::os::windows::fs::MetadataExt;
                match e.metadata() {
                    Ok(meta) if meta.file_attributes() & 0x400 == 0 => {}
                    Ok(_) => {
                        blocked.insert(provider_key(&e.path()));
                        skipped(log, &e.path(), "Reparse points are not supported")?;
                        continue;
                    }
                    Err(error) => {
                        blocked.insert(provider_key(&e.path()));
                        skipped(log, &e.path(), error)?;
                        continue;
                    }
                }
            }
            if ty.is_dir() {
                walk(&e.path(), depth + 1, out, blocked, log)?
            } else if [".pak", ".utoc", ".ucas", ".tlcaddon.json"]
                .iter()
                .any(|ext| name.ends_with(ext))
            {
                out.push(e.path());
            }
        }
        Ok(())
    }
    let mut paths = vec![];
    let mut blocked = HashSet::new();
    walk(root, 0, &mut paths, &mut blocked, log)?;
    paths.retain(|path| !blocked.contains(&provider_key(path)));
    paths.sort();
    Ok(paths)
}
fn provider_key(path: &Path) -> String {
    let path = normalized(path).to_lowercase();
    for suffix in [".tlcaddon.json", ".pak", ".utoc", ".ucas"] {
        if let Some(stem) = path.strip_suffix(suffix) {
            return stem.into();
        }
    }
    path
}
fn fingerprint(paths: &[PathBuf], log: &Arc<Mutex<File>>) -> Result<(Vec<PathBuf>, String)> {
    let mut h = Sha256::new();
    h.update(VERSION);
    h.update(env!("ASSETBRIDGE_READER_ID"));
    h.update(include_bytes!("../../common/templates/feature.zen"));
    for code in [
        include_str!("lib.rs"),
        include_str!("feature.rs"),
        include_str!("../../common/package_discovery.rs"),
        include_str!("../lua/discover.lua"),
        include_str!("../../common/lua/registry_codec.lua"),
        include_str!("../../Scripts/binary.lua"),
        include_str!("../../Scripts/containers.lua"),
        include_str!("../../Scripts/json.lua"),
        include_str!("../Cargo.lock"),
    ] {
        h.update(code);
    }
    let mut providers = BTreeMap::<String, Vec<PathBuf>>::new();
    for path in paths {
        providers
            .entry(provider_key(path))
            .or_default()
            .push(path.clone());
    }
    let mut accepted = Vec::new();
    for (provider, files) in providers {
        h.update(&provider);
        h.update([0]);
        let result = (|| -> Result<Sha256> {
            ensure!(
                accepted.len() + files.len() <= 1024,
                "Mod input file limit 1024 reached"
            );
            let mut group = Sha256::new();
            for path in &files {
                group.update(normalized(path));
                group.update([0]);
                let meta = fs::metadata(path)?;
                group.update(meta.len().to_le_bytes());
                if path
                    .extension()
                    .is_some_and(|s| s.eq_ignore_ascii_case("ucas"))
                {
                    group.update(format!("{:?}", meta.modified()?));
                } else {
                    group.update(hash(path)?);
                }
            }
            Ok(group)
        })();
        match result {
            Ok(group) => {
                h.update([1]);
                h.update(group.finalize());
                accepted.extend(files);
            }
            Err(error) => {
                h.update([0]);
                // Failed inputs remain in the fingerprint so fixing/removing a mod
                // invalidates the cache, while unrelated providers can still run.
                h.update(error.to_string());
                skipped(
                    log,
                    Path::new(&provider),
                    format!("entire provider skipped: {error:#}"),
                )?;
            }
        }
    }
    accepted.sort();
    Ok((accepted, format!("{:x}", h.finalize())))
}
fn check_owned(path: &Path) -> Result<()> {
    ensure!(
        !fs::symlink_metadata(path)?.file_type().is_symlink(),
        "Refusing linked output folder"
    );
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        ensure!(
            fs::metadata(path)?.file_attributes() & 0x400 == 0,
            "Refusing reparse output folder"
        );
    }
    for e in fs::read_dir(path)? {
        let e = e?;
        ensure!(
            e.file_type()?.is_file() && OWNED.contains(&e.file_name().to_string_lossy().as_ref()),
            "Unexpected file in reserved output directory: {}",
            e.path().display()
        );
    }
    Ok(())
}
fn clean_owned(path: &Path) -> Result<()> {
    if !path.exists() {
        return Ok(());
    }
    check_owned(path)?;
    for name in OWNED {
        let file = path.join(name);
        if file.exists() {
            fs::remove_file(file)?;
        }
    }
    fs::remove_dir(path)?;
    Ok(())
}
fn write_file(path: &Path, b: &[u8]) -> Result<()> {
    let mut f = File::create(path)?;
    f.write_all(b)?;
    f.sync_all()?;
    Ok(())
}
fn pak(path: &Path, files: &[(String, Vec<u8>)]) -> Result<()> {
    fn u32(b: &mut Vec<u8>, v: u32) {
        b.extend(v.to_le_bytes())
    }
    fn u64(b: &mut Vec<u8>, v: u64) {
        b.extend(v.to_le_bytes())
    }
    fn string(b: &mut Vec<u8>, s: &str) {
        u32(b, (s.len() + 1) as u32);
        b.extend(s.as_bytes());
        b.push(0)
    }
    fn header(offset: u64, data: &[u8]) -> Vec<u8> {
        let mut b = Vec::new();
        u64(&mut b, offset);
        u64(&mut b, data.len() as u64);
        u64(&mut b, data.len() as u64);
        u32(&mut b, 0);
        b.extend(Sha1::digest(data));
        b.push(0);
        u32(&mut b, 0);
        b
    }
    let mut out = Vec::new();
    let mut index = Vec::new();
    string(&mut index, "../../../");
    u32(&mut index, files.len() as u32);
    for (name, data) in files {
        string(&mut index, name);
        index.extend(header(out.len() as u64, data));
        out.extend(header(0, data));
        out.extend(data);
    }
    let offset = out.len() as u64;
    out.extend(&index);
    out.extend([0u8; 17]);
    u32(&mut out, 0x5a6f12e1);
    u32(&mut out, 7);
    u64(&mut out, offset);
    u64(&mut out, index.len() as u64);
    out.extend(Sha1::digest(&index));
    write_file(path, &out)
}
fn discover(
    paths: &[PathBuf],
    log: Arc<Mutex<File>>,
) -> Result<(Vec<u8>, Vec<Entry>, Vec<String>)> {
    let lua = Lua::new();
    lua.set_memory_limit(384 * 1024 * 1024).map_err(lua_error)?;
    let g = lua.globals();
    let package_log = log.clone();
    let warnings = Arc::new(Mutex::new(Vec::new()));
    let package_warnings = warnings.clone();
    let lua_warnings = warnings.clone();
    g.set(
        "AB_Paths",
        lua.create_sequence_from(paths.iter().map(|p| normalized(p)))
            .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    g.set(
        "AB_PackageRecords",
        lua.create_function(move |_, path: String| {
            let discovery = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                package_discovery::discover(Path::new(&path))
            }))
            .map_err(|_| lua_error("Malformed container: package reader rejected its header"))?
            .map_err(lua_error)?;
            let mut log = package_log.lock().unwrap();
            for diagnostic in &discovery.diagnostics {
                let line = format!("Skipped package {} in {}: {}", diagnostic.package, path, diagnostic.reason);
                writeln!(log, "{line}").map_err(lua_error)?;
                package_warnings.lock().unwrap().push(line);
            }
            writeln!(log, "Package header discovery {}: {} packages scanned, {} primary records, {} unresolved classes",
                path, discovery.packages_scanned, discovery.records.len(), discovery.unresolved_classes)
                .map_err(lua_error)?;
            serde_json::to_string(&discovery).map_err(lua_error)
        })
        .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    g.set(
        "AB_Log",
        lua.create_function(move |_, s: String| {
            writeln!(log.lock().unwrap(), "{s}").map_err(lua_error)?;
            if warning_line(&s) {
                lua_warnings.lock().unwrap().push(s);
            }
            Ok(())
        })
        .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    g.set(
        "AB_Exists",
        lua.create_function(|_, s: String| Ok(Path::new(&s).is_file()))
            .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    g.set(
        "AB_ReadFile",
        lua.create_function(|lua, (s, n): (String, u64)| {
            lua.create_string(bytes(Path::new(&s), n.min(LIMIT)).map_err(lua_error)?)
        })
        .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    g.set(
        "AB_Range",
        lua.create_function(|lua, (s, offset, n): (String, u64, usize)| {
            if n as u64 > LIMIT {
                return Err(lua_error("Read exceeds limit"));
            }
            let mut f = File::open(s).map_err(lua_error)?;
            let size = f.metadata().map_err(lua_error)?.len();
            if offset > size || n as u64 > size - offset {
                return Err(lua_error("File range out of bounds"));
            }
            f.seek(SeekFrom::Start(offset)).map_err(lua_error)?;
            let mut b = vec![0; n];
            f.read_exact(&mut b).map_err(lua_error)?;
            lua.create_string(b)
        })
        .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    g.set(
        "AB_Size",
        lua.create_function(|_, s: String| Ok(fs::metadata(s).map_err(lua_error)?.len()))
            .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    g.set(
        "AB_NameBatch",
        lua.create_function(|lua, names: Vec<String>| {
            let mut b = Vec::new();
            retoc::name_map::write_name_batch(&mut b, &names).map_err(lua_error)?;
            lua.create_string(b)
        })
        .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    fn unescape(s: mlua::String) -> mlua::Result<Vec<u8>> {
        let bytes = s.as_bytes();
        let mut b = Vec::new();
        let mut i = 0;
        while i < bytes.len() {
            let c = bytes[i];
            if c == 1 {
                i += 1;
                if i >= bytes.len() || !(1..=2).contains(&bytes[i]) {
                    return Err(lua_error("Invalid binary escape"));
                }
                b.push(bytes[i] - 1)
            } else {
                b.push(c)
            }
            i += 1
        }
        Ok(b)
    }
    g.set(
        "TLC_SHA1Escaped",
        lua.create_function(|lua, s: mlua::String| lua.create_string(Sha1::digest(unescape(s)?)))
            .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    g.set(
        "TLC_InflateZlibEscaped",
        lua.create_function(|lua, (s, size): (mlua::String, usize)| {
            if size as u64 > LIMIT {
                return Err(lua_error("Inflated data exceeds limit"));
            }
            let b = unescape(s)?;
            let mut out = Vec::new();
            flate2::read::ZlibDecoder::new(b.as_slice())
                .take(size as u64 + 1)
                .read_to_end(&mut out)
                .map_err(lua_error)?;
            if out.len() != size {
                return Err(lua_error("Inflated size mismatch"));
            }
            lua.create_string(out)
        })
        .map_err(lua_error)?,
    )
    .map_err(lua_error)?;
    let loaded: Table = g
        .get::<Table>("package")
        .map_err(lua_error)?
        .get("loaded")
        .map_err(lua_error)?;
    for (name, code) in [
        ("binary", include_str!("../../Scripts/binary.lua")),
        ("containers", include_str!("../../Scripts/containers.lua")),
        ("json", include_str!("../../Scripts/json.lua")),
        ("registry_codec", include_str!("../../common/lua/registry_codec.lua")),
    ] {
        let module: Value = lua.load(code).set_name(name).eval().map_err(lua_error)?;
        loaded.set(name, module).map_err(lua_error)?;
    }
    lua.load("require('binary').with_file=function(path,fn) return fn(function(offset,n) return AB_Range(path,offset,n) end,AB_Size(path)) end").exec().map_err(lua_error)?;
    let (registry, json): (mlua::String, String) = lua
        .load(include_str!("../lua/discover.lua"))
        .set_name("discovery")
        .eval()
        .map_err(lua_error)?;
    let entries: Vec<Entry> =
        serde_json::from_str(&json).or_else(|e| if json == "{}" { Ok(vec![]) } else { Err(e) })?;
    let diagnostics = warnings.lock().unwrap().clone();
    Ok((registry.as_bytes().to_vec(), entries, diagnostics))
}

/// Called before Unreal enumerates Content/Paks. `voyage` is the game's Voyage directory.
pub fn run(voyage: &Path) -> Result<()> {
    let start = std::time::Instant::now();
    let saved = voyage.join("Saved/AssetBridge");
    fs::create_dir_all(&saved)?;
    let log = Arc::new(Mutex::new(File::create(saved.join("AssetBridge.log"))?));
    writeln!(
        log.lock().unwrap(),
        "AssetBridge {VERSION} â€” native Game Features generator"
    )?;
    let mods = voyage.join("Content/Paks/~mods");
    let live = mods.join("AssetBridge");
    let stage = saved.join("staging");
    let retired = saved.join("retired");
    let result = (|| -> Result<()> {
        let inventory_paths = inventory(&mods, &log)?;
        let (paths, fingerprint) = fingerprint(&inventory_paths, &log)?;
        if let Ok(b) = bytes(&live.join(MARKER), 4 * 1024 * 1024) {
            if let Ok(cache) = serde_json::from_slice::<Cache>(&b) {
                if cache.owner == "AssetBridge"
                    && cache.version == VERSION
                    && cache.fingerprint == fingerprint
                    && cache.outputs.len() == 3
                    && cache.outputs.iter().enumerate().all(|(i, (name, digest))| {
                        name == OWNED[i]
                            && hash(&live.join(name)).is_ok_and(|actual| actual == *digest)
                    })
                {
                    for diagnostic in &cache.diagnostics {
                        writeln!(log.lock().unwrap(), "{diagnostic}")?;
                    }
                    writeln!(
                        log.lock().unwrap(),
                        "Cache verified: {} assets; {:.3}s",
                        cache.assets.len(),
                        start.elapsed().as_secs_f64()
                    )?;
                    return Ok(());
                }
            }
        }
        clean_owned(&retired)?;
        if live.exists() {
            check_owned(&live)?;
            fs::rename(&live, &retired)
                .context("Cannot retire old generated content (another game may be running)")?;
        }
        clean_owned(&stage)?;
        fs::create_dir(&stage)?;
        let (registry, entries, diagnostics) = discover(&paths, log.clone())?;
        if entries.is_empty() {
            clean_owned(&stage)?;
            clean_owned(&retired)?;
            writeln!(
                log.lock().unwrap(),
                "No supported addon primary assets; generated content removed"
            )?;
            return Ok(());
        }
        feature::write(&stage.join(format!("{STEM}.utoc")), &entries)?;
        let descriptor = serde_json::json!({"FileVersion":3,"Version":1,"VersionName":VERSION,"FriendlyName":"AssetBridge",
            "CanContainContent":true,"EnabledByDefault":true,"ExplicitlyLoaded":false,"Installed":true,
            "BuiltInInitialFeatureState":"Active","Plugins":[{"Name":"GameFeatures","Enabled":true}]});
        let plugin = format!("Voyage/Plugins/GameFeatures/{0}/{0}.uplugin", feature::NAME);
        let manifest = serde_json::json!({"Contents":[{"File":format!("../../../{plugin}"),"Descriptor":descriptor}]});
        pak(
            &stage.join(format!("{STEM}.pak")),
            &[
                (
                    format!("Voyage/Plugins/{}.upluginmanifest", feature::NAME),
                    serde_json::to_vec(&manifest)?,
                ),
                (plugin, serde_json::to_vec(&descriptor)?),
                (
                    format!(
                        "Voyage/Plugins/GameFeatures/{}/AssetRegistry.bin",
                        feature::NAME
                    ),
                    registry,
                ),
            ],
        )?;
        let outputs = OWNED[..3]
            .iter()
            .map(|name| Ok((name.to_string(), hash(&stage.join(name))?)))
            .collect::<Result<_>>()?;
        let cache = Cache {
            owner: "AssetBridge".into(),
            version: VERSION.into(),
            fingerprint: fingerprint.clone(),
            outputs,
            assets: entries,
            diagnostics,
        };
        write_file(&stage.join(MARKER), &serde_json::to_vec_pretty(&cache)?)?;
        ensure!(
            inventory(&mods, &log)? == inventory_paths
                && self::fingerprint(&inventory_paths, &log)?.1 == fingerprint,
            "Addons changed during generation; restart the game"
        );
        fs::create_dir_all(&mods)?;
        fs::rename(&stage, &live).context("Cannot publish generated plugin")?;
        clean_owned(&retired)?;
        writeln!(
            log.lock().unwrap(),
            "Generated {} primary records in {:.3}s",
            cache.assets.len(),
            start.elapsed().as_secs_f64()
        )?;
        Ok(())
    })();
    if let Err(ref e) = result {
        let _ = writeln!(log.lock().unwrap(), "FAILED: {e:#}");
        let _ = clean_owned(&stage);
    }
    result
}
#[unsafe(no_mangle)]
pub unsafe extern "C" fn AssetBridgeRun(path: *const u16, length: usize) -> i32 {
    if path.is_null() || length > 32767 {
        return 0;
    }
    #[cfg(windows)]
    {
        use std::os::windows::ffi::OsStringExt;
        let path = PathBuf::from(std::ffi::OsString::from_wide(unsafe {
            std::slice::from_raw_parts(path, length)
        }));
        match std::panic::catch_unwind(|| run(&path)) {
            Ok(Ok(())) => 1,
            _ => 0,
        }
    }
    #[cfg(not(windows))]
    {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn codec_lua() -> Result<Lua> {
        let lua = Lua::new();
        lua.globals().set(
            "AB_NameBatch",
            lua.create_function(|lua, names: Vec<String>| {
                let mut bytes = Vec::new();
                retoc::name_map::write_name_batch(&mut bytes, &names).map_err(lua_error)?;
                lua.create_string(bytes)
            })?,
        )?;
        let loaded: Table = lua.globals().get::<Table>("package")?.get("loaded")?;
        for (name, code) in [
            ("binary", include_str!("../../Scripts/binary.lua")),
            ("json", include_str!("../../Scripts/json.lua")),
            ("registry_codec", include_str!("../../common/lua/registry_codec.lua")),
        ] {
            loaded.set(name, lua.load(code).eval::<Value>()?)?;
        }
        Ok(lua)
    }
    #[test]
    fn registry_preserves_all_tag_kinds_numbered_names_bundles_and_flags() -> Result<()> {
        let lua = codec_lua()?;
        ensure!(
            lua.load(include_str!("../lua/test_codec.lua"))
                .eval::<bool>()?
        );
        Ok(())
    }
    #[test]
    fn oversized_header_provider_is_skipped_without_blocking_a_healthy_provider() -> Result<()> {
        let lua = codec_lua()?;
        lua.load(r#"
            package.loaded.containers={utoc=function() return {} end}
            AB_Paths={'/mods/a_large.utoc','/mods/z_healthy.utoc'}
            AB_Exists=function() return true end
            diagnostics={}
            AB_Log=function(line) diagnostics[#diagnostics+1]=line end
            AB_PackageRecords=function(path)
                local count=path:find('a_large',1,true) and 4097 or 1
                local records={}
                for index=1,count do
                    local object='DA_Item_'..index
                    records[#records+1]={type='Item',id='Item:'..object,path='/Game/Test/'..object..'.'..object,
                        package='/Game/Test/'..object,package_path='/Game/Test',object=object,
                        class_package='/Script/Voyage',class_name='VoyageItem',flags=0}
                end
                return require('json').encode({records=records})
            end
        "#).exec()?;
        let (_, json): (mlua::String, String) =
            lua.load(include_str!("../lua/discover.lua")).eval()?;
        let entries: Vec<Entry> = serde_json::from_str(&json)?;
        ensure!(entries.len() == 1 && entries[0].provider == "/mods/z_healthy");
        let diagnostics: Vec<String> = lua.globals().get("diagnostics")?;
        ensure!(
            diagnostics
                .iter()
                .any(|line| line.contains("a_large") && line.contains("exceeds 4096"))
        );
        Ok(())
    }
    fn fixture_root(name: &str) -> Result<PathBuf> {
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)?
            .as_nanos();
        let path =
            std::env::temp_dir().join(format!("AssetBridge-{name}-{}-{stamp}", std::process::id()));
        fs::create_dir_all(&path)?;
        Ok(path)
    }
    fn registry_fixture(objects: &[&str]) -> Result<Vec<u8>> {
        let lua = codec_lua()?;
        lua.globals().set(
            "objects",
            lua.create_sequence_from(objects.iter().copied())?,
        )?;
        let result: mlua::String = lua.load(r#"
            local entries={}
            for _,object in ipairs(objects) do
                entries[#entries+1]={package_path='/Game/Test-Folder',class_package='/Script/Voyage',
                    class_name='VoyageItem',package='/Game/Test-Folder/'..object,object=object,
                    tags={{'PrimaryAssetType',{3,'Item'}},{'PrimaryAssetName',{3,object}}}}
            end
            return require('registry_codec').write(entries,24)
        "#).eval()?;
        Ok(result.as_bytes().to_vec())
    }
    fn addon_fixture(mods: &Path, name: &str, objects: &[&str]) -> Result<PathBuf> {
        let path = mods.join(format!("{name}.pak"));
        let mut files = vec![(
            "Voyage/AssetRegistry.bin".into(),
            registry_fixture(objects)?,
        )];
        for object in objects {
            files.push((
                format!("Voyage/Content/Test-Folder/{object}.uasset"),
                b"discovery fixture".to_vec(),
            ));
        }
        pak(&path, &files)?;
        Ok(path)
    }
    fn header_only_fixture(mods: &Path, name: &str) -> Result<()> {
        use retoc::{
            EIoChunkType, FIoChunkId, FPackageId, UEPath, container_header::StoreEntry,
            iostore_writer::IoStoreWriter, script_objects::FPackageObjectIndex,
            version::EngineVersion, zen::FZenPackageHeader,
        };
        use std::io::Cursor;
        let engine = EngineVersion::UE5_7;
        let hv = engine.container_header_version();
        let mut header = FZenPackageHeader::deserialize(
            &mut Cursor::new(include_bytes!("../../common/templates/feature.zen")),
            None,
            engine.toc_version(),
            hv,
            None,
        )?;
        let package = "/Game/Mods/Hyphen-Test/DA_Item-Hyphen";
        header.summary.name = header.name_map.store(package);
        header.export_map[0].object_name = header.name_map.store("DA_Item-Hyphen");
        header.export_map[0].class_index =
            FPackageObjectIndex::create_script_import("/Script/Voyage.VoyageItem");
        header.export_map[0].object_flags = 3;
        header.export_map[0].cooked_serial_size = 1;
        let mut store = StoreEntry::default();
        let mut bytes = Cursor::new(Vec::new());
        header.serialize(&mut bytes, &mut store, hv)?;
        let mut bytes = bytes.into_inner();
        bytes.push(0); // Discovery reads export metadata without interpreting properties.
        let id = |package: &str| {
            FPackageId(cityhasher::hash(
                package
                    .to_lowercase()
                    .encode_utf16()
                    .flat_map(|v| v.to_le_bytes())
                    .collect::<Vec<_>>(),
            ))
        };
        let mut writer = IoStoreWriter::new(
            &mods.join(format!("{name}.utoc")),
            engine.toc_version(),
            Some(hv),
            "../../../".into(),
        )?;
        writer.write_package_chunk(
            FIoChunkId::from_package_id(id(package), 0, EIoChunkType::ExportBundleData),
            Some(UEPath::new(
                "../../../Voyage/Content/Mods/Hyphen-Test/DA_Item-Hyphen.uasset",
            )),
            &bytes,
            &store,
        )?;
        writer.write_package_chunk(
            FIoChunkId::from_package_id(id("/Game/Mods/Broken"), 0, EIoChunkType::ExportBundleData),
            Some(UEPath::new("../../../Voyage/Content/Mods/Broken.uasset")),
            b"truncated package",
            &StoreEntry::default(),
        )?;
        writer.finalize()?;
        pak(&mods.join(format!("{name}.pak")), &[])?;
        Ok(())
    }
    #[test]
    fn native_package_headers_discover_hyphens_without_registry_or_json() -> Result<()> {
        let root = fixture_root("registry-free-hyphens")?;
        let mods = root.join("Content/Paks/~mods");
        fs::create_dir_all(&mods)?;
        header_only_fixture(&mods, "Header_Only")?;
        run(&root)?;
        let cache: Cache =
            serde_json::from_slice(&fs::read(mods.join("AssetBridge").join(MARKER))?)?;
        ensure!(cache.assets.len() == 1 && cache.assets[0].id == "Item:DA_Item-Hyphen");
        let log = fs::read_to_string(root.join("Saved/AssetBridge/AssetBridge.log"))?;
        ensure!(log.contains("Package headers supplied 1") && log.contains("Skipped package"));
        Ok(())
    }
    #[test]
    fn partial_registry_and_manifest_supplement_each_other_and_package_headers() -> Result<()> {
        let root = fixture_root("partial-metadata")?;
        let mods = root.join("Content/Paks/~mods");
        fs::create_dir_all(&mods)?;
        header_only_fixture(&mods, "Partial")?;
        addon_fixture(&mods, "Partial", &["DA_Registry"])?;
        fs::write(
            mods.join("Partial.tlcaddon.json"),
            serde_json::to_vec(&serde_json::json!({
                "schema":1,"addon":"Partial","container":"Partial","assets":[
                    {"type":"Item","id":"Item:DA_Registry","path":"/Game/Test-Folder/DA_Registry.DA_Registry"},
                    {"type":"Item","id":"Item:DA_FromJson","path":"/Game/Test-Folder/DA_FromJson.DA_FromJson"}
                ]
            }))?,
        )?;
        run(&root)?;
        let cache: Cache =
            serde_json::from_slice(&fs::read(mods.join("AssetBridge").join(MARKER))?)?;
        ensure!(cache.assets.len() == 3);
        for id in [
            "Item:DA_Registry",
            "Item:DA_Item-Hyphen",
            "Item:DA_FromJson",
        ] {
            ensure!(
                cache.assets.iter().any(|e| e.id == id),
                "Missing supplemental discovery record {id}"
            );
        }
        let log = fs::read_to_string(root.join("Saved/AssetBridge/AssetBridge.log"))?;
        ensure!(
            log.contains("Package headers supplied 1") && log.contains("JSON fallback supplied 1")
        );
        Ok(())
    }
    #[test]
    fn hyphen_names_and_invalid_providers_do_not_block_subsequent_addons() -> Result<()> {
        let root = fixture_root("discovery-isolation")?;
        let mods = root.join("Content/Paks/~mods");
        fs::create_dir_all(&mods)?;
        // A parser failure, a valid hyphenated record, and a provider with one
        // valid and one invalid record must not prevent the final valid addon.
        fs::write(mods.join("A_Broken.pak"), b"not a pak")?;
        addon_fixture(&mods, "B_Hyphen", &["DA-Hyphen_2"])?;
        addon_fixture(&mods, "C_Invalid", &["DA_Atomic", "DA.Invalid"])?;
        addon_fixture(&mods, "Z_Healthy", &["DA_Later"])?;
        run(&root)?;
        let cache: Cache =
            serde_json::from_slice(&fs::read(mods.join("AssetBridge").join(MARKER))?)?;
        ensure!(
            cache.assets.len() == 2,
            "Invalid provider partially committed or healthy addon missing"
        );
        ensure!(cache.assets.iter().any(|e| e.id == "Item:DA-Hyphen_2"));
        ensure!(cache.assets.iter().any(|e| e.id == "Item:DA_Later"));
        let log = fs::read_to_string(root.join("Saved/AssetBridge/AssetBridge.log"))?;
        ensure!(log.contains("Skipped automatic discovery") && log.contains("a_broken"));
        ensure!(log.contains("c_invalid") && log.contains("Noncanonical asset path"));
        Ok(())
    }
    #[test]
    fn malformed_manifest_is_atomic_and_later_metadata_provider_wins() -> Result<()> {
        let root = fixture_root("manifest-isolation")?;
        let mods = root.join("Content/Paks/~mods");
        fs::create_dir_all(&mods)?;
        addon_fixture(&mods, "A_First", &["DA_Shared"])?;
        addon_fixture(&mods, "Z_Last", &["DA_Shared", "DA_Later"])?;
        for extension in ["pak", "utoc", "ucas"] {
            fs::write(
                mods.join(format!("M_Invalid.{extension}")),
                b"invalid container",
            )?;
        }
        fs::write(
            mods.join("M_Invalid.tlcaddon.json"),
            serde_json::to_vec(&serde_json::json!({
                "schema":1,"addon":"Invalid","container":"M_Invalid","assets":[
                    {"type":"Item","id":"Item:DA_Partial","path":"/Game/Test/DA_Partial.DA_Partial"},
                    {"type":"Item","id":"Item:Bad","path":"/Game/../Bad.Bad"}
                ]
            }))?,
        )?;
        run(&root)?;
        let cache: Cache =
            serde_json::from_slice(&fs::read(mods.join("AssetBridge").join(MARKER))?)?;
        ensure!(cache.assets.len() == 2);
        ensure!(cache.assets.iter().all(|e| e.provider.ends_with("/z_last")));
        let log = fs::read_to_string(root.join("Saved/AssetBridge/AssetBridge.log"))?;
        ensure!(log.contains("Rejected JSON fallback") && log.contains("M_Invalid"));
        ensure!(log.contains("Primary metadata override Item:DA_Shared"));
        ensure!(
            log.contains("MERGE SKIPPED /game/test-folder/da_shared")
                && log.contains("normal engine replacement priority applies")
        );
        run(&root)?;
        let replayed = fs::read_to_string(root.join("Saved/AssetBridge/AssetBridge.log"))?;
        ensure!(
            replayed.contains("Cache verified")
                && replayed.contains("Rejected JSON fallback")
                && replayed.contains("MERGE SKIPPED /game/test-folder/da_shared")
                && replayed.contains("Primary metadata override Item:DA_Shared"),
            "Cache reuse lost actionable skip/conflict diagnostics"
        );
        Ok(())
    }
    #[test]
    #[cfg(windows)]
    fn locked_input_skips_entire_provider_and_preserves_other_addons() -> Result<()> {
        use std::os::windows::fs::OpenOptionsExt;
        let root = fixture_root("locked-input")?;
        let mods = root.join("Content/Paks/~mods");
        fs::create_dir_all(&mods)?;
        let blocked = addon_fixture(&mods, "A_Locked", &["DA_Locked"])?;
        addon_fixture(&mods, "Z_Healthy", &["DA_Later"])?;
        let locked = fs::OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(blocked)?;
        run(&root)?;
        let cache: Cache =
            serde_json::from_slice(&fs::read(mods.join("AssetBridge").join(MARKER))?)?;
        ensure!(cache.assets.len() == 1 && cache.assets[0].id == "Item:DA_Later");
        let log = fs::read_to_string(root.join("Saved/AssetBridge/AssetBridge.log"))?;
        ensure!(log.contains("a_locked") && log.contains("entire provider skipped"));
        drop(locked);
        run(&root)?;
        let cache: Cache =
            serde_json::from_slice(&fs::read(mods.join("AssetBridge").join(MARKER))?)?;
        ensure!(
            cache.assets.len() == 2,
            "Unlocked provider did not invalidate the cache"
        );
        Ok(())
    }
}
