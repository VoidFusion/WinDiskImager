// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Installs the legacy MBR boot code. Receives the device path ("/dev/disk4") and grldr.mbr.
/// The default runs in-process and therefore needs root; the GUI substitutes a privileged helper.
public typealias MBRInstaller = @Sendable (_ device: String, _ mbrFile: URL) throws -> Void

/// Creates a bootable Windows USB drive. Usage: `prepare` (non-destructive, returns a plan),
/// show the plan to the user, then `execute`.
public final class MediaWriter: @unchecked Sendable {
    public let source: SourceImage
    public let info: WindowsImageInfo
    public let disk: DiskInfo
    public let options: WriteOptions
    public let plan: WritePlan
    private let mbrInstaller: MBRInstaller

    // MARK: - Prepare

    /// Mounts and inspects the image, validates the target disk and options. Does not modify anything.
    public static func prepare(imageURL: URL, diskIdentifier: String, options: WriteOptions,
                               mbrInstaller: MBRInstaller? = nil) throws -> MediaWriter {
        let source = try SourceImage(url: imageURL)
        do {
            let info = try ImageInspector.inspect(root: source.rootURL)
            let disk = try DiskService.info(diskIdentifier)
            try DiskService.validateTarget(disk, source: imageURL,
                                           allowInternal: options.allowInternalDisk,
                                           allowVirtual: options.allowVirtualDisk)
            let plan = try makePlan(info: info, disk: disk, options: options)
            return MediaWriter(source: source, info: info, disk: disk, options: options, plan: plan,
                               mbrInstaller: mbrInstaller ?? { device, file in
                                   try LegacyBoot.installMBR(device: device, mbrFile: file,
                                                             requirePinned: options.grub4dosDirectory == nil)
                               })
        } catch {
            source.detach()
            throw error
        }
    }

    private init(source: SourceImage, info: WindowsImageInfo, disk: DiskInfo, options: WriteOptions,
                 plan: WritePlan, mbrInstaller: @escaping MBRInstaller) {
        self.source = source
        self.info = info
        self.disk = disk
        self.options = options
        self.plan = plan
        self.mbrInstaller = mbrInstaller
    }

