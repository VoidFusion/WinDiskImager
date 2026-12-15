// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation
import Testing
@testable import WinDiskImagerCore

@Suite struct PEImageTests {
    @Test func detectsSignerAndMachine() throws {
        let pe2023 = try PEImage(data: Fixtures.peImage(machine: 0xAA64, signerText: "Windows UEFI CA 2023"))
        #expect(pe2023.machine == .arm64)
        #expect(pe2023.isPE32Plus)
        #expect(pe2023.signer == .windowsUEFICA2023)

        let pe2011 = try PEImage(data: Fixtures.peImage(signerText: "Microsoft Windows Production PCA 2011"))
        #expect(pe2011.machine == .x64)
        #expect(pe2011.signer == .windowsProductionPCA2011)
        #expect(pe2011.signer.isMicrosoftWindowsChain)

        #expect(try PEImage(data: Fixtures.peImage(signerText: nil)).signer == .unsigned)
        #expect(throws: (any Error).self) { try PEImage(data: Data("not a PE".utf8)) }
    }
}

@Suite struct UnattendTests {
    @Test func emptyOptionsProduceNothing() throws {
        #expect(try UnattendBuilder.xml(options: UnattendOptions(), architectures: [.x64]) == nil)
    }

    @Test func fullOptionsProduceValidXML() throws {
        var options = UnattendOptions()
        options.bypassHardwareRequirements = true
        options.bypassOnlineAccount = true
        options.localAccountName = "Chris & Co"
        options.skipPrivacyQuestions = true
        options.disableAutomaticBitLocker = true
        let xml = try #require(try UnattendBuilder.xml(options: options, architectures: [.x64, .arm64]))

        let document = try XMLDocument(xmlString: xml)
        let root = try #require(document.rootElement())
        #expect(root.name == "unattend")
        let passes = (root.elements(forName: "settings")).compactMap { $0.attribute(forName: "pass")?.stringValue }
        #expect(passes == ["windowsPE", "specialize", "oobeSystem"])
        // One component per architecture per pass.
        for settings in root.elements(forName: "settings") {
            let arches = settings.elements(forName: "component").compactMap { $0.attribute(forName: "processorArchitecture")?.stringValue }
            #expect(arches == ["amd64", "arm64"])
        }
        #expect(xml.contains(#"HKLM\SYSTEM\Setup\LabConfig /v BypassTPMCheck"#))
        #expect(xml.contains("BypassNRO"))
        #expect(xml.contains("PreventDeviceEncryption"))
        #expect(xml.contains("<Name>Chris &amp; Co</Name>"))
        #expect(xml.contains("<ProtectYourPC>3</ProtectYourPC>"))
        #expect(xml.contains("<HideOnlineAccountScreens>true</HideOnlineAccountScreens>"))
    }

    @Test func rejectsBadAccountNames() {
        #expect(throws: (any Error).self) { try UnattendBuilder.validateAccountName("bad/name") }
        #expect(throws: (any Error).self) { try UnattendBuilder.validateAccountName("") }
        #expect(throws: (any Error).self) { try UnattendBuilder.validateAccountName(String(repeating: "a", count: 21)) }
        #expect(throws: Never.self) { try UnattendBuilder.validateAccountName("Admin") }
    }
}

@Suite struct LegacyBootTests {
    func mbr(type: UInt8, start: UInt32) -> Data {
        var sector = [UInt8](repeating: 0, count: 512)
        sector[440] = 0xDE; sector[441] = 0xAD; sector[442] = 0xBE; sector[443] = 0xEF
        sector[446 + 4] = type
        for i in 0..<4 { sector[446 + 8 + i] = UInt8((start >> (8 * UInt32(i))) & 0xFF) }
        sector[510] = 0x55; sector[511] = 0xAA
        return Data(sector)
    }

    @Test func mergesBootCodeAndKeepsPartitionTable() throws {
        let code = Data(repeating: 0x90, count: 8192)
        let merged = try LegacyBoot.mergedBootSector(existing: mbr(type: 0x0C, start: 2048), bootCode: code)
        let bytes = [UInt8](merged)
        #expect(bytes.count == 512)
        #expect(bytes[0..<440].allSatisfy { $0 == 0x90 })
        #expect(Array(bytes[440..<444]) == [0xDE, 0xAD, 0xBE, 0xEF])   // disk signature kept
        #expect(bytes[446] == 0x80)                                    // active
        #expect(bytes[446 + 4] == 0x0C)
        #expect(bytes[510] == 0x55 && bytes[511] == 0xAA)
        #expect(LegacyBoot.firstPartitionStart(in: merged) == 2048)
    }

