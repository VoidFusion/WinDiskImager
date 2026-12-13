// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// FAT32 cannot store files of 4 GiB or more.
public let fat32MaxFileSize: UInt64 = 0xFFFF_FFFF

public struct UEFIBootFile: Sendable, Equatable {
    public var relativePath: String
    public var architecture: WindowsArchitecture
    public var signer: SecureBootSigner
}

/// Everything WinDiskImager knows about a Windows installation source.
public struct WindowsImageInfo: Sendable {
    public var root: URL
    public var productName: String
    public var releaseName: String?
    public var build: Int?
    public var architectures: [WindowsArchitecture]
    public var editions: [WimImageInfo]

    /// Relative paths of install.wim / install.esd / install.swm files (may be several on dual-arch media).
    public var installImages: [String]
    public var bootWim: String?
    public var totalSize: UInt64
    public var largestInstallImageSize: UInt64
    public var oversizedNonImageFiles: [String]

    public var uefiBootFiles: [UEFIBootFile]
    /// BIOS boot manager present at the media root.
    public var hasBIOSBootManager: Bool
    /// Windows Vista/7 x64 media lack efi/boot/bootx64.efi; it can be extracted from install.wim.
    public var needsEFIBootloaderExtraction: Bool
    /// boot.wim ships the "Windows UEFI CA 2023" signed boot manager (Windows\Boot\EFI_EX), so media
    /// for systems that have revoked PCA 2011 can be produced.
    public var hasCA2023BootManager: Bool

    public var isWindows11OrLater: Bool { (build ?? 0) >= 22000 && !productName.contains("Server") }
    public var supportsUEFI: Bool { !uefiBootFiles.isEmpty || needsEFIBootloaderExtraction }
    public var supportsLegacyBIOS: Bool { hasBIOSBootManager && architectures.contains(where: \.supportsLegacyBIOS) }
    public var supportsSecureBoot: Bool { uefiBootFiles.contains { $0.signer.isMicrosoftWindowsChain } }
    public var requiresSplitting: Bool { largestInstallImageSize > fat32MaxFileSize }
}

