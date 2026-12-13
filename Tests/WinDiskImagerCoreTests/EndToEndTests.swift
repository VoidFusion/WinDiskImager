// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Testing
@testable import WinDiskImagerCore

/// Writes a synthetic Windows 11 image onto a freshly created, attached *disk image* (never a real disk).
/// Opt-in because it runs diskutil/hdiutil: `WDI_E2E=1 swift test --filter EndToEnd`
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WDI_E2E"] == "1"), .serialized)
struct EndToEndTests {
    /// Creates and attaches a blank disk image; returns its whole-disk identifier.
    func attachBlankDisk(sizeMB: Int) throws -> (identifier: String, image: URL) {
        let image = try Fixtures.tempDirectory().appendingPathComponent("usb.dmg")
        try Shell.run("/usr/bin/hdiutil", ["create", "-size", "\(sizeMB)m", "-layout", "NONE", "-fs", "MS-DOS FAT32",
                                           "-volname", "BLANK", image.path])
        let plist = try Shell.plist("/usr/bin/hdiutil", ["attach", image.path, "-nomount", "-plist"])
        let entities = plist["system-entities"] as? [[String: Any]] ?? []
        let device = try #require(entities.compactMap { $0["dev-entry"] as? String }.min(by: { $0.count < $1.count }))
        return (DiskService.normalize(device), image)
    }

    func detach(_ identifier: String) {
        _ = try? Shell.run("/usr/bin/hdiutil", ["detach", "/dev/\(identifier)", "-force"], allowFailure: true)
    }

    @Test(arguments: [false, true])
    func writesBootableLayout(esd: Bool) async throws {
        let root = try Fixtures.windowsTree(installPayload: 1_200_000, esd: esd)
        let (disk, _) = try attachBlankDisk(sizeMB: 200)
        defer { detach(disk) }

        var options = WriteOptions()
        options.allowVirtualDisk = true
        options.allowInternalDisk = true
        options.ejectWhenDone = false
        options.volumeLabel = "WDITEST"
        options.splitThreshold = 500_000      // force the split path with a tiny image
        options.splitPartSize = 400_000
        options.bootManagerSigning = .windowsUEFICA2023
        options.unattend.bypassHardwareRequirements = true
        options.unattend.localAccountName = "tester"
        options.editionChooser = true

        let writer = try MediaWriter.prepare(imageURL: root, diskIdentifier: disk, options: options)
        #expect(writer.plan.scheme == .mbr)
        let log = LogCollector()
        try await writer.execute { log.append($0) }

        let volume = try DiskService.mountedVolume(on: disk, label: "WDITEST")
        let fm = FileManager.default
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: volume.appendingPathComponent(path).path) }

        #expect(exists("setup.exe"))
        #expect(exists("bootmgr"))
        #expect(exists("sources/boot.wim"))
        #expect(!exists("sources/install.wim") && !exists("sources/install.esd"))
        #expect(exists("sources/install.swm"))
        #expect(exists("sources/install2.swm"))
        #expect(try WimArchive(path: volume.appendingPathComponent("sources/install.swm").path).imageCount == 2)
        #expect(try PEImage(url: volume.appendingPathComponent("efi/boot/bootx64.efi")).signer == .windowsUEFICA2023)
        #expect(exists("bootmgr.efi"))
        let unattend = try String(contentsOf: volume.appendingPathComponent("autounattend.xml"), encoding: .utf8)
        #expect(unattend.contains("BypassTPMCheck"))
        #expect(exists("sources/ei.cfg"))

        // MBR partition table with a FAT32 partition.
        let partitions = try DiskService.partitions(of: disk)
        #expect(partitions.contains { $0.volumeName == "WDITEST" })
        #expect(log.events.contains { if case .stage(.finish) = $0 { return true }; return false })
    }

    @Test func writesFromISO() async throws {
        let root = try Fixtures.windowsTree()
        let iso = try Fixtures.tempDirectory().appendingPathComponent("win11.iso")
        try Shell.run("/usr/bin/hdiutil", ["makehybrid", "-udf", "-iso", "-o", iso.path, root.path])
        let (disk, _) = try attachBlankDisk(sizeMB: 128)
        defer { detach(disk) }

        var options = WriteOptions()
        options.allowVirtualDisk = true
        options.allowInternalDisk = true
        options.ejectWhenDone = false
        options.volumeLabel = "WDIISO"
        let writer = try MediaWriter.prepare(imageURL: iso, diskIdentifier: disk, options: options)
        #expect(writer.source.isMountedByUs)
        try await writer.execute { _ in }
        #expect(!writer.source.isMountedByUs)   // ISO detached afterwards

        let volume = try DiskService.mountedVolume(on: disk, label: "WDIISO")
        #expect(FileManager.default.fileExists(atPath: volume.appendingPathComponent("sources/install.wim").path))
        #expect(try PEImage(url: volume.appendingPathComponent("efi/boot/bootx64.efi")).signer == .windowsProductionPCA2011)
    }

    @Test func refusesNonVirtualOverrideAndInternal() throws {
        let root = try Fixtures.windowsTree()
        let (disk, _) = try attachBlankDisk(sizeMB: 64)
        defer { detach(disk) }
        #expect(throws: WDIError.self) {
            try MediaWriter.prepare(imageURL: root, diskIdentifier: disk, options: WriteOptions())
        }
    }
}

final class LogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [WriteEvent] = []
    func append(_ event: WriteEvent) { lock.withLock { storage.append(event) } }
    var events: [WriteEvent] { lock.withLock { storage } }
}
