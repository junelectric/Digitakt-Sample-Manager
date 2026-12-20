# Digitakt Sample Manager

<img src="Assets.xcassets/AppIcon.appiconset/icon_128x128.png" alt="Digitakt Sample Manager icon" width="96" height="96">

**A native macOS sample manager for the Elektron Digitakt and Digitakt II.**

Make your samples easier to find, audition and organize — from +Drive to Project RAM, without losing track of which sample is in which slot.

Digitakt Sample Manager started with a simple frustration: a sample library is only useful if you can find the right sound quickly and put it exactly where you want it. This is a tool built by a Digitakt user, for Digitakt users.

**Version 1.0.1 — release candidate** · macOS 14 or later · Native SwiftUI / AppKit · USB MIDI

![Digitakt Sample Manager connected to Digitakt II via USB, showing +Drive samples and Project RAM side by side](docs/screenshots/digitakt-ii-project-ram.webp)

*Digitakt II connected over USB: the green A001 indicator matches the corresponding Project RAM slot, with estimated free RAM and sample sizes visible.*

> [!IMPORTANT]
> This is an independent, unofficial application. It is not affiliated with or endorsed by Elektron. It is intended primarily for organizing samples **before composing**. Moving or removing a Project RAM sample does not update existing pattern, track or sample-lock references. Make a backup of your project on your Digitakt before editing its sample slots.

## What you can do

- **Two-pane workflow.** Browse the +Drive folder tree on the left and the current Project RAM on the right. Drag one or more samples to the empty slots you choose.
- **Organize Project RAM.** Move multiple samples together, rearrange slots and remove RAM registrations without deleting the original +Drive files.
- **See what is already loaded.** Green indicators and slot addresses on +Drive samples show where they are used in the current project, across all RAM banks. Filter by RAM registration or sort by slot address.
- **Audition directly on your Mac.** Double-click for a quick one-second preview; use the context menu for full playback. A local audio cache makes repeat auditions faster.
- **Inspect and convert stereo samples (Digitakt II).** Display MONO/STEREO information, estimate potential RAM savings and create separate mono copies on the +Drive. Originals are preserved.
- **Keep track of memory.** See an estimated remaining Project RAM percentage and size for Digitakt II, plus sample sizes and the total size of selected unique RAM samples.
- **Copy samples from Digitakt II to the original Digitakt.** Choose the destination +Drive folder, drag over multiple samples, and automatically convert stereo to mono when necessary. Existing files with the same name are skipped.
- **Search, select and customize.** Search multiple words, use standard Mac multi-selection shortcuts and choose from four list font sizes.

## Compatibility

| Device | Project RAM slots | Main features |
| --- | ---: | --- |
| Digitakt II | 1,016 (8 banks of 127) | Browse, audition, RAM editing, RAM indicators, stereo-to-mono conversion, estimated RAM space |
| Original Digitakt (OG) | 127 | Browse, audition, RAM editing, RAM indicators; receive samples from Digitakt II |

Development hardware included Digitakt II OS 1.16 and original Digitakt OS 1.53. Version 1.0.0 is based on the maintainer's hardware-tested 0.2.12 build. Other firmware versions and hardware combinations have not been comprehensively tested.

Version 1.0.1 is based on stable 1.0.0. It selects Japanese when the first preferred application language is Japanese and English otherwise. The application supports macOS per-app language preferences; restart after changing the language. The maintainer reported successful localization testing (build 17) on macOS; the screenshot above shows a live Digitakt II running OS 1.17. Build 18 replaces the app icon and documentation only. Other firmware versions remain subject to testing.

For Japanese users: [original Japanese 1.0.0 development notes](README.ja.md).

## Build and run

Requirements:

- A Mac running macOS 14 (Sonoma) or later.
- Xcode or compatible Xcode Command Line Tools with Swift 6.
- A USB-connected Digitakt or Digitakt II for hardware operations. A demo mode is available without hardware.
- No third-party runtime libraries are required.

From the repository root, run:

```sh
bash build-app.sh
open "Digitakt Sample Manager.app"
```

The script creates a locally ad-hoc-signed app bundle. The source build is not a notarized distribution. Alternatively, open `DigitaktSampleManager.xcodeproj` in Xcode and select the **Digitakt Sample Manager** scheme and **My Mac**.

To check the English UI on a Japanese Mac without changing your system language, quit any running copy of the app and launch the test build from its own folder:

```sh
open -n "Digitakt Sample Manager.app" --args -AppleLanguages '(en)'
```

Use `(ja)` instead to check Japanese. Quit the app before launching in another language. You may also choose an app-specific language in macOS System Settings → General → Language & Region → Applications, if available.

To run the test suite on macOS:

```sh
bash test.sh
```

## Quick start

