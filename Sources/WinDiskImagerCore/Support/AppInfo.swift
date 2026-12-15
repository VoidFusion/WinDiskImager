// WinDiskImager - Windows USB installer creator for macOS
// Copyright (C) 2026 WinDiskImager contributors
// Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum AppInfo {
    public static let name = "WinDiskImager"
    public static let version = "0.3.0"
    public static let bundleIdentifier = "org.windiskimager.WinDiskImager"

    public static let copyright = """
        Copyright (C) 2026 WinDiskImager contributors
        Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted
        """

    /// Short GPL notice, shown by `--version` and the About window (GPLv3 §5 "Appropriate Legal Notices").
    public static let licenseNotice = """
        \(name) \(version)
        \(copyright)

        This program is free software: you can redistribute it and/or modify
        it under the terms of the GNU General Public License as published by
        the Free Software Foundation, either version 3 of the License, or
        (at your option) any later version.

        This program is distributed in the hope that it will be useful,
        but WITHOUT ANY WARRANTY; without even the implied warranty of
        MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
        GNU General Public License for more details.

        You should have received a copy of the GNU General Public License
        along with this program.  If not, see <https://www.gnu.org/licenses/>.

        Includes wimlib 1.14.5 (https://wimlib.net), GPLv3+ / LGPLv2.1+.
        Legacy BIOS boot optionally uses grub4dos (GPLv2+), downloaded on demand.
        """

    /// Application Support directory for caches (grub4dos) and temporary work files.
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent(name, isDirectory: true)
    }

    public static var isRoot: Bool { geteuid() == 0 }
}

public enum ByteFormat {
    public static func string(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}