    static func makePlan(info: WindowsImageInfo, disk: DiskInfo, options: WriteOptions) throws -> WritePlan {
        var steps: [String] = []
        var warnings: [String] = []
        let scheme = options.resolvedScheme

        if !info.oversizedNonImageFiles.isEmpty {
            throw WDIError.message("These files are larger than 4 GB and cannot be stored on FAT32: "
                                   + info.oversizedNonImageFiles.joined(separator: ", "))
        }
        let needed = info.totalSize + 64 * 1024 * 1024
        if disk.size > 0 && needed > disk.size {
            throw WDIError.message("\(disk.identifier) is too small: needs \(ByteFormat.string(needed)), has \(ByteFormat.string(disk.size)).")
        }
        if options.legacyBIOS {
            guard scheme == .mbr else {
                throw WDIError.message("Legacy BIOS boot requires the MBR partition scheme.")
            }
            guard info.supportsLegacyBIOS else {
                throw WDIError.message("This image has no BIOS boot manager (bootmgr) for x86/x64; legacy BIOS boot is not possible.")
            }
        }
        if options.bootManagerSigning == .windowsUEFICA2023 && !info.hasCA2023BootManager {
            throw WDIError.message("This image does not include the Windows UEFI CA 2023 boot manager (boot.wim lacks Windows\\Boot\\EFI_EX).")
        }
        if let name = options.unattend.localAccountName, !name.isEmpty {
            try UnattendBuilder.validateAccountName(name)
        }

        steps.append("Erase \(disk.displayName) and create one FAT32 volume '\(options.sanitizedLabel)' (\(scheme == .mbr ? "MBR" : "GPT"))")
        steps.append("Copy \(info.productName) setup files (\(ByteFormat.string(info.totalSize)))")
        for image in info.installImages {
            let lower = image.lowercased()
            if lower.hasSuffix(".swm") { continue }
            let size = ((try? FileManager.default.attributesOfItem(atPath: info.root.appendingPathComponent(image).path))?[.size]
                        as? NSNumber)?.uint64Value ?? 0
            if size > options.splitThreshold {
                steps.append(lower.hasSuffix(".esd")
                             ? "Convert \(image) to WIM and split it into FAT32-sized .swm parts"
                             : "Split \(image) into FAT32-sized .swm parts")
            }
        }
        if options.patchInstallTypeServer { steps.append("Mark install images as 'Server' (legacy requirement bypass)") }
        if info.needsEFIBootloaderExtraction { steps.append("Extract the UEFI boot loader from the install image (Windows 7 / Vista x64)") }
        switch options.bootManagerSigning {
        case .keepOriginal:
            let signers = Set(info.uefiBootFiles.map(\.signer.rawValue)).sorted().joined(separator: ", ")
            steps.append("UEFI boot: keep original boot manager\(signers.isEmpty ? "" : " (signed by \(signers))")")
            if info.uefiBootFiles.contains(where: { $0.signer == .windowsProductionPCA2011 }) {
                warnings.append("The boot manager is signed with Microsoft Windows Production PCA 2011. PCs that have applied the "
                                + "Secure Boot revocations from KB5025885 refuse to boot it; choose the 2023 CA boot manager for those.")
            }
        case .windowsUEFICA2023:
            steps.append("UEFI boot: install the Windows UEFI CA 2023 signed boot manager from boot.wim")
            warnings.append("Media using the 2023 CA boot manager only boots with Secure Boot on PCs whose firmware DB already "
                            + "contains 'Windows UEFI CA 2023' (or with Secure Boot disabled).")
        }
        if !options.unattend.isEmpty { steps.append("Write autounattend.xml") }
        if options.editionChooser { steps.append("Write sources/ei.cfg (choose edition during setup)") }
        if options.legacyBIOS { steps.append("Install grub4dos legacy BIOS boot code into the MBR") }
        if options.unattend.bypassHardwareRequirements && !info.isWindows11OrLater {
            warnings.append("Hardware requirement bypass only matters for Windows 11.")
        }
        if info.architectures.contains(.arm64) && options.legacyBIOS {
            warnings.append("ARM64 media cannot boot in legacy BIOS mode.")
        }
        if !info.supportsUEFI { warnings.append("No UEFI boot loader was found on this image; it may only boot in legacy BIOS mode.") }
        return WritePlan(image: info, disk: disk, scheme: scheme, steps: steps, warnings: warnings)
    }

    // MARK: - Execute

