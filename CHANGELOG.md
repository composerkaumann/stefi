# Changelog

## 1.0.12 (13) — 2026-12-16

- Fix a SwiftUI crash when removing videos or clearing the batch. Clearing the list returns to the start screen.
- Move Remove from List beside the filename and add a minus icon and button border.

## 1.0.11 (12) — 2026-12-16

- Clear All resets the batch. Remove from List excludes an individual video across rescans. Both leave files on disk.
- Rename Clear to Deselect All to distinguish clearing checkmarks from removing videos.

## 1.0.10 (11) — 2026-12-16

- Start without a folder picker. Open Folder scans only the selected directory.
- Add Files supports multiple selections and Finder drops append videos to the same list.
- Preserve existing selections when appending, skip duplicate paths and rescan mixed batches.

## 1.0.9 (10) — 2026-12-16

- Require macOS 26 on Apple Silicon. Update the toolbar, processing controls and progress display with SwiftUI Observation and Liquid Glass.
- Exclude recognized commentary, prefer default program audio and convert Dolby and DTS mono to stereo AAC. Limit stereo peaks before encoding.
- Reject premature input termination and shortened video streams when detectable. Track errors throughout timestamp processing.
- Reduce memory use during verified SMB copies and report delayed write failures. An interrupted copy may leave a partial file at the logged path to protect concurrent replacements.

## 1.0.8

- Remove the pre-processing confirmation dialog. Process Selected, Enter/Return
  and Process All start directly; existing inline track information remains available.
- Automatically use the displayed .st.mkv output for containers that cannot hold AAC.

## 1.0.7

- Retry once when copied video fails specifically with non-monotonic DTS.
- Allow FFmpeg's timestamp correction only on that retry; reject unrelated errors
  and audio decode failures, and keep strict first-pass behavior for all files.
- Verify complete copied video/subtitle/audio payload hashes and media duration
  before publishing a timestamp-corrected output.
- Show the timestamp-correction stage and a note on successfully corrected files.

## 1.0.6

- Fix final output publication on SMB shares that reject RENAME_EXCL.
- Fall back to an exclusive hard link or exclusive file creation with SHA-256
  verification, retaining no-overwrite protection for existing files and symlinks.
- Keep verified temporary results if final publication fails; report their location.
- Support safe cancellation during the copy fallback and log saving progress.

## 1.0.5

- Leave files with exactly one mono audio stream untouched, including Dolby mono.
- If no suitable stereo exists, prefer copying existing mono over encoding surround.
- Show COPY MONO for mono preservation, and include mono in the ready-file count.
- Validate copied channel count as well as audio codec and sample rate.

## 1.0.4

- Add a native SteFi.xcodeproj with a shared Run/Test scheme, app target, static
  StereoCore library and both existing test targets.
- Release packaging now builds through Xcode; version settings are synchronized
  with the persistent internal version files after a successful release.
- Include the existing app icon and Info.plist in the Xcode project.
- Hosted tests skip interactive startup panels.

## 1.0.3

- App name and filename remain SteFi / SteFi.app; versions stay in internal metadata.
- Remove the version suffix beside the window heading.
- Future builds retain the previous SteFi.app in an internal archive folder.

## 1.0.2

- Files start unchecked after folder selection and every rescan.
- Visible Open Another Folder (O) and Rescan (R) buttons; plain keys, no Command.
- Process Selected is the Return / keypad Enter default action and stays disabled with no selection.

## 1.0.1 — SteFi

- Name and app identity changed to SteFi; icon shows a display between two speakers.
- Live FFmpeg statistics: FPS, frames, speed, media time, elapsed time, estimated
  remaining time, output size, file progress and overall batch progress.
- Verification is a distinct phase; a file is complete only after validation and
  safe publication. Missing statistics are displayed as unavailable.
- FFmpeg and ffprobe remain external. Missing-tool alert includes a Homebrew guide,
  including Homebrew installation, copyable commands and Check Again.

## 1.0.0 — Initial native app

- Nonrecursive folder scan and numbered selection, with selected/all processing.
- Preserve suitable stereo; convert Dolby/DTS and other unsuitable audio to AAC
  stereo at 320 kb/s, explicitly keeping the source sample rate.
- Preserve video/subtitles; validate outputs; never overwrite source or destination.
- Audio-track picker and language warnings; explicit MKV container consent.
- Cancellation, processing logs and Finder reveal.
