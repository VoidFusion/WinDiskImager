// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum WDIError: Error, LocalizedError, Equatable {
    case message(String)
    case commandFailed(command: String, status: Int32, output: String)
    case wimlib(operation: String, code: Int32, description: String)
    case notAWindowsImage(String)
    case unsafeTarget(String)
    case requiresRoot(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        case let .commandFailed(command, status, output):
            return "Command failed (exit \(status)): \(command)\n\(output)"
        case let .wimlib(operation, code, description):
            return "wimlib: \(operation) failed (\(code)): \(description)"
        case .notAWindowsImage(let reason):
            return "Not a Windows installation image: \(reason)"
        case .unsafeTarget(let reason):
            return "Refusing to use this disk: \(reason)"
        case .requiresRoot(let what):
            return "\(what) requires administrator privileges. Re-run with sudo."
        case .cancelled:
            return "The operation was cancelled."
        }
    }
}
