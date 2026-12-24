# Resume work on Glass

The public repository is [aloosely/Glass](https://github.com/aloosely/Glass). Use the [latest release](https://github.com/aloosely/Glass/releases/latest) to install without ChatGPT. Read [INSTALL.md](INSTALL.md) first. Releases contain the iPad device IPA and an on-demand local AltStore Classic source. The Mac host builds from the matching tag in Xcode.

## Current checkpoint

Version 0.7.0 adds LAN-first discovery, TCP reports, per-frame gap comparison, motion receipts and a measured limit on the age of queued frames. Version 0.6.0 added GPU completion scheduling, a single-pass Metal renderer, write-aware pacing, motion coalescing, Responsive and Retina. Version 0.5.1 added timing by stage, a report timeline and comparisons. Run `Scripts/report --compare-back 1 --timeline` to compare the latest two sessions. The 0.5.0 preview introduced separate control and media connections, revised pacing and detail presets, single-message taps and timing through Metal presentation. It includes the direct keyboard, Scribble drafts, revised gestures, a movable settings button, explicit SDR color management, HEVC and per-session timing. After a test, use `Scripts/report` on the Mac before making further tuning decisions. See the [diagnostics guide](IMPLEMENTATION.md#session-diagnostics). Keep logs local. The 73 tests and the Mac video and USB fixtures passed. The UI on hardware still needs testing. The 0.3.0 simulator install previously timed out. Treat the simulator’s installed app as outdated and avoid booting it under load.

## Resume on this Mac

1. Open the local Glass checkout and run `git status -sb`. Preserve local work and inspect any changes before updating. Check `git log -3 --oneline` and `gh release list` for the most recent checkpoints.
2. Read [SCOPE.md](SCOPE.md), [IMPLEMENTATION.md](IMPLEMENTATION.md) and [TESTING.md](TESTING.md). The original design prototype in index.html and Research directory stay intact. All native code is in Host, Pad and Shared. No third-party streaming or control code is required.
3. Run `Scripts/glass check` once for unit tests and Debug builds, followed by `Scripts/loopback-test` and `Scripts/cable-test`. Run `Scripts/package` only for a device release. Use the same team for Mac signing. Rebuild both apps together after wire format changes. Do not distribute credentials or pairing information.
4. After a Debug build, run `SIM_ID=<dedicated-device-uuid> INSTALL_GLASS=1 Scripts/session-test` with the actual Glass 11 identifier. This runs the isolated panel test and updates the regular app on success. Avoid running the simulator simultaneously with memory-heavy workloads. The physical iPad has been deferred. Do not install there until the owner chooses to.
5. For a release, inspect the changes, commit only source and project files, check for credentials and personal data, push main, and publish the IPA, source zip and SHA256SUMS from .build/ReleaseKit under a new version tag. Download them again, verify checksums, unzip the kit and run `python3 altstore.py --check` inside it.
6. Run `Scripts/public-source --update 0.7.0` with the new version after publishing the release. It reads the public IPA from the version tag and checks the published checksum and icon. Commit and push the updated `source.json`, then run `Scripts/public-source --check` to verify anonymous access through the stable feed URL.

## Acceptance work

* Start by testing the latest matching builds. A previous live mirror run does not establish the performance of a newer build. The simulator uses Core Animation and physical iPad uses Metal.
* Real-desktop testing was authorized for a temporary view-only mirror with no saved desktop images. That test ended and trust was removed. Do not restore pairing, issue remote input or access real clipboard contents without a new authorized test. Keep generated tests restricted to their own content.
* The first interactive test needs a disposable document and permission for remote input. Check switching apps and displays, text focus, lost keyboard modifiers, zoom, scroll, menu commands, forgotten devices and sleep.
* Test the M5 iPad, M3 Air and accessories in person. Measure latency, unique changes, sustained frame rate and actual network routes. Separate application behavior from system constraints. Keep high refresh, virtual displays, Mac tablet support and USB transport experimental.
* Keep Glass independent of Studio Mac and outside projects. Sill is a product reference only. Do not import or translate its sources, tests, documentation or assets.
