// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Which certificate chain the UEFI boot manager on the USB drive should be signed with.
public enum BootManagerSigning: String, Sendable, Codable, CaseIterable {
    /// Keep the files shipped on the ISO (maximum compatibility; Windows Production PCA 2011 on most media).
    case keepOriginal
    /// Replace them with the "Windows UEFI CA 2023" signed boot manager from boot.wim
    /// (Windows\Boot\EFI_EX), as Microsoft's Make2023BootableMedia procedure does (KB5025885).
    /// Needed on PCs whose Secure Boot DBX revokes PCA 2011; will NOT boot on PCs whose DB
    /// does not yet contain the 2023 CA.
    case windowsUEFICA2023
}

public enum SecureBootMedia {
    public static let bootManagerEX = "/Windows/Boot/EFI_EX/bootmgfw_EX.efi"
    public static let biosUEFIManagerEX = "/Windows/Boot/EFI_EX/bootmgr_EX.efi"
    public static let fontsEXGlob = "/Windows/Boot/Fonts_EX/*"

    /// Replaces the UEFI boot files on `volume` with the 2023-CA signed versions from `bootWim`.
    /// Returns the signer detected on the new boot file.
    @discardableResult
    public static func applyCA2023BootManager(bootWim: URL, volume: URL,
                                              architecture: WindowsArchitecture,
                                              workDirectory: URL) throws -> SecureBootSigner {
        guard let bootFileName = architecture.uefiBootFileName else {
            throw WDIError.message("Unknown architecture for the 2023 CA boot manager.")
        }
        let wim = try WimArchive(path: bootWim.path)
        guard let image = (1...max(wim.imageCount, 1)).last(where: {
            $0 <= wim.imageCount && wim.fileExists(bootManagerEX, image: $0)
        }) else {
            throw WDIError.message("This image's boot.wim does not contain the Windows UEFI CA 2023 boot manager "
                                   + "(Windows\\Boot\\EFI_EX). Use Windows 11 24H2 media updated with the 2024 or later "
                                   + "servicing stack, or keep the original boot manager.")
        }

        let staging = workDirectory.appendingPathComponent("efi_ex-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try wim.extract(paths: [bootManagerEX], image: image, into: staging)
        let hasBootmgrEX = wim.fileExists(biosUEFIManagerEX, image: image)
        if hasBootmgrEX { try wim.extract(paths: [biosUEFIManagerEX], image: image, into: staging) }
        let fontsDirectory = staging.appendingPathComponent("fonts", isDirectory: true)
        try? wim.extract(paths: [fontsEXGlob], image: image, into: fontsDirectory, globs: true)

        let fm = FileManager.default
        let source = staging.appendingPathComponent("bootmgfw_EX.efi")
        let pe = try PEImage(url: source)
        guard pe.machine == architecture else {
            throw WDIError.message("boot.wim's 2023 CA boot manager is for \(pe.machine.rawValue), media is \(architecture.rawValue).")
        }

        // efi/boot/bootx64.efi (or bootaa64.efi)
        let efiBoot = volume.appendingPathComponent("efi/boot", isDirectory: true)
        try fm.createDirectory(at: efiBoot, withIntermediateDirectories: true)
        let existing = resolveCaseInsensitive("efi/boot/\(bootFileName)", in: volume) ?? efiBoot.appendingPathComponent(bootFileName)
        try replace(existing, with: source)

        // /bootmgr.efi (used when chain-loading from BIOS bootmgr into UEFI-aware paths)
        if hasBootmgrEX {
            let target = resolveCaseInsensitive("bootmgr.efi", in: volume) ?? volume.appendingPathComponent("bootmgr.efi")
            try replace(target, with: staging.appendingPathComponent("bootmgr_EX.efi"))
        }

        // efi/microsoft/boot/fonts/*_EX.ttf -> *.ttf
        if let fonts = try? fm.contentsOfDirectory(at: fontsDirectory, includingPropertiesForKeys: nil), !fonts.isEmpty {
            let fontsTarget = resolveCaseInsensitive("efi/microsoft/boot/fonts", in: volume)
                ?? volume.appendingPathComponent("efi/microsoft/boot/fonts", isDirectory: true)
            try fm.createDirectory(at: fontsTarget, withIntermediateDirectories: true)
            for font in fonts {
                let name = font.lastPathComponent.replacingOccurrences(of: "_EX", with: "", options: [.caseInsensitive])
                let target = resolveCaseInsensitive(name, in: fontsTarget) ?? fontsTarget.appendingPathComponent(name)
                try replace(target, with: font)
            }
        }
        return pe.signer
    }

    private static func replace(_ target: URL, with source: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.copyItem(at: source, to: target)
    }
}
