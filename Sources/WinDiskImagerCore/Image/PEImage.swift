// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// CPU architecture as used by Windows images and PE files.
public enum WindowsArchitecture: String, Sendable, Codable, CaseIterable {
    case x86, x64, arm, arm64, unknown

    /// From the `WINDOWS/ARCH` value in a WIM's XML (PROCESSOR_ARCHITECTURE_*).
    public init(wimArch: Int?) {
        switch wimArch {
        case 0: self = .x86
        case 5: self = .arm
        case 9: self = .x64
        case 12: self = .arm64
        default: self = .unknown
        }
    }

    /// From the COFF `Machine` field of a PE file.
    public init(peMachine: UInt16) {
        switch peMachine {
        case 0x014C: self = .x86
        case 0x8664: self = .x64
        case 0x01C4: self = .arm
        case 0xAA64: self = .arm64
        default: self = .unknown
        }
    }

    /// Removable-media fallback boot file name defined by the UEFI specification.
    public var uefiBootFileName: String? {
        switch self {
        case .x86: return "bootia32.efi"
        case .x64: return "bootx64.efi"
        case .arm: return "bootarm.efi"
        case .arm64: return "bootaa64.efi"
        case .unknown: return nil
        }
    }

    /// `processorArchitecture` attribute value for unattend.xml components.
    public var unattendName: String? {
        switch self {
        case .x86: return "x86"
        case .x64: return "amd64"
        case .arm64: return "arm64"
        case .arm, .unknown: return nil
        }
    }

    /// Legacy BIOS boot (bootmgr + MBR) only exists for x86/x64 PCs.
    public var supportsLegacyBIOS: Bool { self == .x86 || self == .x64 }
}

/// Certificate authority that issued the Secure Boot signature on a boot manager.
public enum SecureBootSigner: String, Sendable, Codable {
    /// "Windows UEFI CA 2023" - new chain required after the PCA 2011 revocation (KB5025885 / BlackLotus).
    case windowsUEFICA2023 = "Windows UEFI CA 2023"
    /// "Microsoft Windows Production PCA 2011" - original chain used by Windows boot media up to 2024/2025.
    case windowsProductionPCA2011 = "Microsoft Windows Production PCA 2011"
    /// Third-party UEFI CA (shim, etc.) - 2023 generation.
    case microsoftUEFICA2023 = "Microsoft UEFI CA 2023"
    /// Third-party UEFI CA (shim, etc.) - 2011 generation.
    case microsoftUEFICA2011 = "Microsoft Corporation UEFI CA 2011"
    case unsigned = "Unsigned"
    case unknown = "Unknown signer"

    public var isMicrosoftWindowsChain: Bool {
        self == .windowsUEFICA2023 || self == .windowsProductionPCA2011
    }
}

/// Minimal PE/COFF reader: machine type and Authenticode signer detection.
public struct PEImage: Sendable {
    public let machine: WindowsArchitecture
    public let isPE32Plus: Bool
    public let signer: SecureBootSigner

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    public init(data: Data) throws {
        let bytes = [UInt8](data)
        func u16(_ offset: Int) -> UInt16? {
            guard offset >= 0, offset + 2 <= bytes.count else { return nil }
            return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
        }
        func u32(_ offset: Int) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            return (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * UInt32($1)) }
        }

        guard u16(0) == 0x5A4D, let lfanew = u32(0x3C).map(Int.init),
              u32(lfanew) == 0x0000_4550, let machine = u16(lfanew + 4),
              let optionalMagic = u16(lfanew + 24) else {
            throw WDIError.message("Not a PE image.")
        }
        self.machine = WindowsArchitecture(peMachine: machine)
        isPE32Plus = optionalMagic == 0x20B

        // Data directory #4 (IMAGE_DIRECTORY_ENTRY_SECURITY): file offset + size of WIN_CERTIFICATE list.
        let optionalHeader = lfanew + 24
        let dataDirectories = optionalHeader + (isPE32Plus ? 112 : 96)
        let numberOfDirectories = u32(dataDirectories - 4) ?? 0
        guard numberOfDirectories > 4,
              let certOffset = u32(dataDirectories + 4 * 8).map(Int.init),
              let certSize = u32(dataDirectories + 4 * 8 + 4).map(Int.init),
              certOffset > 0, certSize > 0, certOffset + certSize <= bytes.count else {
            signer = .unsigned
            return
        }
        signer = PEImage.detectSigner(in: data.subdata(in: certOffset..<(certOffset + certSize)))
    }

    /// The PKCS#7 blob embeds the signing certificate chain; issuer common names appear as
    /// plain ASCII (PrintableString/UTF8String), so a substring search identifies the chain.
    static func detectSigner(in certificateTable: Data) -> SecureBootSigner {
        let ordered: [SecureBootSigner] = [.windowsUEFICA2023, .windowsProductionPCA2011,
                                           .microsoftUEFICA2023, .microsoftUEFICA2011]
        for candidate in ordered where certificateTable.range(of: Data(candidate.rawValue.utf8)) != nil {
            return candidate
        }
        return .unknown
    }
}
