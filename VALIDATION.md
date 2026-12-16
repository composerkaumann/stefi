# SteFi verification

## 1.0.8 (build 9) — direct processing

- Removed the pre-processing NSAlert from AppModel.run. Selected/all processing
  starts directly, including outputs requiring automatic .st.mkv containers.
- Hosted integration test processed the selected MKV, left the unselected WebM
  alone, then processed the remaining WebM through Process All without a prompt.
  Empty selection stayed idle; original bytes and the completed output were unchanged.
- Xcode tests: 53 passed, 3 opt-in tests skipped, 0 failures.
- Xcode Release build succeeded with the stable SteFi.app name.

## 1.0.7 (build 8) — copied-video timestamp recovery

- Full-file regression used a private copy of the reported Ludwig episode. Strict
  processing failed with the reported copied-video DTS error; the single retry
  completed in the production engine. Output duration: 3548.621 seconds.
- The complete copied H.264 video and DVB subtitle payload hashes matched the
  source. Output audio: exactly one AAC stereo track at the source 48000 Hz.
  SHA-256 of both the original user file and the test input stayed unchanged.
- Swift test run: 53 passed, 2 opt-in SMB tests skipped, 0 failures. The full-file
  test took about 152 seconds and removed its private test artifacts afterwards.
- Final Xcode tests: 52 passed, 3 opt-in tests skipped, 0 failures. These include
  narrow retry classification, rejection of other errors and non-video timestamp
  corrections, cancellation, copied-audio preservation and changed-payload rejection.
- Xcode Release build and strict signature verification passed. Installed
  /Applications/SteFi.app is 1.0.7 / build 8; previous app retained under
  /Applications/.SteFi-backups/. The installed executable matches the Release artifact.

## 1.0.6 (build 7) — SMB publication fix

- Reproduced the original failure on the mounted Synology SMB share: the exclusive
  rename operation returned ENOTSUP (45). Automatic publication selected exclusive
  creation plus SHA-256 verification and succeeded on that same share.
- 45 Swift tests passed, 0 failures, 0 skips, with STEFI_SMB_TEST_ROOT enabled.
- Actual SMB tests: binary output matches source, existing output remains unchanged,
  cancellation removes its own partial copy, and the verified source remains intact.
- Real generated DTS stereo video processed directly on SMB: AAC stereo at the
  original 44100 Hz, source file hash unchanged, video packet hash unchanged.
- Deterministic fallback tests cover unsupported rename/link, short writes,
  disk/write errors, corruption, cancellation, competing writers and dangling symlinks.
- Failed final publication retains the completed verified scratch result and reports
  its path. No local media staging is used. All SMB test artifacts were confined to
  uniquely created test directories and removed afterwards.
- Xcode Release build and strict code-signature verification passed. Installed
  /Applications/SteFi.app is 1.0.6 / build 7, with the prior app retained in
  /Applications/.SteFi-backups/. The running app was not terminated automatically.

## 1.0.5 (build 6) — mono preservation

- Xcode Debug tests: 32 passed, 0 failed, 0 skipped.
- Single AAC, AC3 and FLAC mono files are absent from the processing list; source
  file hashes remain identical and no .st outputs are created during scanning.
- Mono + default surround: existing AAC mono (44100 Hz) and AC3 mono (48000 Hz)
  are selected and copied, leaving exactly one mono track in the .st output.
- Copied mono audio, video and subtitle packet hashes match their source streams;
  original file hashes remain identical. The resulting mono files need no cleanup.
- Suitable stereo remains preferred when mono is also present. Two-channel DTS
  and Dolby still require encoding. Mono/stereo channel changes fail validation.
- Release built as dist/SteFi.app; internal version 1.0.5 / build 6.

## 1.0.4 (build 5) — Xcode project

- SteFi.xcodeproj recognized by Xcode with SteFi, StereoCore, StereoCoreTests
  and SteFiTests targets; shared SteFi scheme supports Run, Test and Archive.
- Xcode Debug tests: 25 passed, 0 failed, 0 skipped, including real FFmpeg media
  integration tests and hosted app-selection tests.
- Xcode Release packaging succeeded as dist/SteFi.app; strict signature validation passed.
- Internal metadata: 1.0.4 / build 5; version xcconfig matches VERSION and BUILD_NUMBER.
- Native arm64 executable, macOS 14 deployment target; icon matches Resources/AppIcon.icns.
- StereoCore is statically linked. FFmpeg and ffprobe remain externally installed tools.
- Existing output-archive packaging tests passed (2 tests).

## 1.0.3 (build 4)

- Built successfully as `dist/SteFi.app`; version appears only in bundle metadata.
- Strict code-signature validation passed.
- 25 Swift tests and 2 stable-package-name tests passed.
- Apple Silicon arm64 executable with macOS 14 deployment target.
- No bundled FFmpeg, ffprobe, Helpers directory or third-party Frameworks directory.

## 1.0.2 verification

