//! Named, versioned native properties: no game usmap or UObject layout is used.
use anyhow::{Result, ensure};
use retoc::{
    EIoChunkType, FIoChunkId, FPackageId, UEPath,
    container_header::StoreEntry,
    iostore_writer::IoStoreWriter,
    name_map::FNameMap,
    ser::{ReadExt, WriteExt},
    version::EngineVersion,
    zen::FZenPackageHeader,
};
use std::{
    fs::{File, OpenOptions},
    io::{Cursor, Read},
    path::Path,
};

pub const NAME: &str = "AssetBridgeRuntime";
pub const PACKAGE: &str = "/AssetBridgeRuntime/AssetBridgeRuntime";
fn fname(names: &mut FNameMap, name: &str) -> Result<Vec<u8>> {
    let mut b = Vec::new();
    b.ser(&names.store(name))?;
    Ok(b)
}
fn tag(names: &mut FNameMap, name: &str, nodes: &[(&str, i32)], value: &[u8]) -> Result<Vec<u8>> {
    let mut b = fname(names, name)?;
    for (name, count) in nodes {
        b.extend(fname(names, name)?);
        b.ser(count)?;
    }
    b.ser(&(value.len() as u32))?;
    b.push(0);
    b.extend(value);
    Ok(b)
}
fn plain(names: &mut FNameMap, name: &str, kind: &str, value: &[u8]) -> Result<Vec<u8>> {
    tag(names, name, &[(kind, 0)], value)
}
fn soft(names: &mut FNameMap, package: &str, object: &str) -> Result<Vec<u8>> {
    let mut b = fname(names, package)?;
    b.extend(fname(names, object)?);
    b.ser(&String::new())?;
    Ok(b)
}

pub fn write(path: &Path, entries: &[crate::Entry]) -> Result<()> {
    let version = EngineVersion::UE5_7; // UE5.7/5.8 use these container formats.
    let hv = version.container_header_version();
    let mut header = FZenPackageHeader::deserialize(
        &mut Cursor::new(include_bytes!("../../common/templates/feature.zen")),
        None,
        version.toc_version(),
        hv,
        None,
    )?;
    ensure!(
        !header.is_unversioned && header.summary.package_flags & 0x2000 == 0,
        "Template must use tagged properties"
    );
    let names = &mut header.name_map;
    let mut types = Vec::new();
    types.ser(&2u32)?;
    for kind in ["Item", "Skill"] {
        let name = fname(names, kind)?;
        types.extend(plain(names, "PrimaryAssetType", "NameProperty", &name)?);
        let class = soft(names, "/Script/Voyage", &format!("Voyage{kind}"))?;
        types.extend(plain(
            names,
            "AssetBaseClass",
            "SoftObjectProperty",
            &class,
        )?);
        // Native false defaults for bHasBlueprintClasses/bIsEditorOnly.
        // Exact assets prevent unrelated records in shared vanilla directories being scanned.
        let selected: Vec<_> = entries.iter().filter(|e| e.kind == kind).collect();
        let mut paths = Vec::new();
        paths.ser(&(selected.len() as u32))?;
        for entry in selected {
            let (package, object) = entry.path.rsplit_once('.').unwrap();
            paths.extend(soft(names, package, object)?);
        }
        types.extend(tag(
            names,
            "SpecificAssets",
            &[
                ("ArrayProperty", 1),
                ("StructProperty", 1),
                ("SoftObjectPath", 1),
                ("/Script/CoreUObject", 0),
            ],
            &paths,
        )?);
        types.extend(fname(names, "None")?);
    }
    let mut data = vec![0]; // UObject class serialization control
    data.extend(tag(
        names,
        "PrimaryAssetTypesToScan",
        &[
            ("ArrayProperty", 1),
            ("StructProperty", 1),
            ("PrimaryAssetTypeInfo", 1),
            ("/Script/Engine", 0),
        ],
        &types,
    )?);
    data.extend(fname(names, "None")?);
    data.ser(&0u32)?; // no object GUID
    ensure!(header.export_map.len() == 1, "Expected one native export");
    header.export_map[0].cooked_serial_size = data.len() as u64;
    let mut store = StoreEntry::default();
    let mut bytes = Cursor::new(Vec::new());
    header.serialize(&mut bytes, &mut store, hv)?;
    let mut bytes = bytes.into_inner();
    bytes.extend(data);
    let mut writer = IoStoreWriter::new(path, version.toc_version(), Some(hv), "../../../".into())?;
    let id = cityhasher::hash(
        PACKAGE
            .to_lowercase()
            .encode_utf16()
            .flat_map(|v| v.to_le_bytes())
            .collect::<Vec<_>>(),
    );
    let chunk = FIoChunkId::from_package_id(FPackageId(id), 0, EIoChunkType::ExportBundleData);
    writer.write_package_chunk(chunk,Some(UEPath::new("../../../Voyage/Plugins/GameFeatures/AssetBridgeRuntime/Content/AssetBridgeRuntime.uasset")),&bytes,&store)?;
    writer.finalize()?;
    // BufWriter drop alone cannot report a disk-full error. Validate before publishing.
    for p in [path.to_path_buf(), path.with_extension("ucas")] {
        OpenOptions::new()
            .read(true)
            .write(true)
            .open(p)?
            .sync_all()?;
    }
    let toc_bytes = std::fs::read(path)?;
    let mut input = Cursor::new(&toc_bytes);
    let toc: retoc::Toc = input.de()?;
    ensure!(
        input.position() == toc_bytes.len() as u64 && toc.chunks.len() == 2,
        "Incomplete generated TOC"
    );
    let mut cas = File::open(path.with_extension("ucas"))?;
    let mut actual = vec![0; bytes.len()];
    cas.read_exact(&mut actual)?;
    ensure!(actual == bytes, "Generated package write was incomplete");
    let mut container = retoc::container_header::FIoContainerHeader::new(hv, toc.container_id);
    container.add_package(FPackageId(id), store);
    let mut expected = Cursor::new(Vec::new());
    container.serialize(&mut expected)?;
    let mut expected = expected.into_inner();
    expected.resize((expected.len() + 15) & !15, 0);
    let mut remaining = Vec::new();
    cas.take(expected.len() as u64 + 1)
        .read_to_end(&mut remaining)?;
    ensure!(
        remaining == expected,
        "Incomplete generated container header"
    );
    Ok(())
}