    /// Erases the disk and writes the installer. Cancel the surrounding Task to abort.
    public func execute(events: @escaping @Sendable (WriteEvent) -> Void) async throws {
        let label = options.sanitizedLabel
        let work = (options.workDirectory ?? AppInfo.supportDirectory.appendingPathComponent("tmp", isDirectory: true))
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: work)
            source.detach()
        }

        let progress = ProgressTracker(total: estimatedTotalBytes(), events: events)

        // 1. Prepare: fetch anything that can fail before the disk is erased.
        progress.stage(.prepare)
        var grub4dos: URL?
        if options.legacyBIOS {
            events(.log("Preparing grub4dos files..."))
            grub4dos = try await LegacyBoot.prepareFiles(customDirectory: options.grub4dosDirectory)
        }
        let unattendXML = try UnattendBuilder.xml(options: options.unattend, architectures: info.architectures)
        try checkCancelled()

        // 2. Partition + format.
        progress.stage(.partition)
        events(.log("Erasing \(disk.identifier) as FAT32 (\(options.resolvedScheme.rawValue.uppercased()))..."))
        try DiskService.eraseDisk(disk.identifier, scheme: options.resolvedScheme, label: label)
        let volume = try DiskService.mountedVolume(on: disk.identifier, label: label)
        events(.log("Volume mounted at \(volume.path)"))
        FileManager.default.createFile(atPath: volume.appendingPathComponent(".metadata_never_index").path, contents: nil)

        // 3. Setup files.
        progress.stage(.copyFiles)
        try copyTree(to: volume, progress: progress)

        // 4. Install images.
        progress.stage(.installImage)
        for image in info.installImages {
            try writeInstallImage(relativePath: image, volume: volume, work: work, progress: progress, events: events)
        }

        // 5. UEFI boot files.
        progress.stage(.bootFiles)
        try configureBootFiles(volume: volume, work: work, events: events)

        // 6. Customizations.
        progress.stage(.customize)
        if let unattendXML {
            let url = resolveCaseInsensitive("autounattend.xml", in: volume) ?? volume.appendingPathComponent("autounattend.xml")
            if FileManager.default.fileExists(atPath: url.path) {
                events(.warning("Replacing the autounattend.xml that came with the image."))
            }
            try Data(unattendXML.utf8).write(to: url)
            events(.log("Wrote autounattend.xml"))
        }
        if options.editionChooser {
            for image in info.installImages {
                let directory = volume.appendingPathComponent((image as NSString).deletingLastPathComponent)
                let url = resolveCaseInsensitive("ei.cfg", in: directory) ?? directory.appendingPathComponent("ei.cfg")
                try Data(UnattendBuilder.editionChooserEICfg.utf8).write(to: url)
            }
            events(.log("Wrote ei.cfg"))
        }

        // 7. Legacy BIOS.
        if let grub4dos {
            progress.stage(.legacyBoot)
            let pinned = options.grub4dosDirectory == nil ? LegacyBoot.pinnedSHA256 : nil
            for name in ["grldr", "menu.lst"] {
                let data = try LegacyBoot.load(name, from: grub4dos, pinned: pinned)
                let target = volume.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: target)
                try data.write(to: target)
            }
            sync()
            try DiskService.unmountDisk(disk.identifier)
            events(.log("Writing grub4dos MBR boot code to \(disk.devicePath)..."))
            try mbrInstaller(disk.devicePath, grub4dos.appendingPathComponent("grldr.mbr"))
            if !options.ejectWhenDone { try? DiskService.mountDisk(disk.identifier) }
        }

        // 8. Done.
        progress.stage(.finish)
        sync()
        if options.ejectWhenDone {
            events(.log("Ejecting \(disk.identifier)..."))
            do {
                try DiskService.eject(disk.identifier)
            } catch {
                events(.warning("Could not eject \(disk.identifier): \(error.localizedDescription)"))
            }
        }
        progress.finish()
        events(.log("Done. \(info.productName) USB installer created on \(disk.identifier)."))
    }

    // MARK: - Steps

    private func estimatedTotalBytes() -> UInt64 {
        var total = info.totalSize
        let root = source.rootURL
        for image in info.installImages {
            let size = fileSize(root.appendingPathComponent(image))
            let lower = image.lowercased()
            let needsSplit = size > options.splitThreshold
            if lower.hasSuffix(".esd") && needsSplit { total += size } // ESD -> WIM conversion pass
            if options.patchInstallTypeServer && needsSplit && !lower.hasSuffix(".esd") { total += size } // temp copy
        }
        return max(total, 1)
    }

    private func copyTree(to volume: URL, progress: ProgressTracker) throws {
        let root = source.rootURL.standardizedFileURL
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey]) else {
            throw WDIError.message("Cannot read \(root.path)")
        }
        let prefix = root.path.count + 1
        for case let url as URL in enumerator {
            try checkCancelled()
            let relative = String(url.standardizedFileURL.path.dropFirst(prefix))
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            let target = volume.appendingPathComponent(relative)
            if values.isDirectory == true {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else if values.isRegularFile == true {
                if ImageInspector.isInstallImage(url.lastPathComponent.lowercased())
                    && !url.lastPathComponent.lowercased().hasSuffix(".swm") {
                    continue // handled in writeInstallImage
                }
                try copyFile(url, to: target, progress: progress, label: relative)
            }
        }
    }

    private func writeInstallImage(relativePath: String, volume: URL, work: URL,
                                   progress: ProgressTracker, events: @Sendable (WriteEvent) -> Void) throws {
        let lower = relativePath.lowercased()
        if lower.hasSuffix(".swm") { return } // copied with the tree
        let sourceURL = source.rootURL.appendingPathComponent(relativePath)
        let destination = volume.appendingPathComponent(relativePath)
        let size = fileSize(sourceURL)
        let isESD = lower.hasSuffix(".esd")

        guard size > options.splitThreshold else {
            events(.log("Copying \(relativePath) (\(ByteFormat.string(size)))"))
            try copyFile(sourceURL, to: destination, progress: progress, label: relativePath)
            if options.patchInstallTypeServer {
                try patchServer(path: destination, events: events)
            }
            return
        }

        // Needs splitting. ESD (solid LZMS) must first be converted to a regular WIM.
        var splitSource = sourceURL
        if isESD {
            let converted = work.appendingPathComponent("install.wim")
            try ensureFreeSpace(at: work, needed: size * 2)
            events(.log("Converting \(relativePath) to WIM so it can be split (this takes a while)..."))
            let base = progress.done
            try WimArchive(path: sourceURL.path).exportAllImages(toWIM: converted) { p in
                progress.set(done: base + UInt64(p.fraction * Double(size)), detail: "Converting install.esd")
                return !Task.isCancelled
            }
            progress.set(done: base + size, detail: "Converted install.esd")
            splitSource = converted
        } else if options.patchInstallTypeServer {
            let copy = work.appendingPathComponent(sourceURL.lastPathComponent)
            try ensureFreeSpace(at: work, needed: size + 512 * 1024 * 1024)
            try copyFile(sourceURL, to: copy, progress: progress, label: "\(relativePath) (temporary copy)",
                         toFAT32: false)
            splitSource = copy
        }
        if options.patchInstallTypeServer {
            try patchServer(path: splitSource, events: events)
        }

        let swm = destination.deletingPathExtension().appendingPathExtension("swm")
        events(.log("Splitting \(relativePath) into \(ByteFormat.string(options.splitPartSize)) parts..."))
        let base = progress.done
        try WimArchive(path: splitSource.path).split(to: swm, partSize: options.splitPartSize) { p in
            let partText = p.totalParts > 0 ? " part \(p.currentPart)/\(p.totalParts)" : ""
            progress.set(done: base + UInt64(p.fraction * Double(size)), detail: "Splitting \(relativePath)\(partText)")
            return !Task.isCancelled
        }
        progress.set(done: base + size, detail: "Split \(relativePath)")
        try checkCancelled()

        // Every part must fit on FAT32.
        let directory = swm.deletingLastPathComponent()
        let stem = swm.deletingPathExtension().lastPathComponent.lowercased()
        for part in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where part.lastPathComponent.lowercased().hasPrefix(stem) && part.pathExtension.lowercased() == "swm" {
            if fileSize(part) > fat32MaxFileSize {
                throw WDIError.message("\(part.lastPathComponent) exceeds the FAT32 4 GB limit.")
            }
        }
    }

    private func patchServer(path: URL, events: @Sendable (WriteEvent) -> Void) throws {
        let wim = try WimArchive(path: path.path, writable: true)
        var changed = false
        for image in 1...max(wim.imageCount, 1) where image <= wim.imageCount {
            if let current = wim.property("WINDOWS/INSTALLATIONTYPE", image: image), current != "Server" {
                try wim.setProperty("WINDOWS/INSTALLATIONTYPE", value: "Server", image: image)
                changed = true
            }
        }
        if changed {
            try wim.overwrite()
            events(.log("Marked images in \(path.lastPathComponent) as 'Server' (requirement checks skipped)."))
        } else {
            events(.log("\(path.lastPathComponent): nothing to patch."))
        }
    }

    private func configureBootFiles(volume: URL, work: URL, events: @Sendable (WriteEvent) -> Void) throws {
        let fm = FileManager.default

        // Windows Vista/7 x64: copy bootmgfw.efi out of the install image as efi/boot/bootx64.efi.
        if info.needsEFIBootloaderExtraction,
           let image = info.installImages.first(where: { !$0.lowercased().hasSuffix(".swm") }) {
            let wim = try WimArchive(path: source.rootURL.appendingPathComponent(image).path)
            if let index = wim.images().first(where: { $0.architecture == .x64 })?.index {
                let efiBoot = volume.appendingPathComponent("efi/boot", isDirectory: true)
                let staging = work.appendingPathComponent("efi7", isDirectory: true)
                try wim.extract(paths: ["/Windows/Boot/EFI/bootmgfw.efi"], image: index, into: staging)
                try fm.createDirectory(at: efiBoot, withIntermediateDirectories: true)
                let target = efiBoot.appendingPathComponent("bootx64.efi")
                try? fm.removeItem(at: target)
                try fm.copyItem(at: staging.appendingPathComponent("bootmgfw.efi"), to: target)
                events(.log("Extracted UEFI boot loader to efi/boot/bootx64.efi"))
            }
        }

        if options.bootManagerSigning == .windowsUEFICA2023, let bootWim = info.bootWim {
            let arches = Set(info.uefiBootFiles.map(\.architecture)).filter { $0 == .x64 || $0 == .arm64 }
            for arch in (arches.isEmpty ? Set(info.architectures.filter { $0 == .x64 || $0 == .arm64 }) : arches) {
                let signer = try SecureBootMedia.applyCA2023BootManager(
                    bootWim: source.rootURL.appendingPathComponent(bootWim), volume: volume,
                    architecture: arch, workDirectory: work)
                events(.log("Installed \(arch.rawValue) boot manager signed by: \(signer.rawValue)"))
            }
        }

        // Report what the drive will boot with.
        if let bootDir = resolveCaseInsensitive("efi/boot", in: volume),
           let files = try? fm.contentsOfDirectory(at: bootDir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension.lowercased() == "efi" {
                if let pe = try? PEImage(url: file) {
                    events(.log("UEFI \(pe.machine.rawValue): efi/boot/\(file.lastPathComponent) - \(pe.signer.rawValue)"))
                }
            }
        } else {
            events(.warning("No efi/boot folder on the drive: it will not boot in UEFI mode."))
        }
    }

    // MARK: - Helpers

    private func copyFile(_ source: URL, to destination: URL, progress: ProgressTracker, label: String,
                          toFAT32: Bool = true) throws {
        if toFAT32 && fileSize(source) > fat32MaxFileSize {
            throw WDIError.message("\(label) is larger than 4 GB and cannot be stored on FAT32.")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw WDIError.message("Cannot create \(destination.path)")
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        let chunkSize = 8 * 1024 * 1024
        while true {
            try checkCancelled()
            let more: Bool = try autoreleasepool {
                guard let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty else { return false }
                try output.write(contentsOf: chunk)
                progress.add(UInt64(chunk.count), detail: label)
                return true
            }
            if !more { break }
        }
    }

    private func ensureFreeSpace(at url: URL, needed: UInt64) throws {
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = values.volumeAvailableCapacityForImportantUsage, UInt64(available) < needed {
            throw WDIError.message("Not enough free space in \(url.path) for temporary files: needs \(ByteFormat.string(needed)).")
        }
    }

    private func fileSize(_ url: URL) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    private func checkCancelled() throws {
        if Task.isCancelled { throw WDIError.cancelled }
    }
}