- Version 1.0.2 (build 3): release build and strict code-signature validation passed.
- 25 automated tests passed, including new default-selection, explicit-selection
  and real scan/rescan selection-reset tests.
- Actual app UI: all three candidates initially unchecked; Process Selected disabled.
- Return and keypad Enter with no selection left the window unchanged.
- With exactly one file checked, both Return and keypad Enter opened the
  confirmation for exactly one file. Tests cancelled these dialogs without processing.
- Plain R rescanned and reset all checkboxes. Plain O opened the folder picker.
- Both labelled buttons are visible in the main window; layout visually checked.

## Previous media-processing verification (1.0.1)

Validated on an Apple Silicon Mac with locally installed Homebrew FFmpeg 9.0.1.

- `swift test`: 22 tests passed, 0 failures, including 8 real-media integration tests.
- Release build: native arm64 executable, deployment target macOS 14.
- `codesign --verify --deep --strict`: passed, ad-hoc local signature.
- Bundle contains only the SteFi executable, resources and metadata; no FFmpeg,
  ffprobe or copied third-party libraries. No Docker, installation or Homebrew
  modification was performed.
- UI: automatic folder picker, scan, selection clearing, Process All, Process
  Selected, language/MKV confirmation, successful completion, installation guide
  and Check Again checked in the actual native app.
- UI progress on generated 20-minute AC3 5.1 test: 1795 FPS, 74.8x, 44.0%, elapsed
  7 seconds, remaining estimate 8 seconds, output 19.1 MB during conversion.
  Final output: MPEG-4 video copied, exactly one AAC 2-channel audio stream at
  the original 48000 Hz; output duration 1200.016 seconds.
- Short DTS stereo fixture became AAC stereo at its original 44100 Hz.
- Tests compare original file hashes and copied packet hashes, retain multiple
  subtitles/attachments/chapters, protect existing files and dangling symlinks,
  refuse changed sources and remove only owned temporary files after cancellation.
- Missing tool detection and invalid/unknown progress values are tested without
  removing or changing the real installed FFmpeg tools.

This is not a full-length film compatibility guarantee. Unusual stream/container
combinations may fail safely. macOS 26 is the deployment target, not a tested OS
matrix. The app is not Developer ID notarized.

## SMB validation on 2026-12-16

Xcode passed 73 tests and skipped three fixture-dependent tests. Both mounted
SMB tests passed separately with STEFI_SMB_TEST_ROOT set. Only the external
timestamp regression fixture remained untested. The share returned errno 45
for exclusive rename and used exclusive copy with SHA-256 read-back. A generated
DTS file converted to 44.1 kHz stereo AAC with unchanged original and video
hashes. Collision and cancellation checks passed.

Tests injected network errors during rename, link, partial write, synchronization
and close. The share remained mounted throughout. Actual server outages and
reconnection timing were not tested. Cancellation can only take effect after
a pending filesystem call returns. Check the logged destination for a possible
partial copy before retrying.

## Large-file copy measurements on 2026-12-16

Compared a353d29 with a reusable 4 MiB buffer. A standalone optimized Swift
driver compiled with swiftc -O called FileSafety.publish with rename and link
forced to ENOTSUP. Each run used a fresh process, measured wall time through
SHA-256 read-back and close, and sampled getrusage(RUSAGE_SELF).ru_maxrss.
These measurements exclude the GUI and FFmpeg. The 129,378,602-byte MKV was
generated with testsrc2 at 3840x2160, 24 fps, 15 s, MPEG-4 q3 and AC-3 5.1.

| Storage | Peak RSS before | Peak RSS after | Seconds before | Seconds after |
|---|---|---|---|---|
| Local | 140.2 MiB | 12.2 MiB | 0.123, 0.145, 0.138 | 0.176, 0.140, 0.138 |
| SMB | 140.3 MiB | 12.3 MiB | 4.411, 0.860 | 4.816, 1.216 |

SMB order was old, new, new, old. Both new timings were slower in their
respective pairs. Cache state was uncontrolled and samples varied widely.
These results demonstrate a memory reduction, with no demonstrated speedup.

A local 2 GiB sparse zero-filled input peaked at 12.3 MiB with the new code.
Two further 4 MiB buffer runs took 1.886 and 1.880 s. A 1 MiB variant took
1.892 and 1.979 s at roughly 9.3 MiB. Retained the existing 4 MiB block size.
The sparse input exercises file size and buffer reuse, not film decoding.

## 1.0.9 (10) release check — 2026-12-16

Xcode built successfully. 75 tests passed and three fixture-dependent tests
were skipped. The two mounted SMB tests passed separately, as did both Python
packaging tests. The full-length external timestamp fixture was unavailable.
Release packaging verified arm64 only and macOS 26.0. The executable load
command also reports macOS 26.0. The bundled icon matched the source and
strict ad-hoc signature verification passed. This local build is not notarized.
Playback on the target television and Infuse was not tested.
