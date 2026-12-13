// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import CWimlib
import Foundation

/// Progress reported by long-running wimlib operations.
public struct WimProgress: Sendable {
    public var completedBytes: UInt64
    public var totalBytes: UInt64
    public var currentPart: Int = 0
    public var totalParts: Int = 0

    public var fraction: Double {
        totalBytes == 0 ? 0 : min(1, Double(completedBytes) / Double(totalBytes))
    }
}

/// Return `false` from a progress handler to abort the operation.
public typealias WimProgressHandler = (WimProgress) -> Bool

/// Per-image metadata from a WIM/ESD's XML.
public struct WimImageInfo: Sendable, Equatable {
    public var index: Int
    public var name: String
    public var displayName: String?
    public var editionID: String?
    public var installationType: String?
    public var architecture: WindowsArchitecture
    public var majorVersion: Int?
    public var minorVersion: Int?
    public var build: Int?
    public var servicePackBuild: Int?
    public var defaultLanguage: String?
}

/// Thin, safe wrapper around a `WIMStruct *`.
public final class WimArchive {
    public let path: String
    private var wim: OpaquePointer?

    private static let initialize: Void = {
        // Windows paths are case-insensitive; make wimlib path lookups behave the same.
        _ = wimlib_global_init(Int32(WIMLIB_INIT_FLAG_DEFAULT_CASE_INSENSITIVE))
    }()

    /// Opens a WIM, ESD or the first part of a split WIM.
    public init(path: String, writable: Bool = false) throws {
        _ = WimArchive.initialize
        self.path = path
        let flags: Int32 = writable ? Int32(WIMLIB_OPEN_FLAG_WRITE_ACCESS) : 0
        var handle: OpaquePointer?
        let code = wimlib_open_wim(path, flags, &handle)
        try WimArchive.check(code, "open \(path)")
        wim = handle
    }

    deinit {
        if let wim { wimlib_free(wim) }
    }

    // MARK: - Information

    public var imageCount: Int {
        var info = wimlib_wim_info()
        guard wimlib_get_wim_info(wim, &info) == 0 else { return 0 }
        return Int(info.image_count)
    }

    /// True when resources are stored in solid (LZMS "ESD") blocks, which cannot be split directly.
    public var hasSolidResources: Bool {
        var info = wimlib_wim_info()
        guard wimlib_get_wim_info(wim, &info) == 0 else { return false }
        return info.compression_type == Int32(WIMLIB_COMPRESSION_TYPE_LZMS.rawValue)
            || path.lowercased().hasSuffix(".esd")
    }

    public func property(_ name: String, image: Int) -> String? {
        guard let value = wimlib_get_image_property(wim, Int32(image), name) else { return nil }
        return String(cString: value)
    }

    public func images() -> [WimImageInfo] {
        (1...max(imageCount, 1)).compactMap { index -> WimImageInfo? in
            guard index <= imageCount else { return nil }
            let arch = property("WINDOWS/ARCH", image: index).flatMap(Int.init)
            return WimImageInfo(
                index: index,
                name: property("NAME", image: index) ?? "Image \(index)",
                displayName: property("DISPLAYNAME", image: index),
                editionID: property("WINDOWS/EDITIONID", image: index),
                installationType: property("WINDOWS/INSTALLATIONTYPE", image: index),
                architecture: WindowsArchitecture(wimArch: arch),
                majorVersion: property("WINDOWS/VERSION/MAJOR", image: index).flatMap(Int.init),
                minorVersion: property("WINDOWS/VERSION/MINOR", image: index).flatMap(Int.init),
                build: property("WINDOWS/VERSION/BUILD", image: index).flatMap(Int.init),
                servicePackBuild: property("WINDOWS/VERSION/SPBUILD", image: index).flatMap(Int.init),
                defaultLanguage: property("WINDOWS/LANGUAGES/DEFAULT", image: index))
        }
    }

    /// Whether `pathInImage` (e.g. "/Windows/Boot/EFI_EX/bootmgfw_EX.efi") exists in `image`.
    public func fileExists(_ pathInImage: String, image: Int) -> Bool {
        let callback: wimlib_iterate_dir_tree_callback_t = { _, _ in 0 }
        return wimlib_iterate_dir_tree(wim, Int32(image), pathInImage, 0, callback, nil) == 0
    }

    // MARK: - Modification

    public func setProperty(_ name: String, value: String, image: Int) throws {
        try WimArchive.check(wimlib_set_image_property(wim, Int32(image), name, value),
                             "set \(name) on image \(image)")
    }

    /// Commits in-place modifications (requires `writable: true`).
    public func overwrite() throws {
        try WimArchive.check(wimlib_overwrite(wim, 0, 0), "overwrite \(path)")
    }

    // MARK: - Extraction

    /// Extracts the given absolute in-image paths into `directory`, flattening directory structure.
    /// Glob patterns (e.g. "/Windows/Boot/Fonts_EX/*") are allowed when `globs` is set.
    public func extract(paths: [String], image: Int, into directory: URL, globs: Bool = false) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var flags = Int32(WIMLIB_EXTRACT_FLAG_NO_PRESERVE_DIR_STRUCTURE)
        if globs { flags |= Int32(WIMLIB_EXTRACT_FLAG_GLOB_PATHS) }