public enum ImageInspector {
    /// Inspects an extracted/mounted Windows installation tree.
    public static func inspect(root: URL) throws -> WindowsImageInfo {
        guard resolveCaseInsensitive("sources", in: root) != nil
                || resolveCaseInsensitive("x64/sources", in: root) != nil else {
            throw WDIError.notAWindowsImage("no 'sources' folder found")
        }

        // Walk the tree once: sizes, install images, oversized files.
        var totalSize: UInt64 = 0
        var installImages: [(path: String, size: UInt64)] = []
        var oversized: [String] = []
        var bootWim: String?
        for (relative, size) in try enumerateFiles(root: root) {
            totalSize += size
            let name = (relative as NSString).lastPathComponent.lowercased()
            if isInstallImage(name) {
                installImages.append((relative, size))
            } else if size > fat32MaxFileSize {
                oversized.append(relative)
            }
            if name == "boot.wim", bootWim == nil || relative.lowercased() == "sources/boot.wim" {
                bootWim = relative
            }
        }
        guard !installImages.isEmpty else {
            throw WDIError.notAWindowsImage("no install.wim, install.esd or install.swm found")
        }
        installImages.sort { $0.path < $1.path }

        // Editions / versions from the first install image (for .swm, the first part).
        let primary = installImages.first { !$0.path.lowercased().hasSuffix(".swm") || $0.path.lowercased().hasSuffix("install.swm") }
            ?? installImages[0]
        let editions = (try? WimArchive(path: root.appendingPathComponent(primary.path).path).images()) ?? []
        var architectures = Array(Set(editions.map(\.architecture).filter { $0 != .unknown }))
            .sorted { $0.rawValue < $1.rawValue }

        // UEFI boot files.
        var uefiFiles: [UEFIBootFile] = []
        if let bootDir = resolveCaseInsensitive("efi/boot", in: root),
           let entries = try? FileManager.default.contentsOfDirectory(atPath: bootDir.path) {
            for entry in entries.sorted() where entry.lowercased().hasPrefix("boot") && entry.lowercased().hasSuffix(".efi") {
                let url = bootDir.appendingPathComponent(entry)
                let pe = try? PEImage(url: url)
                let relative = String(url.path.dropFirst(root.path.count + 1))
                uefiFiles.append(UEFIBootFile(relativePath: relative,
                                              architecture: pe?.machine ?? .unknown,
                                              signer: pe?.signer ?? .unknown))
            }
        }
        for file in uefiFiles where file.architecture != .unknown && !architectures.contains(file.architecture) {
            architectures.append(file.architecture)
        }

        let hasBIOSBootManager = resolveCaseInsensitive("bootmgr", in: root) != nil
        let needsExtraction = uefiFiles.isEmpty && editions.contains { $0.architecture == .x64 }

        var hasCA2023 = false
        if let bootWim, let wim = try? WimArchive(path: root.appendingPathComponent(bootWim).path) {
            hasCA2023 = (1...max(wim.imageCount, 1)).contains {
                $0 <= wim.imageCount && wim.fileExists(SecureBootMedia.bootManagerEX, image: $0)
            }
        }

        let first = editions.first
        let build = first?.build
        return WindowsImageInfo(
            root: root,
            productName: productName(for: first),
            releaseName: build.flatMap(releaseName(forBuild:)),
            build: build,
            architectures: architectures,
            editions: editions,
            installImages: installImages.map(\.path),
            bootWim: bootWim,
            totalSize: totalSize,
            largestInstallImageSize: installImages.map(\.size).max() ?? 0,
            oversizedNonImageFiles: oversized,
            uefiBootFiles: uefiFiles,
            hasBIOSBootManager: hasBIOSBootManager,
            needsEFIBootloaderExtraction: needsExtraction,
            hasCA2023BootManager: hasCA2023)
    }

    static func isInstallImage(_ lowercasedName: String) -> Bool {
        lowercasedName == "install.wim" || lowercasedName == "install.esd"
            || (lowercasedName.hasPrefix("install") && lowercasedName.hasSuffix(".swm"))
    }

    /// Regular files below `root` as (relative path, size).
    static func enumerateFiles(root: URL) throws -> [(String, UInt64)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: []) else {
            throw WDIError.message("Cannot read \(root.path)")
        }
        let prefixLength = root.standardizedFileURL.path.count + 1
        var result: [(String, UInt64)] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(prefixLength))
            result.append((relative, UInt64(values.fileSize ?? 0)))
        }
        return result
    }

    static func productName(for image: WimImageInfo?) -> String {
        guard let image else { return "Windows" }
        let isServer = image.installationType?.lowercased().hasPrefix("server") == true
        switch (image.majorVersion, image.minorVersion, image.build ?? 0) {
        case (10?, 0?, let build):
            if isServer { return "Windows Server" }
            return build >= 22000 ? "Windows 11" : "Windows 10"
        case (6?, 3?, _): return isServer ? "Windows Server 2012 R2" : "Windows 8.1"
        case (6?, 2?, _): return isServer ? "Windows Server 2012" : "Windows 8"
        case (6?, 1?, _): return isServer ? "Windows Server 2008 R2" : "Windows 7"
        case (6?, 0?, _): return isServer ? "Windows Server 2008" : "Windows Vista"
        default: return "Windows"
        }
    }

    static func releaseName(forBuild build: Int) -> String? {
        let known: [Int: String] = [
            10240: "1507", 10586: "1511", 14393: "1607", 15063: "1703", 16299: "1709",
            17134: "1803", 17763: "1809", 18362: "1903", 18363: "1909", 19041: "2004",
            19042: "20H2", 19043: "21H1", 19044: "21H2", 19045: "22H2",
            22000: "21H2", 22621: "22H2", 22631: "23H2", 26100: "24H2", 26200: "25H2",
        ]
        return known[build]
    }
}
