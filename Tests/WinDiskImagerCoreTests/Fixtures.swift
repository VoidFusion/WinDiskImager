// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CWimlib
import Foundation
@testable import WinDiskImagerCore

enum Fixtures {
    static func tempDirectory(_ name: String = #function) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("wdi-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func randomData(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    /// A minimal PE32+ image whose certificate table contains `signerText`.
    static func peImage(machine: UInt16 = 0x8664, signerText: String?) -> Data {
        var bytes = [UInt8](repeating: 0, count: 0x400)
        bytes[0] = 0x4D; bytes[1] = 0x5A                     // MZ
        let lfanew = 0x80
        bytes[0x3C] = UInt8(lfanew)
        bytes[lfanew] = 0x50; bytes[lfanew + 1] = 0x45      // PE\0\0
        bytes[lfanew + 4] = UInt8(machine & 0xFF); bytes[lfanew + 5] = UInt8(machine >> 8)
        let optional = lfanew + 24
        bytes[optional] = 0x0B; bytes[optional + 1] = 0x02  // PE32+
        let dataDirectories = optional + 112
        bytes[dataDirectories - 4] = 16                     // NumberOfRvaAndSizes
        if let signerText {
            let cert = [UInt8](repeating: 0x30, count: 16) + Array("CN=\(signerText)".utf8) + [UInt8](repeating: 0, count: 8)
            let offset = bytes.count
            bytes += cert
            func put32(_ value: Int, at index: Int) {
                for i in 0..<4 { bytes[index + i] = UInt8((value >> (8 * i)) & 0xFF) }
            }
            put32(offset, at: dataDirectories + 32)
            put32(cert.count, at: dataDirectories + 36)
        }
        return Data(bytes)
    }

    /// Captures `directory` into a WIM/ESD with Windows-like XML properties.
    static func captureWIM(from directory: URL, to output: URL, images: [(name: String, arch: Int, build: Int)],
                           solid: Bool = false) throws {
        _ = wimlib_global_init(Int32(WIMLIB_INIT_FLAG_DEFAULT_CASE_INSENSITIVE))
        var wim: OpaquePointer?
        let ctype = solid ? WIMLIB_COMPRESSION_TYPE_LZMS : WIMLIB_COMPRESSION_TYPE_LZX
        try WimArchive.check(wimlib_create_new_wim(ctype, &wim), "create")
        defer { wimlib_free(wim) }
        for (index, image) in images.enumerated() {
            try WimArchive.check(wimlib_add_image(wim, directory.path, image.name, nil, 0), "add image")
            let number = Int32(index + 1)
            for (key, value) in [("WINDOWS/ARCH", "\(image.arch)"), ("WINDOWS/VERSION/MAJOR", "10"),
                                 ("WINDOWS/VERSION/MINOR", "0"), ("WINDOWS/VERSION/BUILD", "\(image.build)"),
                                 ("WINDOWS/INSTALLATIONTYPE", "Client"), ("WINDOWS/EDITIONID", image.name)] {
                try WimArchive.check(wimlib_set_image_property(wim, number, key, value), "set \(key)")
            }
        }
        let flags = solid ? Int32(WIMLIB_WRITE_FLAG_SOLID) : 0
        try WimArchive.check(wimlib_write(wim, output.path, WIMLIB_ALL_IMAGES, flags, 0), "write")
    }

    /// Builds a fake Windows 11 x64 installation tree:
    ///   bootmgr, efi/boot/bootx64.efi (PCA 2011), efi/microsoft/boot/fonts/segoe_slboot.ttf,
    ///   sources/boot.wim (with Windows/Boot/EFI_EX 2023 CA files), sources/install.(wim|esd)
    static func windowsTree(installPayload: Int = 600_000, esd: Bool = false) throws -> URL {
        let fm = FileManager.default
        let root = try tempDirectory().appendingPathComponent("WIN11", isDirectory: true)
        let efiBoot = root.appendingPathComponent("efi/boot", isDirectory: true)
        let fonts = root.appendingPathComponent("efi/microsoft/boot/fonts", isDirectory: true)
        let sources = root.appendingPathComponent("sources", isDirectory: true)
        for dir in [efiBoot, fonts, sources, root.appendingPathComponent("boot")] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("BIOS bootmgr".utf8).write(to: root.appendingPathComponent("bootmgr"))
        try Data("setup".utf8).write(to: root.appendingPathComponent("setup.exe"))
        try peImage(signerText: "Microsoft Windows Production PCA 2011").write(to: efiBoot.appendingPathComponent("bootx64.efi"))
        try Data("old font".utf8).write(to: fonts.appendingPathComponent("segoe_slboot.ttf"))

        // boot.wim content
        let bootContent = try tempDirectory()
        let efiEX = bootContent.appendingPathComponent("Windows/Boot/EFI_EX", isDirectory: true)
        let fontsEX = bootContent.appendingPathComponent("Windows/Boot/Fonts_EX", isDirectory: true)
        let efiOld = bootContent.appendingPathComponent("Windows/Boot/EFI", isDirectory: true)
        for dir in [efiEX, fontsEX, efiOld] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try peImage(signerText: "Windows UEFI CA 2023").write(to: efiEX.appendingPathComponent("bootmgfw_EX.efi"))
        try peImage(signerText: "Windows UEFI CA 2023").write(to: efiEX.appendingPathComponent("bootmgr_EX.efi"))
        try Data("new font".utf8).write(to: fontsEX.appendingPathComponent("segoe_slboot_EX.ttf"))
        try peImage(signerText: "Microsoft Windows Production PCA 2011").write(to: efiOld.appendingPathComponent("bootmgfw.efi"))
        try captureWIM(from: bootContent, to: sources.appendingPathComponent("boot.wim"),
                       images: [("Microsoft Windows PE (amd64)", 9, 26100), ("Microsoft Windows Setup (amd64)", 9, 26100)])

        // install image: several incompressible files so it can be split into multiple parts
        let installContent = try tempDirectory()
        let windows = installContent.appendingPathComponent("Windows/Boot/EFI", isDirectory: true)
        try fm.createDirectory(at: windows, withIntermediateDirectories: true)
        try peImage(signerText: "Microsoft Windows Production PCA 2011").write(to: windows.appendingPathComponent("bootmgfw.efi"))
        for index in 0..<4 {
            try randomData(installPayload / 4).write(to: installContent.appendingPathComponent("payload\(index).bin"))
        }
        try captureWIM(from: installContent,
                       to: sources.appendingPathComponent(esd ? "install.esd" : "install.wim"),
                       images: [("Windows 11 Home", 9, 26100), ("Windows 11 Pro", 9, 26100)],
                       solid: esd)
        return root
    }
}
