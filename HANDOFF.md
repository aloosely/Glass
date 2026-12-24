# Resume work on Glass

The private repository is [aloosely/Glass](https://github.com/aloosely/Glass). Use the [latest release](https://github.com/aloosely/Glass/releases/latest) to install without ChatGPT. Read [INSTALL.md](INSTALL.md) first. Releases contain the iPad device IPA and an on-demand local AltStore Classic source. The Mac host builds from the matching tag in Xcode.

## Current checkpoint

The owner requested feature work without frequent builds. Keep the simulator off and avoid automatic build loops. The last local install kit is 0.2.0 in .build/ReleaseKit on the development Mac. The source has subsequent uncompiled edits. A previous simulator install stalled and its temporary probe was removed. When ready to test, consolidate changes in one build. The commands below are reference steps for that milestone.

## Resume on this Mac

1. Open the local Glass checkout and run `git status -sb`. Preserve local work and inspect any changes before updating. Check `git log -3 --oneline` and `gh release list` for the most recent checkpoints.
2. Read [SCOPE.md](SCOPE.md), [IMPLEMENTATION.md](IMPLEMENTATION.md) and [TESTING.md](TESTING.md). The original design prototype in index.html and Research directory stay intact. All native code is in Host, Pad and Shared. No third-party streaming or control code is required.
3. Run `swift test`, `Scripts/glass check` and `Scripts/package` to validate a checkout. Use the same team for Mac signing. Rebuild both apps together after wire format changes. Do not distribute credentials or pairing information.
4. Reinstall the regular client with `Scripts/glass sim` for the dedicated simulator. Avoid running the simulator simultaneously with memory-heavy workloads. The physical iPad has been deferred. Do not install there until the owner chooses to.
5. For a release, inspect the changes, commit only source and project files, verify repo privacy, push main, and publish the IPA, source zip and SHA256SUMS from .build/ReleaseKit under a new version tag. Download them again, verify checksums, unzip the kit and run `python3 altstore.py --check` inside it.

## Acceptance work

* Start by testing the latest matching builds. A previous live mirror run does not establish the performance of a newer build. The simulator uses Core Animation and physical iPad uses Metal.
* Real-desktop testing was authorized for a temporary view-only mirror with no saved desktop images. That test ended and trust was removed. Do not restore pairing, issue remote input or access real clipboard contents without a new authorized test. Keep generated tests restricted to their own content.
* The first interactive test needs a disposable document and permission for remote input. Check switching apps and displays, text focus, lost keyboard modifiers, zoom, scroll, menu commands, forgotten devices and sleep.
* Test the M5 iPad, M3 Air and accessories in person. Measure latency, unique changes, sustained frame rate and actual network routes. Separate application behavior from system constraints. Keep high refresh, virtual displays, Mac tablet support and USB transport experimental.
* Keep Glass independent of Studio Mac and outside projects. Sill is a product reference only. Do not import or translate its sources, tests, documentation or assets.
