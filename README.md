# WinDiskImager

Make bootable Windows USB installers on macOS. Written in Swift; based on
[WinDiskWriter](https://github.com/TechUnRestricted/windiskwriter) by TechUnRestricted.

It is a signed application notarised by Apple so no need to go into security and click through scary security warnings.

WinDiskImager writes Windows Vista through Windows 11 25H2 (x64, x86 and ARM64) to a USB drive.
The drive boots on:

| Firmware | How it boots |
|---|---|
| **UEFI** (x64, ARM64) | FAT32 volume with the ISO's own `\efi\boot\bootx64.efi` / `bootaa64.efi` |
| **UEFI + Secure Boot** | The boot manager stays Microsoft-signed and is never replaced by a third-party loader. You can choose the PCA 2011 chain or the **Windows UEFI CA 2023** chain. |
| **Legacy BIOS / CSM** | Optional: grub4dos in the MBR loads the ISO's `bootmgr` |

## What's new compared with WinDiskWriter

- **Swift 6 / SwiftUI** app for macOS 14 and later (universal arm64 + x86_64), plus a scriptable CLI.
- **wimlib 1.14.5** (January 2026) instead of 1.13.6. libxml2 is no longer needed.
- **Windows UEFI CA 2023 boot media.** Microsoft revoked the "Windows Production PCA 2011"
  boot chain ([KB5025885](https://support.microsoft.com/kb/5025885), BlackLotus / CVE-2023-24932), and that
  certificate expired in 2026. With the 2023 option, WinDiskImager does what Microsoft's
  `Make2023BootableMedia.ps1` does: it copies `Windows\Boot\EFI_EX\bootmgfw_EX.efi`, `bootmgr_EX.efi` and
  `Fonts_EX` from `boot.wim` onto the drive. It also reads the Authenticode certificate of every
  `efi\boot\boot*.efi` and shows which chain signed it.
- **Install images over 4 GB:** a large `install.wim` is split into `.swm` parts. A large solid **`install.esd`**
  is converted to a WIM first and then split. WinDiskWriter couldn't split ESD files.
- **Windows 11 setup options**, written as `autounattend.xml`:
  - Skip the TPM, Secure Boot, RAM, storage and CPU checks (LabConfig).
  - Install without a Microsoft account (BypassNRO + `HideOnlineAccountScreens`).
  - Create a local administrator account. Windows asks for its password at first sign-in.
  - Skip the privacy questions.
  - Stop BitLocker from turning on automatically.
  - Choose the edition during setup (`ei.cfg`). WinDiskWriter listed this as a planned feature.
  - WinDiskWriter's original requirement bypass (marking images as "Server") is still available.
- **ARM64** Windows 11 media (`bootaa64.efi`).
- **Safety:** the drive list shows only whole, writable, external disks. Before writing, WinDiskImager refuses
  the disk that runs macOS (APFS containers are traced to their physical disk) and the disk that holds the
  source ISO. It shows the full plan and asks you to confirm before it erases anything.
- **No root needed** in the app. Only the legacy-BIOS MBR write needs administrator rights. For that step the
  app runs its helper through the standard macOS password prompt.
- On macOS 26 and later, ISOs are mounted with `diskutil image attach`. Older macOS versions use `hdiutil`.

## Why FAT32 (and not exFAT/NTFS)

UEFI firmware is only required to read FAT. If the Microsoft-signed boot manager sits on a FAT32 partition,
the drive boots everywhere, including with Secure Boot on, without the unsigned or extra-signed NTFS/exFAT
drivers that other tools add. The one FAT32 limit is 4 GB per file. WinDiskImager gets around it by splitting
the install image into `.swm` parts, which Windows Setup reads natively.

The default partition scheme is **MBR**, the same layout as Microsoft's Media Creation Tool. It boots on UEFI
and BIOS. **GPT** (UEFI only) is available as an option.

## Usage

### App

1. Donload the latest release from the releases section.
2. Mount the DMG and drag the app to your Application folder.
3. Run WinDiskImager.app
4. Choose or drop a Windows ISO (or an extracted folder).
5. Pick a USB drive.
6. Choose the boot and setup options.
7. Click **Write** and confirm.

### Command line

The command line tool is included in the app, so there's nothing else to install. Once WinDiskImager is in
your Applications folder, open Terminal and set a shortcut to the tool. It lasts until you close the window.

```sh
CLI=/Applications/WinDiskImager.app/Contents/MacOS/windiskimager-cli
```

List external USB disks, then check the ISO's version, editions, boot support and signing CA:

```sh
$CLI list
$CLI inspect ~/Downloads/Win11_25H2_x64.iso
```

In the commands below, replace `disk4` with your USB drive's identifier from `$CLI list`.

Pass the `--dry-run` flag to see what the tool would do without actually writing to the drive.

```sh
$CLI write --image ~/Downloads/Win11_25H2_x64.iso --disk disk4 --dry-run
```

Write the drive. **This erases the whole drive**; the tool will ask you to confirm first.

```sh
$CLI write --image ~/Downloads/Win11_25H2_x64.iso --disk disk4 \
     --bypass-requirements --bypass-online-account --local-account Me
```

Write a drive for UEFI, Secure Boot (2023 CA) and legacy BIOS. Please note that Legacy BIOS writes to the MBR, so it will need `sudo`:

```sh
sudo $CLI write --image ~/Downloads/Win11_25H2_x64.iso --disk disk4 \
     --legacy-bios --secure-boot-ca 2023
```

Run `$CLI --help` to see all options.

## Choosing the Secure Boot certificate

| Option | Boots with Secure Boot on | Doesn't boot with Secure Boot on |
|---|---|---|
| `original` (default) | Most modern PCs. The media signer is shown by `inspect`. | PCs that applied the KB5025885 revocation (DBX entry for PCA 2011) |
| `2023` | PCs whose DB has **Windows UEFI CA 2023**: aka newer hardware and Windows-updated PCs from 2024 onward | Older firmware that hasn't received the 2023 CA DB update |

The 2023 option needs media where `boot.wim` contains `Windows\Boot\EFI_EX`. That means Windows 11 24H2 or
later. You can check with `inspect` whether it's available.

## Legacy BIOS

When you turn this option on, WinDiskImager downloads `grldr`, `grldr.mbr` and `menu.lst` once. It uses the same
grub4dos component release that WinDiskWriter uses. The release is pinned and every file
must match a SHA-256 hash built into the app, or it isn't used. If you would like to bring your own you can pass `--grub4dos-dir` this will not be checked against the hash so do so at your own risk.
The files are cached in `~/Library/Application Support/WinDiskImager/grub4dos`.

The grub4dos boot code goes into the MBR. The partition table and disk signature are kept, and partition 1 is
marked active. Only MBR-partitioned drives are supported. The UEFI boot path stays unchanged.

## Contributing

Requirements: Xcode 16 or later (Swift 6), macOS 14 or later.

```sh
swift build
swift test                                  # unit tests + wimlib on synthetic images
WDI_E2E=1 swift test                        # also writes synthetic Windows images to scratch *disk images*
```

The end-to-end tests run against a disk image they create and attach themselves. They never touch a real disk and that gets around needing to worry about distributing a real windows iso or relying on developers to provide an image that's compatible.

The tests cover:

- WIM and solid-ESD sources, plus ISO sources
- splitting into `.swm` parts
- the 2023 CA boot manager swap
- `autounattend.xml` and `ei.cfg`
- target safety checks

Legacy-BIOS MBR installation needs root. The MBR merge logic has unit tests, but the root write itself still
needs a check on real hardware.

## License

WinDiskImager is free software, released under the **GNU General Public License v3.0 or later**. That's the
same license as WinDiskWriter; see [LICENSE](LICENSE).

Copyright (C) 2026 WinDiskImager contributors. Based on WinDiskWriter, Copyright (C) 2023 TechUnRestricted.

Third-party components:

- [wimlib](https://wimlib.net) 1.14.5, GPLv3+ (libwim is also LGPLv2.1+; built without NTFS-3G). See
  [ThirdParty/wimlib](ThirdParty/wimlib).
- [grub4dos](https://github.com/chenall/grub4dos), GPLv2+. It isn't bundled; it's downloaded only if you
  turn on legacy BIOS boot.

Windows is a trademark of Microsoft Corporation. This project has no affiliation with Microsoft.

## Support me

Any support is greatly appreciated, I create software in my spare time and keeping a Apple Developer ID is not free. If you find this software useful, please consider supporting me via [![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/W3I82CF0VO)