        var cStrings: [UnsafePointer<CChar>?] = paths.map { UnsafePointer(strdup($0)) }
        defer { cStrings.forEach { free(UnsafeMutableRawPointer(mutating: $0)) } }

        let code = cStrings.withUnsafeMutableBufferPointer { buffer in
            wimlib_extract_paths(wim, Int32(image), directory.path, buffer.baseAddress, buffer.count, flags)
        }
        try WimArchive.check(code, "extract \(paths.joined(separator: ", "))")
    }

    // MARK: - Split / export

    /// Splits this WIM into `.swm` parts of at most `partSize` bytes each
    /// (a single resource larger than `partSize` may still produce a bigger part).
    public func split(to swmPath: URL, partSize: UInt64, progress: WimProgressHandler? = nil) throws {
        let box = ProgressBox(handler: progress, mode: .split)
        try withProgress(box) {
            try WimArchive.check(wimlib_split(wim, swmPath.path, partSize, 0), "split \(path)")
        }
    }

    /// Re-compresses every image into a new, non-solid LZX WIM (needed before splitting an ESD).
    public func exportAllImages(toWIM destination: URL, progress: WimProgressHandler? = nil) throws {
        var dest: OpaquePointer?
        try WimArchive.check(wimlib_create_new_wim(WIMLIB_COMPRESSION_TYPE_LZX, &dest), "create WIM")
        defer { wimlib_free(dest) }

        try WimArchive.check(
            wimlib_export_image(wim, WIMLIB_ALL_IMAGES, dest, nil, nil, Int32(WIMLIB_EXPORT_FLAG_BOOT)),
            "export images from \(path)")

        let box = ProgressBox(handler: progress, mode: .write)
        let unmanaged = Unmanaged.passRetained(box)
        defer { unmanaged.release() }
        wimlib_register_progress_function(dest, WimArchive.progressCallback, unmanaged.toOpaque())
        defer { wimlib_register_progress_function(dest, nil, nil) }

        try WimArchive.check(wimlib_write(dest, destination.path, WIMLIB_ALL_IMAGES, 0, 0),
                             "write \(destination.path)")
    }

    // MARK: - Helpers

    private func withProgress(_ box: ProgressBox, _ body: () throws -> Void) throws {
        let unmanaged = Unmanaged.passRetained(box)
        defer { unmanaged.release() }
        wimlib_register_progress_function(wim, WimArchive.progressCallback, unmanaged.toOpaque())
        defer { wimlib_register_progress_function(wim, nil, nil) }
        try body()
    }

    static func check(_ code: Int32, _ operation: String) throws {
        guard code != 0 else { return }
        if code == Int32(WIMLIB_ERR_ABORTED_BY_PROGRESS.rawValue) {
            throw WDIError.cancelled
        }
        let description = wimlib_get_error_string(wimlib_error_code(rawValue: UInt32(bitPattern: code)))
            .map { String(cString: $0) } ?? "unknown error"
        throw WDIError.wimlib(operation: operation, code: code, description: description)
    }

    private static let progressCallback: wimlib_progress_func_t = { message, info, context in
        guard let context, let info else { return WIMLIB_PROGRESS_STATUS_CONTINUE }
        let box = Unmanaged<ProgressBox>.fromOpaque(context).takeUnretainedValue()
        return box.handle(message, info.pointee) ? WIMLIB_PROGRESS_STATUS_CONTINUE : WIMLIB_PROGRESS_STATUS_ABORT
    }
}

/// Converts raw wimlib progress messages into `WimProgress` values.
private final class ProgressBox {
    enum Mode { case split, write }

    let handler: WimProgressHandler?
    let mode: Mode
    private var partBaseBytes: UInt64 = 0
    private var splitTotal: UInt64 = 0
    private var currentPart = 0
    private var totalParts = 0

    init(handler: WimProgressHandler?, mode: Mode) {
        self.handler = handler
        self.mode = mode
    }

    func handle(_ message: wimlib_progress_msg, _ info: wimlib_progress_info) -> Bool {
        if Task.isCancelled { return false }
        guard let handler else { return true }

        switch message {
        case WIMLIB_PROGRESS_MSG_SPLIT_BEGIN_PART, WIMLIB_PROGRESS_MSG_SPLIT_END_PART:
            partBaseBytes = info.split.completed_bytes
            splitTotal = info.split.total_bytes
            currentPart = Int(info.split.cur_part_number)
            totalParts = Int(info.split.total_parts)
            return handler(WimProgress(completedBytes: partBaseBytes, totalBytes: splitTotal,
                                       currentPart: currentPart, totalParts: totalParts))
        case WIMLIB_PROGRESS_MSG_WRITE_STREAMS:
            let streams = info.write_streams
            switch mode {
            case .split:
                return handler(WimProgress(
                    completedBytes: min(splitTotal, partBaseBytes + streams.completed_compressed_bytes),
                    totalBytes: splitTotal, currentPart: currentPart, totalParts: totalParts))
            case .write:
                return handler(WimProgress(completedBytes: streams.completed_bytes, totalBytes: streams.total_bytes))
            }
        default:
            return true
        }
    }
}
