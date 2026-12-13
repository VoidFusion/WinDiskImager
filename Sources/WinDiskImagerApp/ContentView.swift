// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UniformTypeIdentifiers
import WinDiskImagerCore

struct ContentView: View {
    @Bindable var model: AppModel
    @State private var showImporter = false
    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                sourceSection
                targetSection
                bootSection
                setupSection
                advancedSection
            }
            .formStyle(.grouped)
            .disabled(model.isBusy)

            Divider()
            statusArea.padding()
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [UTType(filenameExtension: "iso") ?? .diskImage, .diskImage, .folder]) { result in
            if case .success(let url) = result { model.selectImage(url) }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { Task { @MainActor in model.selectImage(url) } }
            }
            return true
        }
        .alert("Erase \(model.plan?.disk.name ?? "disk") and write Windows?",
               isPresented: Binding(get: { model.phase == .confirming }, set: { if !$0 && model.phase == .confirming { model.cancelConfirmation() } })) {
            Button("Erase and Write", role: .destructive) { model.startWrite() }
            Button("Cancel", role: .cancel) { model.cancelConfirmation() }
        } message: {
            Text(confirmationText)
        }
    }

    // MARK: - Sections

    private var sourceSection: some View {
        Section("Windows image") {
            HStack {
                VStack(alignment: .leading) {
                    Text(model.imageURL?.lastPathComponent ?? "Choose a Windows ISO or folder (or drop it here)")
                        .foregroundStyle(model.imageURL == nil ? .secondary : .primary)
                    if model.isInspecting {
                        ProgressView().controlSize(.small)
                    }
                }
                Spacer()
                Button("Choose...") { showImporter = true }
            }
            .padding(4)
            .background(isDropTarget ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 6))

            if let error = model.inspectError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            if let info = model.imageInfo {
                ImageSummary(info: info)
            }
        }
    }

    private var targetSection: some View {
        Section("USB drive") {
            HStack {
                Picker("Target", selection: $model.selectedDiskID) {
                    Text(model.disks.isEmpty ? "No external drives found" : "Select a drive").tag(String?.none)
                    ForEach(model.disks) { disk in
                        Text(disk.displayName).tag(Optional(disk.id))
                    }
                }
                Button { model.refreshDisks() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh drive list")
            }
            Text("Everything on the selected drive will be erased. Internal disks and the macOS system disk are never listed.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var bootSection: some View {
        Section("Boot") {
            LabeledContent("UEFI + Secure Boot") {
                Text("FAT32 with Microsoft-signed boot manager").foregroundStyle(.secondary)
            }
            Picker("Secure Boot certificate", selection: $model.signing) {
                Text("Original (from ISO)").tag(BootManagerSigning.keepOriginal)
                Text("Windows UEFI CA 2023").tag(BootManagerSigning.windowsUEFICA2023)
                    .disabled(!(model.imageInfo?.hasCA2023BootManager ?? false))
            }
            if model.signing == .windowsUEFICA2023 {
                Text("Uses the 2023-signed boot manager from boot.wim (KB5025885). Required on PCs that revoked PCA 2011; won't boot with Secure Boot on PCs whose firmware lacks the 2023 CA.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Legacy BIOS / CSM boot (grub4dos)", isOn: $model.legacyBIOS)
                .disabled(!(model.imageInfo?.supportsLegacyBIOS ?? true))
            if model.legacyBIOS {
                Text("Downloads grub4dos (GPLv2) on first use and asks for your administrator password to write the MBR. UEFI Secure Boot is unaffected.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var setupSection: some View {
        Section("Windows Setup (autounattend.xml)") {
            Toggle("Remove Windows 11 TPM, Secure Boot, RAM and CPU requirements", isOn: $model.bypassRequirements)
            Toggle("Allow setup without a Microsoft account", isOn: $model.bypassOnlineAccount)
            Toggle("Create local account", isOn: $model.createLocalAccount)
            if model.createLocalAccount {
                TextField("Account name", text: $model.localAccountName)
            }
            Toggle("Skip privacy questions (minimal data)", isOn: $model.skipPrivacy)
            Toggle("Prevent automatic BitLocker encryption", isOn: $model.preventBitLocker)
        }
    }

    private var advancedSection: some View {
        Section {
            DisclosureGroup("Advanced") {
                Picker("Partition scheme", selection: $model.scheme) {
                    Text("MBR (UEFI + BIOS)").tag(PartitionScheme.mbr)
                    Text("GPT (UEFI only)").tag(PartitionScheme.gpt)
                }
                .disabled(model.legacyBIOS)
                TextField("Volume label", text: $model.volumeLabel)
                Toggle("Let setup offer every edition (ei.cfg)", isOn: $model.chooseEdition)
                Toggle("Legacy requirement bypass: mark images as Server", isOn: $model.patchServer)
                Toggle("Eject when done", isOn: $model.ejectWhenDone)
                Toggle("Show disk images as targets (testing)", isOn: $model.showVirtualDisks)
                    .onChange(of: model.showVirtualDisks) { model.refreshDisks() }
            }
        }
    }

    // MARK: - Status

    @ViewBuilder
    private var statusArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.phase == .writing || model.phase == .finished || (model.phase == .failed && !model.log.isEmpty) {
                ProgressView(value: model.progress) {
                    Text(model.currentStage?.title ?? "")
                } currentValueLabel: {
                    Text("\(Int(model.progress * 100))%  \(model.progressDetail)").lineLimit(1).truncationMode(.middle)
                }
                LogView(lines: model.log).frame(height: 130)
            }
            if let error = model.lastError {
                Label(error, systemImage: "xmark.octagon").foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                if model.phase == .finished {
                    Label("Your Windows USB installer is ready.", systemImage: "checkmark.seal").foregroundStyle(.green)
                }
                Spacer()
                switch model.phase {
                case .writing:
                    Button("Cancel", role: .cancel) { model.cancelWrite() }
                case .finished, .failed:
                    Button("Done") { model.reset() }
                default:
                    Button("Write") { model.prepareWrite() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.canWrite)
                }
            }
        }
    }

    private var confirmationText: String {
        guard let plan = model.plan else { return "" }
        var lines = ["ALL DATA ON \(plan.disk.displayName) WILL BE ERASED.", ""]
        lines += plan.steps.map { "• \($0)" }
        if !plan.warnings.isEmpty {
            lines.append("")
            lines += plan.warnings.map { "⚠️ \($0)" }
        }
        return lines.joined(separator: "\n")
    }
}

struct ImageSummary: View {
    let info: WindowsImageInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(info.productName)\(info.releaseName.map { " \($0)" } ?? "")\(info.build.map { " (build \($0))" } ?? "")")
                .font(.headline)
            Text("\(info.architectures.map(\.rawValue).joined(separator: ", ")) · \(ByteFormat.string(info.totalSize)) · \(info.editions.count) edition(s)")
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                badge("UEFI", ok: info.supportsUEFI)
                badge("Secure Boot", ok: info.supportsSecureBoot)
                badge("CA 2023", ok: info.hasCA2023BootManager)
                badge("Legacy BIOS", ok: info.supportsLegacyBIOS)
                if info.requiresSplitting {
                    Label("install image > 4 GB: will be split", systemImage: "scissors").font(.caption)
                }
            }
            ForEach(info.uefiBootFiles, id: \.relativePath) { file in
                Text("\(file.relativePath): \(file.signer.rawValue)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func badge(_ title: String, ok: Bool) -> some View {
        Label(title, systemImage: ok ? "checkmark.circle.fill" : "minus.circle")
            .font(.caption)
            .foregroundStyle(ok ? .green : .secondary)
    }
}

struct LogView: View {
    let lines: [LogLine]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(lines) { line in
                        Text(line.text)
                            .font(.system(.caption, design: .monospaced))
                            .fontWeight(line.kind == .stage ? .semibold : .regular)
                            .foregroundStyle(color(line.kind))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .padding(6)
            }
            .background(.background.secondary, in: .rect(cornerRadius: 6))
            .onChange(of: lines.count) {
                if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func color(_ kind: LogLine.Kind) -> Color {
        switch kind {
        case .info: return .primary
        case .stage: return .accentColor
        case .warning: return .orange
        case .error: return .red
        }
    }
}
