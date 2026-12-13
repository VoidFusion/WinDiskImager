// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Result of running an external command.
public struct ShellResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data

    public var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrString: String { String(decoding: stderr, as: UTF8.self) }
}

/// Minimal synchronous process runner (diskutil, hdiutil, osascript, ...).
public enum Shell {
    /// Runs `executable` with `arguments` and waits for it to finish.
    /// Throws `WDIError.commandFailed` on a non-zero exit status unless `allowFailure` is set.
    @discardableResult
    public static func run(_ executable: String,
                           _ arguments: [String],
                           allowFailure: Bool = false) throws -> ShellResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw WDIError.commandFailed(command: commandLine(executable, arguments),
                                         status: -1,
                                         output: error.localizedDescription)
        }

        // Drain both pipes concurrently so neither can fill up and block the child.
        let errBox = DataBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()

        let result = ShellResult(status: process.terminationStatus, stdout: outData, stderr: errBox.data)
        if result.status != 0 && !allowFailure {
            let message = result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            throw WDIError.commandFailed(
                command: commandLine(executable, arguments),
                status: result.status,
                output: message.isEmpty ? result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) : message)
        }
        return result
    }

    /// Runs a command and parses its stdout as a property list dictionary.
    public static func plist(_ executable: String, _ arguments: [String]) throws -> [String: Any] {
        let result = try run(executable, arguments)
        guard let object = try? PropertyListSerialization.propertyList(from: result.stdout, format: nil),
              let dictionary = object as? [String: Any] else {
            throw WDIError.message("Could not parse property list output of \(commandLine(executable, arguments)).")
        }
        return dictionary
    }

    /// Quotes a single argument for /bin/sh.
    public static func shellQuote(_ argument: String) -> String {
        if !argument.isEmpty,
           argument.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "/._-:=+@".unicodeScalars.contains($0) }) {
            return argument
        }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func commandLine(_ executable: String, _ arguments: [String]) -> String {
        ([executable] + arguments).map(shellQuote).joined(separator: " ")
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
