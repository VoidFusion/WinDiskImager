// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import WinDiskImagerCore

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
    \(AppInfo.name) \(AppInfo.version) - create bootable Windows USB installers on macOS

    USAGE:
      windiskimager-cli list [--all] [--virtual]
      windiskimager-cli inspect <image.iso | folder>
      windiskimager-cli write --image <image.iso | folder> --disk <diskN> [options]
      windiskimager-cli install-mbr --disk <diskN> --mbr <grldr.mbr>     (root; used by the app)
      windiskimager-cli --version | --license | --help

    WRITE OPTIONS:
      --scheme mbr|gpt           Partition scheme (default: mbr - boots UEFI, Secure Boot and BIOS)
      --legacy-bios              Also boot on legacy BIOS/CSM PCs (grub4dos in the MBR; MBR only)
      --grub4dos-dir <dir>       Use local grldr, grldr.mbr, menu.lst instead of downloading
      --secure-boot-ca original|2023
                                 UEFI boot manager certificate chain (default: original).
                                 2023 = "Windows UEFI CA 2023" boot manager from boot.wim, for PCs
                                 that revoked PCA 2011 (KB5025885). Needs Windows 11 24H2+ media.
      --bypass-requirements      Windows 11: skip TPM / Secure Boot / RAM / CPU checks
      --bypass-online-account    Allow setup without a Microsoft account
      --local-account <name>     Create a local admin account (password set at first sign-in)
      --skip-privacy             Answer OOBE privacy questions with minimal data
      --no-auto-bitlocker        Prevent automatic BitLocker device encryption
      --choose-edition           Write sources/ei.cfg so setup offers all editions
      --patch-server             Legacy WinDiskWriter bypass: mark install images as "Server"
      --label <NAME>             FAT32 volume label (default WINSETUP)
      --no-eject                 Leave the drive mounted when done
      --dry-run                  Show the plan, change nothing
      --yes                      Do not ask for confirmation
      --allow-internal           Allow internal disks as target (dangerous)
      --allow-virtual            Allow disk images as target (for testing)

    Writing needs root only for --legacy-bios (MBR boot code). Run with sudo in that case.
    """

struct CLIError: Error, CustomStringConvertible {
    let description: String
}

/// Tiny argument parser: flags and `--key value` options.
struct Arguments {
    var positional: [String] = []
    var flags: Set<String> = []
    var values: [String: String] = [:]

    static let valued: Set<String> = ["--image", "--disk", "--scheme", "--grub4dos-dir", "--secure-boot-ca",
                                      "--local-account", "--label", "--mbr", "--split-size-mb", "--work-dir"]

    init(_ args: ArraySlice<String>) throws {
        var iterator = args.makeIterator()
        while let arg = iterator.next() {
            if Arguments.valued.contains(arg) {
                guard let value = iterator.next() else { throw CLIError(description: "\(arg) needs a value") }
                values[arg] = value
            } else if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "="), Arguments.valued.contains(String(arg[..<eq])) {
                values[String(arg[..<eq])] = String(arg[arg.index(after: eq)...])
            } else if arg.hasPrefix("--") {
                flags.insert(arg)
            } else {
                positional.append(arg)
            }
        }
    }

    func require(_ key: String) throws -> String {
        guard let value = values[key] else { throw CLIError(description: "missing \(key)") }
        return value
    }
}

func printInfo(_ info: WindowsImageInfo) {
    print("Product:        \(info.productName)\(info.releaseName.map { " \($0)" } ?? "")\(info.build.map { " (build \($0))" } ?? "")")
    print("Architectures:  \(info.architectures.map(\.rawValue).joined(separator: ", "))")
    print("Size:           \(ByteFormat.string(info.totalSize))")
    print("Install images: \(info.installImages.joined(separator: ", "))\(info.requiresSplitting ? "  [> 4 GB: will be split]" : "")")
    print("Editions:")
    for edition in info.editions {
        print("  \(edition.index). \(edition.name) [\(edition.architecture.rawValue)]")
    }
    print("UEFI boot:      \(info.uefiBootFiles.isEmpty ? (info.needsEFIBootloaderExtraction ? "will extract from install image" : "none") : "")")
    for file in info.uefiBootFiles {
        print("  \(file.relativePath)  [\(file.architecture.rawValue)]  signed by: \(file.signer.rawValue)")
    }
    print("Secure Boot:    \(info.supportsSecureBoot ? "yes (Microsoft-signed boot manager on FAT32)" : "no Microsoft-signed boot manager found")")
    print("2023 CA boot:   \(info.hasCA2023BootManager ? "available (boot.wim has Windows\\Boot\\EFI_EX)" : "not available")")
    print("Legacy BIOS:    \(info.supportsLegacyBIOS ? "supported (bootmgr present)" : "not supported")")
}

func confirm(_ question: String) -> Bool {
    print(question, terminator: " ")
    return readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes"
}

func run() async throws {
    let argv = CommandLine.arguments
    guard argv.count > 1 else { print(usage); return }
    let command = argv[1]
    let args = try Arguments(argv.dropFirst(2))

    switch command {
    case "--help", "-h", "help":
        print(usage)
    case "--version", "-v":
        print("\(AppInfo.name) \(AppInfo.version)")
        print(AppInfo.copyright)
        print("License GPLv3+: GNU GPL version 3 or later <https://gnu.org/licenses/gpl.html>.")
    case "--license":
        print(AppInfo.licenseNotice)

    case "list":
        let disks = try DiskService.listDisks(includeInternal: args.flags.contains("--all"),
                                              includeVirtual: args.flags.contains("--virtual"))
        if disks.isEmpty { print("No external disks found."); return }
        for disk in disks {
            var tags: [String] = []
            if disk.isInternal { tags.append("internal") }
            if disk.isVirtual { tags.append("virtual") }
            if !disk.isWritable { tags.append("read-only") }
            print("\(disk.devicePath)\t\(ByteFormat.string(disk.size))\t\(disk.name)\(tags.isEmpty ? "" : "  [\(tags.joined(separator: ", "))]")")
        }

    case "inspect":
        guard let path = args.positional.first ?? args.values["--image"] else { throw CLIError(description: "inspect needs an image path") }
        let source = try SourceImage(url: URL(fileURLWithPath: path))
        defer { source.detach() }
        printInfo(try ImageInspector.inspect(root: source.rootURL))

    case "install-mbr":
        let disk = DiskService.normalize(try args.require("--disk"))
        guard disk.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil else {
            throw CLIError(description: "--disk must be a whole disk such as disk4")
        }
        let info = try DiskService.info(disk)
        guard !info.isInternal || args.flags.contains("--allow-internal") else {
            throw CLIError(description: "\(disk) is internal; refusing")
        }
        try LegacyBoot.installMBR(device: "/dev/\(disk)", mbrFile: URL(fileURLWithPath: try args.require("--mbr")))
        print("Installed legacy boot code on /dev/\(disk).")

    case "write":
        var options = WriteOptions()
        if let scheme = args.values["--scheme"] {
            guard let value = PartitionScheme(rawValue: scheme.lowercased()) else { throw CLIError(description: "--scheme must be mbr or gpt") }
            options.partitionScheme = value
        }
        options.legacyBIOS = args.flags.contains("--legacy-bios")
        options.grub4dosDirectory = args.values["--grub4dos-dir"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        switch args.values["--secure-boot-ca"]?.lowercased() {
        case nil, "original", "2011": options.bootManagerSigning = .keepOriginal
        case "2023": options.bootManagerSigning = .windowsUEFICA2023
        default: throw CLIError(description: "--secure-boot-ca must be original or 2023")
        }
        options.unattend.bypassHardwareRequirements = args.flags.contains("--bypass-requirements")
        options.unattend.bypassOnlineAccount = args.flags.contains("--bypass-online-account")
        options.unattend.localAccountName = args.values["--local-account"]
        options.unattend.skipPrivacyQuestions = args.flags.contains("--skip-privacy")
        options.unattend.disableAutomaticBitLocker = args.flags.contains("--no-auto-bitlocker")
        options.editionChooser = args.flags.contains("--choose-edition")
        options.patchInstallTypeServer = args.flags.contains("--patch-server")
        if let label = args.values["--label"] { options.volumeLabel = label }
        options.ejectWhenDone = !args.flags.contains("--no-eject")
        options.allowInternalDisk = args.flags.contains("--allow-internal")
        options.allowVirtualDisk = args.flags.contains("--allow-virtual")
        if let mb = args.values["--split-size-mb"].flatMap(UInt64.init) {   // testing aid
            options.splitPartSize = mb * 1024 * 1024
            options.splitThreshold = mb * 1024 * 1024
        }
        options.workDirectory = args.values["--work-dir"].map { URL(fileURLWithPath: $0, isDirectory: true) }

        if options.legacyBIOS && !AppInfo.isRoot && !args.flags.contains("--dry-run") {
            throw CLIError(description: "--legacy-bios writes the disk's boot sector and must run as root (sudo).")
        }

        let writer = try MediaWriter.prepare(imageURL: URL(fileURLWithPath: try args.require("--image")),
                                             diskIdentifier: try args.require("--disk"),
                                             options: options)
        printInfo(writer.info)
        print("\nPlan:")
        for step in writer.plan.steps { print("  - \(step)") }
        for warning in writer.plan.warnings { print("  ! \(warning)") }
        if args.flags.contains("--dry-run") {
            writer.source.detach()
            return
        }
        if !args.flags.contains("--yes") {
            print("\nALL DATA ON \(writer.disk.displayName) WILL BE ERASED.")
            guard confirm("Type 'yes' to continue:") else {
                writer.source.detach()
                print("Aborted.")
                return
            }
        }

        let task = Task {
            try await writer.execute { event in
                switch event {
                case .stage(let stage):
                    print("\n==> \(stage.title)")
                case .log(let text):
                    print("    \(text)")
                case .warning(let text):
                    print("    ! \(text)")
                case .progress(let p):
                    let percent = Int(p.fraction * 100)
                    print("\r    [\(String(repeating: "#", count: percent / 4))\(String(repeating: ".", count: 25 - percent / 4))] \(percent)%  \(p.detail.prefix(60))\u{1B}[K", terminator: "")
                }
            }
        }
        // Ctrl-C cancels cleanly (wimlib and copy loops check for cancellation).
        signal(SIGINT, SIG_IGN)
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler { print("\nCancelling..."); task.cancel() }
        sigint.resume()
        try await task.value
        print("")

    default:
        throw CLIError(description: "unknown command '\(command)'. See --help.")
    }
}

do {
    try await run()
} catch {
    let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}
