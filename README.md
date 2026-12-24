# Glass

[Download Glass for iPad](https://github.com/aloosely/Glass/releases/latest) · [Install via AltStore Classic](INSTALL.md) · [Roadmap](SCOPE.md) · [Test results](TESTING.md) · [Resume development](HANDOFF.md)

Glass mirrors a Mac display or window on iPad. Navigate with touch, a keyboard or a trackpad, and mark up a frame with Apple Pencil. The native apps live in Host and Pad, with the protocol in Shared.

## Install with AltStore Classic

On iPad, open **Browse → Sources → +** in AltStore Classic and paste this source URL.

```text
https://raw.githubusercontent.com/aloosely/Glass/main/source.json
```

Add **Glass**, then select the app to install. The public feed works without a GitHub login or a local source launcher. Keep AltServer available for signing and refresh. Use iPadOS 26 or later and [set up the matching Mac host](INSTALL.md#mac-host-and-pairing) on macOS 26 or later.

Use matching 0.6.0 apps for separate input and media connections, revised pacing, single-message taps, Display P3 on compatible iPads and single-pass Metal video. Select **Responsive** for faster interaction, **Adaptive** for everyday use or **Retina** for small text. Session settings open in a side panel. Tap the sliders button, then tap **Done** or the dimmed area to close. The version is also visible under **•••** on the Mac chooser.

## Design prototype

Open **index.html** in a browser to explore the offline prototype. No server, account or connection to a Mac is involved. Sample desktop pictures and app icons come from local macOS resources for this personal mockup.

## Run the native apps

See the [updated scope and roadmap](SCOPE.md) for release priorities and hardware checks. Glass is a native Mac menu bar host and a full-screen iPad app. The HTML prototype is a separate design reference.

**Development status** — On an earlier build, live view-only H.264 mirroring passed twice from the M4 MacBook Air to the 11-inch iPad simulator. The repeat showed at least 610 presentations at 2420 × 1566 with 609 changes between sampled frames. The 0.6.0 preview passed 69 core tests, including delayed replies and fallback to a single connection. The new iPad interactions and perceived quality need hardware testing. See [TESTING.md](TESTING.md).

Use Xcode 27 with the macOS and iOS SDKs. The deployment targets are macOS 26 and iPadOS 26. The checked-in project requires no generator at build time. To regenerate it after changing the source file list, use XcodeGen 2.46 and `Scripts/glass generate`. The Swift package has no external dependencies.

```sh
Scripts/glass check
Scripts/glass sim
Scripts/glass test
```

The simulator commands use the iOS 27.0 runtime and create an 11-inch M5 iPad called Glass 11 if needed. To choose a different installed iPad simulator, set `SIM_ID` to its identifier. Open the simulator in Xcode’s Device Hub. Use a real iPad for Pencil, Wi-Fi, keyboard and latency measurements.

For signed installations, choose your Apple development team in Xcode, sign into Xcode for iPad provisioning and use the device identifier from `xcrun devicectl list devices`. Quit an earlier copy of Glass Host before installing. Keep the same signing identity for the Mac app across upgrades.

```sh
TEAM=YOUR_TEAM_ID Scripts/glass host
TEAM=YOUR_TEAM_ID DEVICE=YOUR_IPAD_ID Scripts/glass ipad
```

The Mac installer launches `~/Applications/Glass Host.app`. Open its menu, check permissions and choose **Pair iPad**. The iPad installer targets only the specified device. The signed app is for personal development. Its provisioning profile may need renewal.

## Using the new controls

Use the chooser’s connection menu to restrict discovery to Wi-Fi, Ethernet or a local network. Tap the movable sliders button or hold two fingers still to open session settings. **Keyboard** types directly. **Scribble** keeps an editable draft until you tap **Insert**. [Session diagnostics](IMPLEMENTATION.md#session-diagnostics) are available on both devices. When the Mac allows remote control, use **Menus for** the active app to browse its commands. Switch **Finger input** from **Direct touch** to **Trackpad** for precise selection. Slide to move, tap to click, pause then drag to select and scroll with two fingers.

To try single-window viewing, turn on **Allow window selection** in Glass Host. Tap **Choose a window** in the iPad session menu. This exposes window titles and potentially covered content to the paired iPad. The connection begins on the desktop. Selecting a window suspends desktop input. The Mac can separately allow presses on verified visible buttons. It does not restrict the pairing to one window. Choose **Return to desktop** to resume the full display.

The 0.3 preview adds experimental extended display and 120 Hz modes, Mac tablet events from Pencil, a paired USB bridge, optional system audio and visible window buttons. Each is opt-in. The [feature guide](IMPLEMENTATION.md#extended-features-in-03) explains the limits and controls. A physical iPad is still required for hardware validation. The Mac host uses private runtime interfaces for optional display creation.

The app also includes a running app switcher, Mac shortcuts, selectable ink styles, per-Mac input settings, a lower-power profile and opt-in text and file transfer. Keep the Mac and iPad on matching versions. See the [interaction guide](IMPLEMENTATION.md) for gestures and limits. Run `Scripts/glass window-test` to exercise capture and decoding of a dedicated test panel on the Mac.

## Original design brief

Open the Glass folder as the project root. Read [the research](Research/README.md) and review the [interactive plan](index.html). The native apps now live alongside the original HTML simulation and Swift encoder probe. See the [implementation and first connection guide](IMPLEMENTATION.md), [test ledger](TESTING.md) and [Xcode project](Glass.xcodeproj).

**First milestone** — pair the M5 iPad Pro with the M4 Air and wirelessly mirror a single awake desktop, view-only. Make this an independent Swift project with macOS and iPadOS targets and a shared protocol library. Keep the host and client independent of other products. Keep the mockup available for comparison. Use a secure local connection and explicit peer approval. Confirm the peer before sending frames.

Then test nearby peer-to-peer Wi-Fi with no shared router, add direct input with a Mac stop control, and verify safe switching to the 8 GB M3 Air. Compare to Sidecar on hardware. Defer remote internet access, virtual displays and pressure in Mac drawing apps until the basic mirror is reliable.

Use the commands in Research/README.md for the repeatable host benchmark. No full-path latency measurements exist yet.

## Input priorities

Use the [adaptive controls and text entry design](Research/README.md#adaptive-controls-and-text-entry). A standard Bluetooth keyboard case is the baseline. Support Bluetooth mice and trackpads, Magic Keyboard, Apple Pencil Pro and touch without a case. Follow PROLED-style enlarged finger controls while keeping pointer clicks precise. Use the iPad's native keyboard and Scribble for text input. Floating and full-width layouts in the HTML are demonstrations.

Try **Type** in the preview or open **Quick menu → Type or Scribble**. Tap the sample window buttons with a finger or press W to expand them. Try tapping Window with touch and then clicking it with a pointer. M opens the quick menu outside text entry.
