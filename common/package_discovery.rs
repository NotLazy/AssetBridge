//! Registry-independent discovery from cooked Zen package export tables.
//!
//! This reader does not interpret unversioned property payloads. It can identify
//! the game's native Item/Skill classes from their stable script-object hashes,
//! and follows cooked Blueprint superclass references within the same container.
//! A class whose superclass lives outside that container is reported unresolved;
//! neither a filename nor a directory is treated as evidence of an asset type.
use anyhow::{Context, Result, bail, ensure};
use retoc::{
    Config, EIoChunkType, FIoChunkId, FPackageId,
    iostore::{self, IoStoreTrait},
    script_objects::{FPackageObjectIndex, FPackageObjectIndexType},
    zen::FZenPackageHeader,
};
use serde::Serialize;
use std::{
    collections::{HashMap, HashSet},
    fs,
    io::{Cursor, Read},
    panic::{AssertUnwindSafe, catch_unwind},
    path::Path,
    sync::Arc,
};

const MAX_CHUNK_BYTES: u64 = 64 * 1024 * 1024;
const MAX_TOC_BYTES: u64 = 64 * 1024 * 1024;
const MAX_PACKAGES: usize = 100_000;
const MAX_CLASS_DEPTH: usize = 32;

#[derive(Debug, Clone, Serialize)]
pub struct PackageRecord {
    #[serde(rename = "type")]
    pub kind: String,
    pub id: String,
    pub path: String,
    pub package: String,
    pub package_path: String,
    pub object: String,
    pub class_package: String,
    pub class_name: String,
    pub class: String,
    pub flags: u32,
}

#[derive(Debug, Clone, Serialize)]
pub struct Diagnostic {
    pub package: String,
    pub reason: String,
}

#[derive(Debug, Default, Serialize)]
pub struct Discovery {
    pub records: Vec<PackageRecord>,
    pub diagnostics: Vec<Diagnostic>,
    pub packages_scanned: usize,
    pub ignored_exports: usize,
    pub unresolved_classes: usize,
}

