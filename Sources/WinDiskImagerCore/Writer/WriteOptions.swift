// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct WriteOptions: Sendable {
    /// nil = automatic: MBR, which boots on UEFI (with Secure Boot) and, if enabled, legacy BIOS.
    /// This matches Microsoft's Media Creation Tool layout.
    public var partitionScheme: PartitionScheme?
    /// Install grub4dos into the MBR so the drive also boots on legacy BIOS / CSM systems.
    public var legacyBIOS = false
    /// Which Secure Boot certificate chain the UEFI boot manager should use.
    public var bootManagerSigning: BootManagerSigning = .keepOriginal
    /// autounattend.xml customizations (Windows 11 requirement bypass, local account, ...).
    public var unattend = UnattendOptions()
    /// Write sources/ei.cfg so Setup lets you choose the edition.
    public var editionChooser = false
    /// WinDiskWriter's original method: mark all install images as "Server" to skip Windows 11
    /// requirement checks. Superseded by `unattend.bypassHardwareRequirements`.
    public var patchInstallTypeServer = false
    /// FAT32 label, at most 11 characters.
    public var volumeLabel = "WINSETUP"
    /// Use grub4dos files from this folder instead of downloading them.
    public var grub4dosDirectory: URL?
    /// Install images larger than this are split into .swm parts.
    public var splitThreshold: UInt64 = fat32MaxFileSize
    /// Target size of each .swm part.
    public var splitPartSize: UInt64 = 3800 * 1024 * 1024
    public var allowInternalDisk = false
    public var allowVirtualDisk = false
    public var ejectWhenDone = true
    /// Scratch space for ESD conversion / patching (defaults to Application Support).
    public var workDirectory: URL?

    public init() {}

    public var resolvedScheme: PartitionScheme { partitionScheme ?? .mbr }

    public var sanitizedLabel: String {
        let allowed = CharacterSet.uppercaseLetters.union(.decimalDigits).union(CharacterSet(charactersIn: "_-"))
        let cleaned = String(volumeLabel.uppercased().unicodeScalars.filter { allowed.contains($0) }.map(Character.init))
        return cleaned.isEmpty ? "WINSETUP" : String(cleaned.prefix(11))
    }
}

public enum WriteStage: String, Sendable, CaseIterable {
    case prepare, partition, copyFiles, installImage, bootFiles, customize, legacyBoot, finish

    public var title: String {
        switch self {
        case .prepare: return "Preparing"
        case .partition: return "Partitioning and formatting (FAT32)"
        case .copyFiles: return "Copying setup files"
        case .installImage: return "Writing Windows image"
        case .bootFiles: return "Configuring UEFI boot files"
        case .customize: return "Applying customizations"
        case .legacyBoot: return "Installing legacy BIOS boot loader"
        case .finish: return "Finishing"
        }
    }
}

public struct WriteProgress: Sendable {
    public var stage: WriteStage
    public var fraction: Double
    public var bytesDone: UInt64
    public var bytesTotal: UInt64
    public var detail: String
}

public enum WriteEvent: Sendable {
    case stage(WriteStage)
    case progress(WriteProgress)
    case log(String)
    case warning(String)
}

/// What will be done, shown to the user before anything is erased.
public struct WritePlan: Sendable {
    public var image: WindowsImageInfo
    public var disk: DiskInfo
    public var scheme: PartitionScheme
    public var steps: [String]
    public var warnings: [String]
}
