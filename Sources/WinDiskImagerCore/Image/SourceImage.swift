// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A Windows installation source: an ISO/UDF image file (mounted read-only via hdiutil)
/// or an already extracted/mounted folder.
public final class SourceImage: @unchecked Sendable {
    /// What the user picked (ISO file or folder).
    public let originalURL: URL
    /// Folder containing setup.exe / sources / efi / boot.
    public private(set) var rootURL: URL
    private var attachedDevice: String?

    public var isMountedByUs: Bool { attachedDevice != nil }

    public init(url: URL) throws {
        originalURL = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: originalURL.path, isDirectory: &isDirectory) else {
            throw WDIError.message("Image not found: \(originalURL.path)")
        }
        if isDirectory.boolValue {
            rootURL = originalURL
            return
        }

        let plist = try SourceImage.attach(originalURL)
        let entities = plist["system-entities"] as? [[String: Any]] ?? []
        // The whole-disk entry is the one without a slice suffix; detaching it detaches everything.
        let device = entities.compactMap { $0["dev-entry"] as? String }.min(by: { $0.count < $1.count })
        guard let mounted = entities.first(where: { $0["mount-point"] is String }),
              let mountPoint = mounted["mount-point"] as? String else {
            if let device { SourceImage.detach(device: device) }
            throw WDIError.notAWindowsImage("the image has no mountable file system")
        }
        rootURL = URL(fileURLWithPath: mountPoint, isDirectory: true)
        attachedDevice = device
    }

    /// Read-only, hidden-from-Finder attach. macOS 26+ provides `diskutil image attach`
    /// (hdiutil's attach flags are deprecated there); older systems use hdiutil.
    private static func attach(_ url: URL) throws -> [String: Any] {
        if let plist = try? Shell.plist("/usr/sbin/diskutil",
                                        ["image", "attach", "--plist", "--readOnly", "--nobrowse", url.path]) {
            return plist
        }
        return try Shell.plist("/usr/bin/hdiutil", [
            "attach", url.path, "-readonly", "-nobrowse", "-noautoopen", "-noverify", "-plist",
        ])
    }

    private static func detach(device: String) {
        let identifier = DiskService.normalize(device)
        if (try? Shell.run("/usr/sbin/diskutil", ["eject", identifier], allowFailure: true))?.status == 0 { return }
        _ = try? Shell.run("/usr/sbin/diskutil", ["eject", "force", identifier], allowFailure: true)
    }

    /// Unmounts the image if this object mounted it. Safe to call more than once.
    public func detach() {
        guard let device = attachedDevice else { return }
        SourceImage.detach(device: device)
        attachedDevice = nil
    }

    deinit { detach() }
}

/// Case-insensitive path lookup (ISO9660/UDF mounts on macOS are case-sensitive,
/// while Windows media mixes "EFI/Boot/bootx64.efi" and "efi/boot/BOOTX64.EFI").
public func resolveCaseInsensitive(_ relativePath: String, in root: URL) -> URL? {
    var current = root
    for component in relativePath.split(separator: "/").map(String.init) where !component.isEmpty {
        let direct = current.appendingPathComponent(component)
        if FileManager.default.fileExists(atPath: direct.path) {
            current = direct
            continue
        }
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: current.path),
              let match = entries.first(where: { $0.caseInsensitiveCompare(component) == .orderedSame }) else {
            return nil
        }
        current = current.appendingPathComponent(match)
    }
    return current
}