/// Thread-safe byte counter that turns copied bytes into throttled progress events.
final class ProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private let total: UInt64
    private let events: @Sendable (WriteEvent) -> Void
    private var stage: WriteStage = .prepare
    private var bytesDone: UInt64 = 0
    private var lastEmit = Date.distantPast
    private var lastDetail = ""

    init(total: UInt64, events: @escaping @Sendable (WriteEvent) -> Void) {
        self.total = total
        self.events = events
    }

    var done: UInt64 { lock.withLock { bytesDone } }

    func stage(_ stage: WriteStage) {
        lock.withLock { self.stage = stage }
        events(.stage(stage))
        emit(detail: stage.title, force: true)
    }

    func add(_ bytes: UInt64, detail: String) {
        lock.withLock { bytesDone += bytes }
        emit(detail: detail, force: false)
    }

    func set(done: UInt64, detail: String) {
        lock.withLock { bytesDone = max(bytesDone, done) }
        emit(detail: detail, force: false)
    }

    func finish() {
        lock.withLock { bytesDone = total }
        emit(detail: "Done", force: true)
    }

    private func emit(detail: String, force: Bool) {
        let snapshot: WriteProgress? = lock.withLock {
            let now = Date()
            guard force || detail != lastDetail || now.timeIntervalSince(lastEmit) > 0.1 else { return nil }
            lastEmit = now
            lastDetail = detail
            return WriteProgress(stage: stage, fraction: min(1, Double(bytesDone) / Double(total)),
                                 bytesDone: min(bytesDone, total), bytesTotal: total, detail: detail)
        }
        if let snapshot { events(.progress(snapshot)) }
    }
}
