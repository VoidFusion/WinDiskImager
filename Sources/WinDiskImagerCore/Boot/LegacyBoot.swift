// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Legacy BIOS boot support using grub4dos (GPLv2+), which chain-loads the Windows `bootmgr`
/// from the FAT32 partition. Only the MBR boot code is replaced; the UEFI boot path
/// (and therefore Secure Boot) is unaffected.
public enum LegacyBoot {
    public static let fileNames = ["grldr", "grldr.mbr", "menu.lst"]

    /// Prebuilt grub4dos files published for WinDiskWriter (same component WinDiskWriter downloads).
    public static let defaultDownloadBase = URL(string: "https://github.com/TechUnRestricted/wdw-component-grub4dos/releases/latest/download/")!

    public static var cacheDirectory: URL {
        AppInfo.supportDirectory.appendingPathComponent("grub4dos", isDirectory: true)
    }

    /// Returns a directory containing grldr, grldr.mbr and menu.lst, downloading them into the cache if needed.
    public static func prepareFiles(customDirectory: URL? = nil,
                                    downloadBase: URL = defaultDownloadBase) async throws -> URL {
        if let customDirectory {
            try validate(directory: customDirectory)
            return customDirectory
        }
        let directory = cacheDirectory
        if (try? validate(directory: directory)) != nil { return directory }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in fileNames {
            let (data, response) = try await URLSession.shared.data(from: downloadBase.appendingPathComponent(name))
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, !data.isEmpty else {
                throw WDIError.message("Could not download grub4dos file '\(name)'.")
            }
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        }
        try validate(directory: directory)
        return directory
    }

    static func validate(directory: URL) throws {
        for name in fileNames {
            let url = directory.appendingPathComponent(name)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64, size > 0 else {
                throw WDIError.message("grub4dos file '\(name)' is missing in \(directory.path).")
            }
            if name == "grldr.mbr", size < 1024 || size > 64 * 1024 {
                throw WDIError.message("grldr.mbr has an unexpected size (\(size) bytes).")
            }
        }
    }

    /// Writes grub4dos MBR code onto `device` (e.g. "/dev/disk4"), keeping the partition table,
    /// and marks partition 1 active. The disk must be MBR-partitioned and unmounted. Requires root.
    public static func installMBR(device: String, mbrFile: URL) throws {
        guard AppInfo.isRoot else { throw WDIError.requiresRoot("Writing the legacy BIOS boot sector") }
        let code = try Data(contentsOf: mbrFile)
        guard code.count >= 1024 else { throw WDIError.message("grldr.mbr is too small.") }

        guard let handle = FileHandle(forUpdatingAtPath: device) else {
            throw WDIError.message("Cannot open \(device) for writing.")
        }
        defer { try? handle.close() }

        try handle.seek(toOffset: 0)
        guard var sector = try handle.read(upToCount: 512), sector.count == 512 else {
            throw WDIError.message("Cannot read the first sector of \(device).")
        }
        let newSector = try mergedBootSector(existing: sector, bootCode: code)
        let codeSectors = (code.count + 511) / 512
        let firstPartitionLBA = firstPartitionStart(in: newSector)
        guard firstPartitionLBA >= codeSectors else {
            throw WDIError.message("Not enough space before the first partition for the grub4dos loader "
                                   + "(needs \(codeSectors) sectors, have \(firstPartitionLBA)).")
        }
        sector = newSector

        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: sector)
        try handle.seek(toOffset: 512)
        try handle.write(contentsOf: code.subdata(in: 512..<code.count))
        try handle.synchronize()
    }

    /// Builds the new sector 0: grub4dos code (first 440 bytes, as in grldr.mbr) + original
    /// disk signature + original partition table, with partition 1 flagged active.
    static func mergedBootSector(existing: Data, bootCode: Data) throws -> Data {
        let old = [UInt8](existing)
        guard old.count == 512, old[510] == 0x55, old[511] == 0xAA else {
            throw WDIError.message("The disk has no valid MBR. Use the MBR partition scheme for legacy BIOS boot.")
        }
        if (0..<4).contains(where: { old[446 + $0 * 16 + 4] == 0xEE }) {
            throw WDIError.message("The disk uses GPT. Legacy BIOS boot requires the MBR partition scheme.")
        }
        var sector = [UInt8](bootCode.prefix(440))
        sector.append(contentsOf: old[440..<512])          // disk signature, partition table, 0x55AA
        for index in 0..<4 {
            let entry = 446 + index * 16
            sector[entry] = (index == 0 && sector[entry + 4] != 0) ? 0x80 : 0x00
        }
        return Data(sector)
    }

    static func firstPartitionStart(in sector: Data) -> Int {
        let bytes = [UInt8](sector)
        let starts = (0..<4).compactMap { index -> Int? in
            let entry = 446 + index * 16
            guard bytes[entry + 4] != 0 else { return nil }
            return (0..<4).reduce(0) { $0 | Int(bytes[entry + 8 + $1]) << (8 * $1) }
        }
        return starts.min() ?? 0
    }
}

/// Runs a command as root, prompting for an administrator password via the standard macOS dialog.
public enum PrivilegedRunner {
    public static func runAsAdministrator(_ executable: String, _ arguments: [String], prompt: String) throws {
        if AppInfo.isRoot {
            try Shell.run(executable, arguments)
            return
        }
        let command = Shell.commandLine(executable, arguments)
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let promptEscaped = prompt.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with prompt \"\(promptEscaped)\" with administrator privileges"
        let result = try Shell.run("/usr/bin/osascript", ["-e", script], allowFailure: true)
        if result.status != 0 {
            let message = result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.contains("-128") { throw WDIError.cancelled }
            throw WDIError.message("Privileged command failed: \(message)")
        }
    }
}
