// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum PartitionScheme: String, Sendable, Codable, CaseIterable {
    /// Master Boot Record: boots on UEFI *and* legacy BIOS (required for legacy boot).
    case mbr
    /// GUID Partition Table: UEFI only.
    case gpt

    var diskutilName: String { self == .mbr ? "MBRFormat" : "GPT" }
}

/// A whole disk as reported by `diskutil info -plist`.
public struct DiskInfo: Sendable, Identifiable, Hashable {
    public var id: String { identifier }
    public var identifier: String          // e.g. "disk4"
    public var name: String                // media / model name
    public var size: UInt64
    public var isInternal: Bool
    public var isRemovable: Bool
    public var isEjectable: Bool
    public var isWritable: Bool
    public var isVirtual: Bool
    public var busProtocol: String?

    public var devicePath: String { "/dev/\(identifier)" }
    public var rawDevicePath: String { "/dev/r\(identifier)" }

    public var displayName: String {
        "\(name) (\(identifier), \(ByteFormat.string(size))\(busProtocol.map { ", \($0)" } ?? ""))"
    }

    init(identifier: String, plist: [String: Any]) {
        self.identifier = identifier
        let mediaName = (plist["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        name = mediaName ?? (plist["IORegistryEntryName"] as? String) ?? identifier
        size = (plist["TotalSize"] as? NSNumber ?? plist["Size"] as? NSNumber)?.uint64Value ?? 0
        isInternal = plist["Internal"] as? Bool ?? true
        isRemovable = (plist["RemovableMedia"] as? Bool ?? false) || (plist["Removable"] as? Bool ?? false)
            || (plist["RemovableMediaOrExternalDevice"] as? Bool ?? false)
        isEjectable = plist["Ejectable"] as? Bool ?? false
        isWritable = plist["WritableMedia"] as? Bool ?? (plist["Writable"] as? Bool ?? false)
        isVirtual = (plist["VirtualOrPhysical"] as? String)?.lowercased() == "virtual"
        busProtocol = plist["BusProtocol"] as? String
    }
}

/// A partition of a disk, with its mount point if mounted.
public struct PartitionInfo: Sendable {
    public var identifier: String
    public var volumeName: String?
    public var mountPoint: String?
    public var content: String?
    public var size: UInt64
}

public enum DiskService {
    static let diskutil = "/usr/sbin/diskutil"

    /// Whole external disks suitable as targets. Internal disks are never listed unless asked.
    public static func listDisks(includeInternal: Bool = false, includeVirtual: Bool = false) throws -> [DiskInfo] {
        var arguments = ["list", "-plist"]
        if !includeInternal { arguments.append("external") }
        if !includeVirtual { arguments.append("physical") }
        let listing = try Shell.plist(diskutil, arguments)
        let wholeDisks = listing["WholeDisks"] as? [String] ?? []
        let systemDisks = (try? physicalWholeDisks(containing: URL(fileURLWithPath: "/"))) ?? []

        return wholeDisks.compactMap { identifier -> DiskInfo? in
            guard let disk = try? info(identifier) else { return nil }
            if systemDisks.contains(identifier) { return nil }
            if disk.isInternal && !includeInternal { return nil }
            if disk.isVirtual && !includeVirtual { return nil }
            // APFS synthesized containers are not physical targets.
            if !includeVirtual, disk.busProtocol == nil, disk.size == 0 { return nil }
            return disk
        }
    }

    public static func info(_ identifier: String) throws -> DiskInfo {
        let id = normalize(identifier)
        return DiskInfo(identifier: id, plist: try Shell.plist(diskutil, ["info", "-plist", id]))
    }

    public static func partitions(of identifier: String) throws -> [PartitionInfo] {
        let listing = try Shell.plist(diskutil, ["list", "-plist", normalize(identifier)])
        let disks = listing["AllDisksAndPartitions"] as? [[String: Any]] ?? []
        return disks.flatMap { disk in
            (disk["Partitions"] as? [[String: Any]] ?? []).map { partition in
                PartitionInfo(identifier: partition["DeviceIdentifier"] as? String ?? "",
                              volumeName: partition["VolumeName"] as? String,
                              mountPoint: partition["MountPoint"] as? String,
                              content: partition["Content"] as? String,
                              size: (partition["Size"] as? NSNumber)?.uint64Value ?? 0)
            }
        }
    }

    /// Physical whole disks (e.g. ["disk4"]) backing the volume that holds `url`.
    /// Resolves APFS containers to their physical stores.
    public static func physicalWholeDisks(containing url: URL) throws -> Set<String> {
        var path = url.standardizedFileURL.path
        while !FileManager.default.fileExists(atPath: path) && path != "/" {
            path = (path as NSString).deletingLastPathComponent
        }
        let plist = try Shell.plist(diskutil, ["info", "-plist", path])
        var result = Set<String>()
        if let parent = plist["ParentWholeDisk"] as? String { result.insert(parent) }
        for store in plist["APFSPhysicalStores"] as? [[String: Any]] ?? [] {
            if let device = store["APFSPhysicalStore"] as? String,
               let storeInfo = try? Shell.plist(diskutil, ["info", "-plist", device]),
               let parent = storeInfo["ParentWholeDisk"] as? String {
                result.insert(parent)
            }
        }
        return result
    }

    /// Erases the whole disk and creates a single FAT32 volume.
    /// With GPT, diskutil also creates a 200 MB EFI System Partition in front of it.
    public static func eraseDisk(_ identifier: String, scheme: PartitionScheme, label: String) throws {
        try Shell.run(diskutil, ["eraseDisk", "FAT32", label, scheme.diskutilName, "/dev/\(normalize(identifier))"])
    }

    /// Mount point of the volume called `label` on `identifier`, mounting it if needed.
    public static func mountedVolume(on identifier: String, label: String) throws -> URL {
        for attempt in 0..<10 {
            let parts = try partitions(of: identifier)
            if let part = parts.first(where: { $0.volumeName?.caseInsensitiveCompare(label) == .orderedSame }) {
                if let mountPoint = part.mountPoint, !mountPoint.isEmpty {
                    return URL(fileURLWithPath: mountPoint, isDirectory: true)
                }
                _ = try? Shell.run(diskutil, ["mount", part.identifier], allowFailure: true)
            }
            if attempt < 9 { Thread.sleep(forTimeInterval: 0.5) }
        }
        throw WDIError.message("The new volume '\(label)' on \(identifier) did not mount.")
    }

    public static func unmountDisk(_ identifier: String, force: Bool = true) throws {
        var arguments = ["unmountDisk"]
        if force { arguments.append("force") }
        arguments.append("/dev/\(normalize(identifier))")
        try Shell.run(diskutil, arguments)
    }

    public static func mountDisk(_ identifier: String) throws {
        try Shell.run(diskutil, ["mountDisk", "/dev/\(normalize(identifier))"])
    }

    public static func eject(_ identifier: String) throws {
        try Shell.run(diskutil, ["eject", "/dev/\(normalize(identifier))"])
    }

    /// "/dev/rdisk4" -> "disk4"
    public static func normalize(_ identifier: String) -> String {
        var id = identifier
        if id.hasPrefix("/dev/") { id.removeFirst(5) }
        if id.hasPrefix("rdisk") { id.removeFirst() }
        return id
    }

    /// Rejects anything that is not obviously a whole, writable, external disk
    /// and not the disk holding macOS or the source image.
    public static func validateTarget(_ disk: DiskInfo,
                                      source: URL,
                                      allowInternal: Bool = false,
                                      allowVirtual: Bool = false) throws {
        guard disk.identifier.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil else {
            throw WDIError.unsafeTarget("\(disk.identifier) is not a whole disk.")
        }
        guard disk.isWritable else { throw WDIError.unsafeTarget("\(disk.identifier) is read-only.") }
        if disk.isInternal && !allowInternal {
            throw WDIError.unsafeTarget("\(disk.identifier) is an internal disk.")
        }
        if disk.isVirtual && !allowVirtual {
            throw WDIError.unsafeTarget("\(disk.identifier) is a virtual disk (disk image).")
        }
        if let system = try? physicalWholeDisks(containing: URL(fileURLWithPath: "/")), system.contains(disk.identifier) {
            throw WDIError.unsafeTarget("\(disk.identifier) holds the running macOS system.")
        }
        if let sourceDisks = try? physicalWholeDisks(containing: source), sourceDisks.contains(disk.identifier) {
            throw WDIError.unsafeTarget("the source image is stored on \(disk.identifier).")
        }
    }
}
