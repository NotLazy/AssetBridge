// SPDX-License-Identifier: LicenseRef-AssetBridge-Restricted
// Copyright (c) 2026 TLC addon project contributors
//
// Construct AssetBridge's empty native GameFeatureData template from public
// format definitions. No game files, mappings, existing template or AssetTool
// input is used. Only `--check` optionally reads a target to verify reproduction.
use anyhow::{Result, ensure};
use retoc::{
    container_header::StoreEntry,
    name_map::{EMappedNameType, FNameMap},
    script_objects::FPackageObjectIndex,
    version::EngineVersion,
    zen::{EExportCommandType, EExportFilterFlags, EZenPackageVersion,
          FDependencyBundleHeader, FExportBundleEntry, FExportMapEntry,
          FZenPackageHeader, FZenPackageVersioningInfo},
    zen_asset_conversion::get_public_export_hash,
};
use std::io::Cursor;

pub fn build_template() -> Result<Vec<u8>> {
    let version=EngineVersion::UE5_7;
    let name="AssetBridgeRuntime";
    let package="/AssetBridgeRuntime/AssetBridgeRuntime";
    let mut names=FNameMap::create_from_names(EMappedNameType::Package,
        ["None",name,package,"/Script/GameFeatures","GameFeatureData",
         "Default__GameFeatureData","/Script/CoreUObject","Class","Package"]
        .map(str::to_owned).to_vec());
    let class=FPackageObjectIndex::create_script_import("/Script/GameFeatures.GameFeatureData");
    let script_package=FPackageObjectIndex::create_script_import("/Script/GameFeatures");
    let default=FPackageObjectIndex::create_script_import("/Script/GameFeatures.Default__GameFeatureData");
    let mut header=FZenPackageHeader::default();
    header.summary.name=names.store(package);
    header.summary.package_flags=0x8000_0200; // PKG_FilterEditorOnly | PKG_Cooked
    // Size of the empty generic legacy header represented by this original
    // conversion fixture. This is serialization layout metadata, not game data.
    header.summary.cooked_header_size=742;
    header.versioning_info=FZenPackageVersioningInfo {
        zen_version:EZenPackageVersion::ExportDependencies,
        package_file_version:version.package_file_version(),
        licensee_version:0,custom_versions:Vec::new(),
    };
    header.import_map=vec![class,script_package,default];
    header.export_map=vec![FExportMapEntry {
        cooked_serial_offset:0,cooked_serial_size:13,
        object_name:names.store(name),outer_index:FPackageObjectIndex::create_null(),
        class_index:class,super_index:FPackageObjectIndex::create_null(),
        template_index:default,public_export_hash:get_public_export_hash(&name.to_ascii_lowercase()),
        object_flags:3, // RF_Public | RF_Standalone
        filter_flags:EExportFilterFlags::None,padding:[0;3],
    }];
    header.export_bundle_entries=vec![
        FExportBundleEntry {local_export_index:0,command_type:EExportCommandType::Create},
        FExportBundleEntry {local_export_index:0,command_type:EExportCommandType::Serialize},
    ];
    header.dependency_bundle_headers=vec![FDependencyBundleHeader {
        first_entry_index:0,create_before_create_dependencies:0,
        serialize_before_create_dependencies:0,create_before_serialize_dependencies:0,
        serialize_before_serialize_dependencies:0,
    }];
    header.name_map=names;
    header.is_unversioned=false;
    header.container_header_version=version.container_header_version();
    let mut output=Cursor::new(Vec::new());
    header.serialize(&mut output,&mut StoreEntry::default(),version.container_header_version())?;
    let mut output=output.into_inner();
    // Empty normal UObject: serialization-control byte, FName None (index 0,
    // number 0), no-object-GUID marker. No asset property values are embedded.
    output.extend([0u8;13]);
    output.extend(0x9e2a_83c1u32.to_le_bytes()); // Standard Unreal package end tag.
    Ok(output)
}

fn main() -> Result<()> {
    let args:Vec<_>=std::env::args().skip(1).collect();
    let bytes=build_template()?;
    if args.first().is_some_and(|s|s=="--check") {
        ensure!(args.len()==2,"Usage: template_generator --check path | output-path");
        ensure!(std::fs::read(&args[1])?==bytes,"Template differs from generic construction");
        println!("Verified {} independently constructed bytes",bytes.len());
    } else {
        ensure!(args.len()==1,"Usage: template_generator --check path | output-path");
        std::fs::write(&args[0],&bytes)?;
        println!("Generated {} bytes",bytes.len());
    }
    Ok(())
}
