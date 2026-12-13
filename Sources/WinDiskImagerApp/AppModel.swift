// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import Observation
import WinDiskImagerCore

struct LogLine: Identifiable {
    enum Kind { case info, warning, error, stage }
    let id = UUID()
    let kind: Kind
    let text: String
}

@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable { case idle, preparing, confirming, writing, finished, failed }

    // Source
    var imageURL: URL?
    var imageInfo: WindowsImageInfo?
    var isInspecting = false
    var inspectError: String?

    // Target
    var disks: [DiskInfo] = []
    var selectedDiskID: String?
    var showVirtualDisks = false

    // Options
    var legacyBIOS = false
    var signing: BootManagerSigning = .keepOriginal
    var scheme: PartitionScheme = .mbr
    var bypassRequirements = false
    var bypassOnlineAccount = false
    var createLocalAccount = false
    var localAccountName = ""
    var skipPrivacy = false
    var preventBitLocker = false
    var chooseEdition = false
    var patchServer = false
    var volumeLabel = "WINSETUP"
    var ejectWhenDone = true

    // Write state
    var phase: Phase = .idle
    var plan: WritePlan?
    var progress: Double = 0
    var progressDetail = ""
    var currentStage: WriteStage?
    var log: [LogLine] = []
    var lastError: String?

    private var pendingWriter: MediaWriter?
    private var writeTask: Task<Void, Never>?
    private var refreshTimer: Timer?

    var selectedDisk: DiskInfo? { disks.first { $0.id == selectedDiskID } }
    var isBusy: Bool { phase == .preparing || phase == .writing }
    var canWrite: Bool { imageInfo != nil && selectedDisk != nil && !isBusy && !isInspecting }

    init() {
        refreshDisks()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isBusy else { return }
                self.refreshDisks()
            }
        }
    }

    // MARK: - Source

    func selectImage(_ url: URL) {
        imageURL = url
        imageInfo = nil
        inspectError = nil
        isInspecting = true
        Task.detached(priority: .userInitiated) {
            let result: Result<WindowsImageInfo, Error> = Result {
                let source = try SourceImage(url: url)
                defer { source.detach() }
                return try ImageInspector.inspect(root: source.rootURL)
            }
            await MainActor.run {
                guard self.imageURL == url else { return }
                self.isInspecting = false
                switch result {
                case .success(let info):
                    self.imageInfo = info
                    self.applyDefaults(for: info)
                case .failure(let error):
                    self.inspectError = error.localizedDescription
                }
            }
        }
    }

    private func applyDefaults(for info: WindowsImageInfo) {
        if !info.supportsLegacyBIOS { legacyBIOS = false }
        if !info.hasCA2023BootManager { signing = .keepOriginal }
        if !info.isWindows11OrLater { bypassRequirements = false }
    }

    // MARK: - Target

    func refreshDisks() {
        let includeVirtual = showVirtualDisks
        Task.detached(priority: .utility) {
            let disks = (try? DiskService.listDisks(includeVirtual: includeVirtual)) ?? []
            await MainActor.run {
                self.disks = disks.filter { $0.isWritable }
                if let id = self.selectedDiskID, !self.disks.contains(where: { $0.id == id }) {
                    self.selectedDiskID = nil
                }
                if self.selectedDiskID == nil, self.disks.count == 1 {
                    self.selectedDiskID = self.disks.first?.id
                }
            }
        }
    }

    // MARK: - Write

    func makeOptions() -> WriteOptions {
        var options = WriteOptions()
        options.partitionScheme = legacyBIOS ? .mbr : scheme
        options.legacyBIOS = legacyBIOS
        options.bootManagerSigning = signing
        options.unattend.bypassHardwareRequirements = bypassRequirements
        options.unattend.bypassOnlineAccount = bypassOnlineAccount
        options.unattend.localAccountName = createLocalAccount ? localAccountName : nil
        options.unattend.skipPrivacyQuestions = skipPrivacy
        options.unattend.disableAutomaticBitLocker = preventBitLocker
        options.editionChooser = chooseEdition
        options.patchInstallTypeServer = patchServer
        options.volumeLabel = volumeLabel
        options.ejectWhenDone = ejectWhenDone
        options.allowVirtualDisk = showVirtualDisks
        return options
    }

    /// Validates everything and builds the plan, then asks for confirmation.
    func prepareWrite() {
        guard let imageURL, let disk = selectedDisk else { return }
        phase = .preparing
        lastError = nil
        let options = makeOptions()
        let installer = Self.privilegedMBRInstaller()
        Task.detached(priority: .userInitiated) {
            do {
                let writer = try MediaWriter.prepare(imageURL: imageURL, diskIdentifier: disk.identifier,
                                                     options: options, mbrInstaller: installer)
                await MainActor.run {
                    self.pendingWriter = writer
                    self.plan = writer.plan
                    self.phase = .confirming
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                    self.phase = .failed
                }
            }
        }
    }

    func cancelConfirmation() {
        pendingWriter?.source.detach()
        pendingWriter = nil
        plan = nil
        phase = .idle
    }

    func startWrite() {
        guard let writer = pendingWriter else { return }
        pendingWriter = nil
        phase = .writing
        progress = 0
        log = []
        currentStage = nil

        let (stream, continuation) = AsyncStream.makeStream(of: WriteEvent.self)
        let work = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            try await writer.execute { continuation.yield($0) }
        }
        writeTask = Task {
            for await event in stream { handle(event) }
            do {
                try await work.value
                phase = .finished
                progress = 1
                NSApp.requestUserAttention(.informationalRequest)
            } catch {
                lastError = error.localizedDescription
                log.append(LogLine(kind: .error, text: error.localizedDescription))
                phase = .failed
            }
            refreshDisks()
        } as Task<Void, Never>
        cancelHandle = { work.cancel() }
    }

    private var cancelHandle: (() -> Void)?

    func cancelWrite() {
        cancelHandle?()
        log.append(LogLine(kind: .warning, text: "Cancelling..."))
    }

    func reset() {
        phase = .idle
        progress = 0
        progressDetail = ""
        currentStage = nil
        lastError = nil
        plan = nil
    }

    private func handle(_ event: WriteEvent) {
        switch event {
        case .stage(let stage):
            currentStage = stage
            log.append(LogLine(kind: .stage, text: stage.title))
        case .progress(let p):
            progress = p.fraction
            progressDetail = p.detail
        case .log(let text):
            log.append(LogLine(kind: .info, text: text))
        case .warning(let text):
            log.append(LogLine(kind: .warning, text: text))
        }
    }

    /// The MBR boot code must be written as root. The app stays unprivileged and runs its bundled
    /// command line tool (`windiskimager-cli install-mbr`) through the standard administrator prompt.
    nonisolated static func privilegedMBRInstaller() -> MBRInstaller {
        { device, mbrFile in
            let helper = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("windiskimager-cli")
            guard FileManager.default.isExecutableFile(atPath: helper.path) else {
                throw WDIError.message("The windiskimager-cli helper tool is missing next to the app executable.")
            }
            try PrivilegedRunner.runAsAdministrator(
                helper.path,
                ["install-mbr", "--disk", DiskService.normalize(device), "--mbr", mbrFile.path],
                prompt: "WinDiskImager needs to write the legacy BIOS boot code to the USB drive.")
        }
    }
}