struct Reader<'a> {
    store: &'a dyn IoStoreTrait,
    sizes: HashMap<FIoChunkId, u64>,
    headers: HashMap<FPackageId, Arc<FZenPackageHeader>>,
}
impl Reader<'_> {
    fn header(&mut self, id: FPackageId) -> Result<Arc<FZenPackageHeader>> {
        if let Some(h) = self.headers.get(&id) {
            return Ok(h.clone());
        }
        let chunk = FIoChunkId::from_package_id(id, 0, EIoChunkType::ExportBundleData)
            .with_version(
                self.store
                    .container_file_version()
                    .context("Missing container version")?,
            );
        let size = self
            .sizes
            .get(&chunk)
            .context("Class package is outside this container")?;
        ensure!(
            *size <= MAX_CHUNK_BYTES,
            "Package exceeds discovery byte limit"
        );
        let bytes = self.store.read(chunk)?;
        ensure!(
            bytes.len() as u64 <= MAX_CHUNK_BYTES,
            "Package grew beyond discovery byte limit"
        );
        let h = Arc::new(FZenPackageHeader::deserialize(
            &mut Cursor::new(bytes),
            self.store.package_store_entry(id),
            self.store
                .container_file_version()
                .context("Missing container version")?,
            self.store
                .container_header_version()
                .context("Missing package header version")?,
            None,
        )?);
        ensure!(
            h.export_map.len() <= MAX_PACKAGES,
            "Export count exceeds discovery limit"
        );
        self.headers.insert(id, h.clone());
        Ok(h)
    }
    fn class_kind(
        &mut self,
        package: FPackageId,
        index: FPackageObjectIndex,
        seen: &mut HashSet<(FPackageId, u64)>,
    ) -> Result<Option<&'static str>> {
        if index == FPackageObjectIndex::create_script_import("/Script/Voyage.VoyageItem") {
            return Ok(Some("Item"));
        }
        if index == FPackageObjectIndex::create_script_import("/Script/Voyage.VoyageSkill") {
            return Ok(Some("Skill"));
        }
        if index.is_null() || index.kind() == FPackageObjectIndexType::ScriptImport {
            // Other native classes cannot be inferred to derive from Item/Skill.
            return Ok(None);
        }
        ensure!(
            seen.len() < MAX_CLASS_DEPTH,
            "Class inheritance exceeds discovery depth limit"
        );
        ensure!(
            seen.insert((package, index.to_raw())),
            "Cyclic class inheritance"
        );
        let h = self.header(package)?;
        let (class_package, class_header, export_index) = if let Some(export) = index.export() {
            (package, h.clone(), export as usize)
        } else if let Some(reference) = index.package_import() {
            let target = *h
                .imported_packages
                .get(reference.imported_package_index as usize)
                .context("Class imported-package index is out of range")?;
            let hash = h
                .imported_public_export_hashes
                .get(reference.imported_public_export_hash_index as usize)
                .context("Class public-export hash index is out of range")?;
            let target_header = self.header(target)?;
            let export = target_header
                .export_map
                .iter()
                .position(|e| e.public_export_hash == *hash)
                .context("Class public export was not found")?;
            (target, target_header, export)
        } else {
            bail!("Unsupported class reference");
        };
        let class_export = class_header
            .export_map
            .get(export_index)
            .context("Class export index is out of range")?;
        self.class_kind(class_package, class_export.super_index, seen)
    }
    fn class_identity(
        &mut self,
        package: FPackageId,
        index: FPackageObjectIndex,
        kind: &str,
    ) -> Result<(String, String)> {
        if index.kind() == FPackageObjectIndexType::ScriptImport {
            return Ok(("/Script/Voyage".into(), format!("Voyage{kind}")));
        }
        let h = self.header(package)?;
        let (target, export) = if let Some(export) = index.export() {
            (h.clone(), export as usize)
        } else if let Some(reference) = index.package_import() {
            let id = *h
                .imported_packages
                .get(reference.imported_package_index as usize)
                .context("Class imported-package index is out of range")?;
            let hash = h
                .imported_public_export_hashes
                .get(reference.imported_public_export_hash_index as usize)
                .context("Class public-export hash index is out of range")?;
            let target = self.header(id)?;
            let export = target
                .export_map
                .iter()
                .position(|e| e.public_export_hash == *hash)
                .context("Class public export was not found")?;
            (target, export)
        } else {
            bail!("Unsupported class reference");
        };
        let export = target
            .export_map
            .get(export)
            .context("Class export index is out of range")?;
        Ok((
            target.package_name(),
            target.name_map.get(export.object_name).to_string(),
        ))
    }
    fn package_records(&mut self, id: FPackageId, out: &mut Discovery) -> Result<()> {
        let h = self.header(id)?;
        let package = h.package_name();
        ensure!(
            package.len() <= 4096,
            "Package name exceeds discovery limit"
        );
        if !package.starts_with("/Game/") {
            return Ok(());
        }
        let package_path = package.rsplit_once('/').context("Invalid package path")?.0;
        for e in &h.export_map {
            // Public standalone top-level objects only. CDOs, archetypes and
            // transient objects must never become accidental primary assets.
            if !e.outer_index.is_null()
                || e.object_flags & 3 != 3
                || e.object_flags & (0x10 | 0x20 | 0x40) != 0
            {
                continue;
            }
            let kind = match self.class_kind(id, e.class_index, &mut HashSet::new()) {
                Ok(Some(kind)) => kind,
                Ok(None) => {
                    out.ignored_exports += 1;
                    continue;
                }
                Err(error) => {
                    out.unresolved_classes += 1;
                    out.diagnostics.push(Diagnostic {
                        package: package.clone(),
                        reason: format!("Unresolved asset class: {error:#}"),
                    });
                    continue;
                }
            };
            let object = h.name_map.get(e.object_name).to_string();
            ensure!(object.len() <= 1024, "Object name exceeds discovery limit");
            if e.class_index.kind() != FPackageObjectIndexType::ScriptImport {
                out.unresolved_classes += 1;
                out.diagnostics.push(Diagnostic { package: package.clone(), reason: "Blueprint-derived primary asset requires registry metadata: its GetPrimaryAssetId may override the native identity".into() });
                continue;
            }
            let (class_package, class_name) = self.class_identity(id, e.class_index, kind)?;
            out.records.push(PackageRecord {
                kind: kind.into(),
                id: format!("{kind}:{object}"),
                path: format!("{package}.{object}"),
                package: package.clone(),
                package_path: package_path.into(),
                object,
                class: format!("{class_package}.{class_name}"),
                class_package,
                class_name,
                flags: h.summary.package_flags,
            });
            ensure!(
                out.records.len() <= 4096,
                "Provider primary asset count exceeds 4096"
            );
        }
        Ok(())
    }
}