    @Test func rejectsGPT() {
        #expect(throws: (any Error).self) {
            try LegacyBoot.mergedBootSector(existing: mbr(type: 0xEE, start: 1), bootCode: Data(count: 2048))
        }
    }

    // MARK: Pinned downloads

    func withCache(_ body: (URL) async throws -> Void) async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("wdi-grub4dos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cache) }
        try await body(cache)
    }

    let good = Data("good".utf8)
    var pins: [String: String] {
        let hash = SHA256.hash(data: good).map { String(format: "%02x", $0) }.joined()
        return Dictionary(uniqueKeysWithValues: LegacyBoot.fileNames.map { ($0, hash) })
    }

    @Test func everyFileIsPinned() {
        #expect(Set(LegacyBoot.pinnedSHA256.keys) == Set(LegacyBoot.fileNames))
        #expect(!LegacyBoot.downloadBase.path.contains("latest"))
    }

    @Test func rejectsTamperedDownloadWithoutCachingIt() async throws {
        try await withCache { cache in
            await #expect(throws: (any Error).self) {
                _ = try await LegacyBoot.prepareFiles(cache: cache, pinned: pins) { url in
                    url.lastPathComponent == "menu.lst" ? Data("evil".utf8) : good
                }
            }
            #expect(!FileManager.default.fileExists(atPath: cache.path))
        }
    }

    @Test func replacesTamperedCacheAndReusesGoodCache() async throws {
        try await withCache { cache in
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            for name in LegacyBoot.fileNames {
                try Data("evil".utf8).write(to: cache.appendingPathComponent(name))
            }
            _ = try await LegacyBoot.prepareFiles(cache: cache, pinned: pins) { _ in good }
            for name in LegacyBoot.fileNames {
                #expect(try Data(contentsOf: cache.appendingPathComponent(name)) == good)
            }
            _ = try await LegacyBoot.prepareFiles(cache: cache, pinned: pins) { _ in
                throw WDIError.message("a valid cache must not be downloaded again")
            }
        }
    }
}

@Suite struct OptionsTests {
    @Test func labelIsSanitized() {
        var options = WriteOptions()
        options.volumeLabel = "win 11/24h2 install"
        #expect(options.sanitizedLabel == "WIN1124H2IN")
        options.volumeLabel = "%%"
        #expect(options.sanitizedLabel == "WINSETUP")
    }

    @Test func defaultSchemeIsMBR() {
        #expect(WriteOptions().resolvedScheme == .mbr)
    }

    @Test func releaseNames() {
        #expect(ImageInspector.releaseName(forBuild: 26100) == "24H2")
        #expect(ImageInspector.releaseName(forBuild: 19045) == "22H2")
    }
}

@Suite struct WimTests {
    @Test func inspectsSyntheticWindows11Image() throws {
        let root = try Fixtures.windowsTree()
        let info = try ImageInspector.inspect(root: root)
        #expect(info.productName == "Windows 11")
        #expect(info.releaseName == "24H2")
        #expect(info.architectures == [.x64])
        #expect(info.editions.map(\.name) == ["Windows 11 Home", "Windows 11 Pro"])
        #expect(info.installImages == ["sources/install.wim"])
        #expect(info.uefiBootFiles.first?.signer == .windowsProductionPCA2011)
        #expect(info.supportsSecureBoot)
        #expect(info.supportsLegacyBIOS)
        #expect(info.hasCA2023BootManager)
        #expect(!info.needsEFIBootloaderExtraction)
    }

    @Test func splitsAndExtracts() throws {
        let root = try Fixtures.windowsTree(installPayload: 800_000)
        let wim = try WimArchive(path: root.appendingPathComponent("sources/install.wim").path)
        #expect(wim.fileExists("/WINDOWS/boot/efi/BOOTMGFW.EFI", image: 1))  // case-insensitive
        #expect(!wim.fileExists("/nope", image: 1))

        let out = try Fixtures.tempDirectory()
        try wim.extract(paths: ["/Windows/Boot/EFI/bootmgfw.efi"], image: 2, into: out)
        #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("bootmgfw.efi").path))

        var lastProgress: WimProgress?
        try wim.split(to: out.appendingPathComponent("install.swm"), partSize: 300_000) { lastProgress = $0; return true }
        let parts = try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasSuffix(".swm") }
        #expect(parts.count >= 2)
        #expect(lastProgress != nil)
        // The split set opens and has the same images.
        #expect(try WimArchive(path: out.appendingPathComponent("install.swm").path).imageCount == 2)
    }

    @Test func convertsSolidESDToWIM() throws {
        let root = try Fixtures.windowsTree(esd: true)
        let esd = try WimArchive(path: root.appendingPathComponent("sources/install.esd").path)
        #expect(esd.hasSolidResources)
        let out = try Fixtures.tempDirectory().appendingPathComponent("install.wim")
        try esd.exportAllImages(toWIM: out)
        let wim = try WimArchive(path: out.path)
        #expect(wim.imageCount == 2)
        #expect(!wim.hasSolidResources)
        #expect(wim.images().first?.build == 26100)
    }

    @Test func appliesCA2023BootManager() throws {
        let root = try Fixtures.windowsTree()
        let volume = try Fixtures.tempDirectory()
        try FileManager.default.copyItem(at: root.appendingPathComponent("efi"), to: volume.appendingPathComponent("efi"))
        let signer = try SecureBootMedia.applyCA2023BootManager(
            bootWim: root.appendingPathComponent("sources/boot.wim"), volume: volume,
            architecture: .x64, workDirectory: try Fixtures.tempDirectory())
        #expect(signer == .windowsUEFICA2023)
        #expect(try PEImage(url: volume.appendingPathComponent("efi/boot/bootx64.efi")).signer == .windowsUEFICA2023)
        #expect(try PEImage(url: volume.appendingPathComponent("bootmgr.efi")).signer == .windowsUEFICA2023)
        let font = try String(contentsOf: volume.appendingPathComponent("efi/microsoft/boot/fonts/segoe_slboot.ttf"), encoding: .utf8)
        #expect(font == "new font")
    }
}