1. Connect your Digitakt via USB and launch the app.
2. Choose **Digitakt II** or **Digitakt OG** in the toolbar. The app attempts to connect to the selected model.
3. Browse a folder in the left-hand +Drive pane.
4. Double-click a sample to hear its first second. Right-click and choose **Audition Full Sample** for full playback.
5. Select multiple samples using Command-click or Shift-click, then drag them to an empty starting slot on the right. The selection is loaded into contiguous empty slots.
6. Drag samples within Project RAM to reorganize them. Digitakt II also supports dragging across RAM banks.
7. Use **Refresh** (Command-R) after changing the project or samples on your Digitakt or in another application.

| Japanese UI | English UI |
| --- | --- |
| USBから読み込む | Connect via USB |
| デモに戻す | Demo Mode |
| すべて / RAM登録済み / 未登録 | All / In RAM / Not in RAM |
| RAM番地順 | RAM Slot Order |
| 表示中のRAM登録済みを一括選択 | Select All Visible Samples in RAM |
| MONO / STEREO を確認 | Inspect MONO / STEREO |
| 全編を試聴 | Audition Full Sample |
| 選択をRAMから外す | Remove Selection from RAM |
| 選択をOGへコピー | Copy Selection to OG |
| 転送・確認停止 | Stop Transfer |

### Save RAM with mono copies (Digitakt II)

Select one or more samples in +Drive, right-click and choose **Inspect MONO / STEREO** to inspect their channel formats. Then choose **Convert to Mono…**.

A stereo file is downmixed to 48 kHz, 16-bit mono PCM by averaging the left and right channels. A new file with a `_MONO` suffix is created in the same folder. Existing mono files and conflicting names are skipped; the original file and existing RAM registrations are not changed.

To actually free RAM, use the mono copy in place of the stereo sample and remove the old registration only when it is safe to do so. Listen to the mono result first: stereo material with phase differences can lose content when summed.

### Copy from Digitakt II to Digitakt OG

Connect both devices via USB, select **Digitakt II**, and switch the right pane to **OG +Drive**. Choose a destination folder on the original Digitakt, then drag the selected source samples into it.

The app copies native mono samples and downmixes stereo samples to mono, checks for filename conflicts, and reads back the destination audio to verify the transfer. It does not automatically register copied files into the destination's Project RAM.

## Read before editing

- Work in a backed-up or disposable project until you are familiar with the application.
- Project RAM editing changes slot occupancy, not the pattern references that point to those slots. Reorganizing a populated project can therefore change how it sounds.
- RAM moves are planned to avoid overwriting unrelated occupied slots. The destination is checked before the source registration is removed. If communication becomes uncertain, the app stops instead of automatically retrying writes.
- The app saves RAM placement snapshots as JSON in `~/Library/Application Support/Digitakt Sample Manager/RAM Backups/`. These are diagnostic records, not audio or pattern backups, and there is no automatic restore feature.
- Deleting a sample from the **OG +Drive** is different from removing a RAM registration. It permanently removes the device's file after confirmation. Avoid deleting files used by saved projects.
- Estimated RAM space and selected sample sizes are calculated from device-reported sample sizes; duplicate references are counted once. Treat these figures as estimates, not exact device memory readings.
- Do not use Elektron Transfer or another editor to manipulate the same device while a transfer or RAM edit is in progress.
- Use Refresh and inspect the hardware after a connection failure before performing another write.

## Technical notes

Written in Swift using SwiftUI, AppKit, CoreMIDI and AVFoundation. The app communicates with the hardware through USB MIDI and provides a mock-device mode for UI development.

See [PROTOCOL.md](PROTOCOL.md) for the communication scope, verification strategy, hardware test notes and references to the public Elektroid and elk-herd implementations that informed the protocol research. No third-party runtime dependencies are declared in the Swift package.

## Feedback

If you encounter a problem, please include the following in a GitHub issue:

- Digitakt model and firmware version
- macOS version and app version
- What you were trying to do, and the steps to reproduce it
- Any error message, with private details removed

Start with a small test sample in a backed-up project. Please do not post personal information, private sample files or full project backups in public issues.

Built for the enjoyment of making music, not for the enjoyment of managing files.

## License and acknowledgments

Copyright © 2026 junelectric. The software is distributed under the GNU General Public License, version 3 only (GPL-3.0-only). See [LICENSE](LICENSE).

The communication protocol research drew on public material from [Elektroid](https://github.com/dagargo/elektroid) and [elk-herd](https://forge.glyphic.com/mark/elk-herd). See [PROTOCOL.md](PROTOCOL.md) for scope and development notes. The Swift implementation has no declared third-party runtime dependencies.

Digitakt and Elektron are used solely to identify compatible hardware. This is an independent, unofficial project, not affiliated with or endorsed by Elektron. No sample audio is included.