/// Read one .utoc/.ucas container without requiring AssetRegistry.bin or JSON.
/// Container errors are returned to the caller; individual bad packages are
/// isolated and appear in diagnostics while other packages continue.
pub fn discover(path: &Path) -> Result<Discovery> {
    let length = fs::metadata(path)?.len();
    ensure!(
        (144..=MAX_TOC_BYTES).contains(&length),
        "TOC is truncated or exceeds discovery byte limit"
    );
    ensure!(
        path.extension()
            .and_then(|x| x.to_str())
            .is_some_and(|x| x.eq_ignore_ascii_case("utoc")),
        "Package discovery requires a .utoc container"
    );
    let mut raw = [0u8; 144];
    fs::File::open(path)?.read_exact(&mut raw)?;
    ensure!(&raw[..16] == b"-==--==--==--==-", "Invalid IoStore magic");
    ensure!((2..=8).contains(&raw[16]), "Unsupported IoStore version");
    let at = |offset: usize| u32::from_le_bytes(raw[offset..offset + 4].try_into().unwrap()) as u64;
    ensure!(
        at(20) == 144 && at(32) == 12,
        "Unsupported IoStore header or block width"
    );
    ensure!(
        raw[80] & 2 == 0,
        "Encrypted IoStore requires registry metadata or JSON"
    );
    ensure!(
        raw[80] & 8 != 0 && at(48) > 0,
        "IoStore directory index unavailable"
    );
    ensure!(
        at(52) <= 1,
        "Partitioned IoStore is unsupported by package discovery"
    );
    ensure!(
        at(24) <= 1_000_000 && at(28) <= 1_000_000 && at(36) <= 64 && at(40) <= 256,
        "IoStore table counts exceed discovery limits"
    );
    let minimum = 144
        + at(24) * 22
        + at(28) * 12
        + at(36) * at(40)
        + at(48)
        + if raw[16] >= 4 { at(84) * 4 } else { 0 }
        + if raw[16] >= 5 { at(96) * 4 } else { 0 };
    ensure!(minimum <= length, "IoStore tables exceed file size");
    let store = catch_unwind(AssertUnwindSafe(|| {
        iostore::open(path, Arc::new(Config::default()))
    }))
    .map_err(|_| anyhow::anyhow!("Malformed IoStore container: parser rejected its metadata"))??;
    ensure!(
        store.container_header_version().is_some(),
        "IoStore container header is missing, unsupported or malformed"
    );
    let ids: Vec<_> = store.packages().map(|p| p.id()).collect();
    ensure!(
        ids.len() <= MAX_PACKAGES,
        "Package count exceeds discovery limit"
    );
    let sizes = store.chunks().map(|c| (c.id(), c.size())).collect();
    let mut reader = Reader {
        store: store.as_ref(),
        sizes,
        headers: HashMap::new(),
    };
    let mut out = Discovery::default();
    for id in ids {
        out.packages_scanned += 1;
        let mut pending = Discovery::default();
        match catch_unwind(AssertUnwindSafe(|| {
            reader.package_records(id, &mut pending)
        })) {
            Ok(Ok(())) => {
                ensure!(
                    out.records.len() + pending.records.len() <= 4096,
                    "Provider primary asset count exceeds 4096"
                );
                out.records.extend(pending.records);
                out.diagnostics.extend(pending.diagnostics);
                out.ignored_exports += pending.ignored_exports;
                out.unresolved_classes += pending.unresolved_classes;
            }
            Ok(Err(error)) => out.diagnostics.push(Diagnostic {
                package: id.to_string(),
                reason: format!("Skipped package: {error:#}"),
            }),
            Err(_) => out.diagnostics.push(Diagnostic {
                package: id.to_string(),
                reason: "Skipped malformed package: parser rejected its header".into(),
            }),
        }
        reader.headers.clear();
    }
    out.records
        .sort_by(|a, b| a.path.cmp(&b.path).then(a.kind.cmp(&b.kind)));
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use retoc::script_objects::FPackageObjectIndexType;
    #[test]
    fn native_class_hashes_are_engine_object_paths() {
        let a = FPackageObjectIndex::create_script_import("/Script/Voyage.VoyageItem");
        let b = FPackageObjectIndex::create_script_import("/script/voyage/voyageitem");
        assert_eq!(a.to_raw(), b.to_raw());
        assert_eq!(a.kind(), FPackageObjectIndexType::ScriptImport);
        assert_ne!(
            a.to_raw(),
            FPackageObjectIndex::create_script_import("/Script/Voyage.VoyageSkill").to_raw()
        );
    }
    #[test]
    fn corrupt_nested_counts_are_errors_before_large_allocations() {
        use retoc::{
            name_map::{EMappedNameType, FNameMap},
            ser::ReadExt,
        };
        let huge = u32::MAX.to_le_bytes();
        let arrays = Cursor::new(huge).de::<Vec<u64>>().unwrap_err();
        assert!(arrays.to_string().contains("reader limit"));
        let bytes = Cursor::new(huge).de::<Vec<u8>>().unwrap_err();
        assert!(bytes.to_string().contains("reader limit"));
        let names =
            FNameMap::deserialize(&mut Cursor::new(huge), EMappedNameType::Package).unwrap_err();
        assert!(names.to_string().contains("reader limit"));
        let minimum = i32::MIN.to_le_bytes();
        let string = Cursor::new(minimum).de::<String>().unwrap_err();
        assert!(string.to_string().contains("length"));
    }
    #[test]
    fn cyclic_directory_is_rejected_before_recursive_enumeration() {
        use retoc::{
            UEPath,
            container_header::StoreEntry,
            iostore_writer::IoStoreWriter,
            ser::{ReadExt, WriteExt},
            version::EngineVersion,
        };
        let version = EngineVersion::UE5_7;
        let mut h = FZenPackageHeader::deserialize(
            &mut Cursor::new(include_bytes!("templates/feature.zen")),
            None,
            version.toc_version(),
            version.container_header_version(),
            None,
        )
        .unwrap();
        let package = "/Game/Mods/DirectoryCycle/DA_Item_Test";
        h.summary.name = h.name_map.store(package);
        h.export_map[0].object_name = h.name_map.store("DA_Item_Test");
        let mut payload = vec![0u8];
        payload.ser(&h.name_map.store("None")).unwrap();
        payload.ser(&0u32).unwrap();
        h.export_map[0].cooked_serial_offset = 0;
        h.export_map[0].cooked_serial_size = payload.len() as u64;
        let mut store = StoreEntry::default();
        let mut bytes = Cursor::new(Vec::new());
        h.serialize(&mut bytes, &mut store, version.container_header_version())
            .unwrap();
        let mut bytes = bytes.into_inner();
        bytes.extend(payload);
        let unique = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let folder = std::env::temp_dir().join(format!(
            "AssetBridge-directory-cycle-{}-{unique}",
            std::process::id()
        ));
        fs::create_dir_all(&folder).unwrap();
        let path = folder.join("Cycle_P.utoc");
        let mut writer = IoStoreWriter::new(
            &path,
            version.toc_version(),
            Some(version.container_header_version()),
            "../../../".into(),
        )
        .unwrap();
        let id = FPackageId(retoc::FIoContainerId::from_name(package).0);
        writer
            .write_package_chunk(
                FIoChunkId::from_package_id(id, 0, EIoChunkType::ExportBundleData),
                Some(UEPath::new(
                    "../../../Voyage/Content/Mods/DirectoryCycle/DA_Item_Test.uasset",
                )),
                &bytes,
                &store,
            )
            .unwrap();
        writer.finalize().unwrap();
        let mut toc = fs::read(&path).unwrap();
        let at = |data: &[u8], offset: usize| {
            u32::from_le_bytes(data[offset..offset + 4].try_into().unwrap()) as usize
        };
        let directory = 144
            + at(&toc, 24) * 22
            + at(&toc, 28) * 12
            + at(&toc, 36) * at(&toc, 40)
            + at(&toc, 84) * 4
            + at(&toc, 96) * 4;
        let first_directory = directory + 4 + at(&toc, directory) + 4;
        // Root.first_child_entry = Root rather than its legitimate first child.
        toc[first_directory + 4..first_directory + 8].copy_from_slice(&0u32.to_le_bytes());
        let error = Cursor::new(toc).de::<retoc::Toc>().err().expect("Cyclic directory must be rejected");
        assert!(error.to_string().contains("Cyclic"), "{error:#}");
    }
}
