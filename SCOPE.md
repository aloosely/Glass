# Glass product scope

Glass turns an 11-inch iPad Pro into a touch surface for either MacBook Air. The first release should let Brian choose an awake Mac from the couch, open and edit a document, switch apps, mark up a frame with Pencil, and reconnect without going back to the Mac. The Mac has a menu bar host. Session controls on iPad disappear when dismissed.

## Seven phases and the current preview

Each row describes the native feature work in the preview and the remaining acceptance work. The implementation has reached Phase 7. A release still needs the physical tests below.

| Phase | In the preview | Still open |
| --- | --- | --- |
| 1 · Control | Direct touch and trackpad modes, keyboard mapping, Mac shortcuts, pointer, window controls and displays | Paired editing session, Bluetooth hardware, reconnect during a drag |
| 2 · Native interaction | App menus, running-app switcher, Focus tracking, text editor, Scribble and local zoom | Third-party app behavior, complex input methods and custom Accessibility controls |
| 3 · Pencil | Hover, separate squeeze and double-tap preferences, Pencil-only ink, undo, redo, export and optional Mac pressure, tilt and rotation | Physical Pencil Pro, third-party Mac tablet pressure and tilt |
| 4 · Windows | Window picker, refit, desktop return, optional visible button presses and experimental extended desktop | Test occlusion and display lifecycle. Free-form input is desktop-only |
| 5 · Connections | Trusted local sessions, automatic, LAN, Wi-Fi and Ethernet filters plus experimental paired USB | Proof of direct radio and cable paths, M3 Air and network changes |
| 6 · Performance | Adaptive resolution and bitrate, power-saving profile, separate render and decode rates, optional high refresh for eligible displays | Physical latency, energy, sustained 60 fps and experimental 120 fps |
| 7 · Extras | Per-Mac input preferences, opt-in text and file handoff, native menus, opt-in desktop audio, public AltStore distribution and recovery instructions | File handling, audio sync and interruptions, privacy and accessibility on hardware |

Use matching 0.6.0 apps. The package includes the per-Mac preferences, automatic keyboard, per-tool ink choices, window refit and stream continuity changes. Optional features and their limits are described in the [feature guide](IMPLEMENTATION.md#extended-features-in-03). The [test ledger](TESTING.md) separates the verification stages.

## Acceptance priorities

| Priority | What the user can do | What will establish readiness |
| --- | --- | --- |
| 1 · Desktop control | Select either paired Air, mirror a display, choose Fit, Fill or Focus, zoom locally, tap and drag with a finger, use a mouse or Pencil, scroll and select text. Switch to a relative trackpad for small targets. | Repeat real document editing, menu selection, window movement and scrolling at each zoom level. No input before a frame or after a switch. No stuck buttons or modifiers during interruption. |
| 2 · Typing and touch adaptations | Use an ordinary Bluetooth case and separate mouse. Remap PC modifiers, repeat navigation and edit keys, use shortcuts, native floating or docked keyboard, IME, emoji and Scribble. Reach app menus and enlarged window buttons without obscuring the workspace. | Check with a third-party case first. Verify correct focus and cursor visibility, unplugging accessories during a shortcut, secure-field behavior and fallback when Accessibility information is incomplete. |
| 3 · Windows | Choose a window by app or title. View it independently, then return explicitly to the desktop. Refit after a resize. Try button presses only when the Mac owner enables them. | Check occlusion, movement between displays, resizing, sheets, full screen, minimize and close. For interactive windows require verified hit testing and focus immediately before input. Never type or click into the covering app. |
| 4 · Pencil | Use hover and precision clicks, choose actions with squeeze or double tap, annotate a frozen frame, erase, undo and share. Keep the ink local to iPad. | Physical Pencil Pro checks for palm rejection, local latency, pressure, tilt, roll and alignment. Keep handwriting recognition separate from drawing. Professional Mac tablet input has a separate compatibility test. |
| 5 · Connections and performance | Resume trusted connections, switch between Macs, recover interrupted video, keep text legible and favor low latency. Verify same-network and router-free Wi-Fi, then test the paired USB bridge with Wi-Fi disabled. | Measure actual interfaces and traffic, reconnect time, unique updates, end-to-end median and p95, energy and memory on both Airs. Target 60 fps with changing content. Compare H.264 and HEVC against Sidecar. |
| 6 · Finish | Add opt-in authorized Mac previews, more predictable gesture settings, accessible controls, dark and light mode refinements and clear recovery messages. | Test Dynamic Type, VoiceOver, Reduce Motion, interrupted sessions, lock, sleep and forgotten devices. Avoid saving a desktop preview by default. |

Work on reliability, performance and privacy accompanies each stage. The next acceptance test is one uninterrupted editing session on a real iPad using a disposable document. Simulator testing continues while device signing is deferred.

## What exists now

* **Verified before this feature pass** — Two view-only desktop streams from the M4 Air reached the simulator presentation layer. The second observed at least 610 presentations and 609 sampled changes over 22.30 seconds at 2420 × 1566. No physical display timing is implied.
* **Implemented, awaiting interactive verification** — Direct touch, adaptive window actions, mouse and trackpad events, Bluetooth keys, local zoom, display selection, Pencil pointer, PencilKit markup, native text and Scribble. The latest additions include searchable app menus, a relative trackpad with edge following, keyboard shortcuts, a running-app switcher, profile selection, per-Mac input settings and session-only clipboard approval.
* **Window capture verified locally** — The Mac can capture and decode a changing test window in isolation. The iPad picker and window stream need a paired test. Window selection is off until enabled on the Mac. Control is restricted to full desktop sessions.
* **Hardware checks outstanding** — M5 iPad GPU and Pencil, M3 Air, Bluetooth and Magic Keyboard, physical network path and sustained performance. See the [test ledger](TESTING.md).

## Research and optional extensions

| Area | Decision |
| --- | --- |
| Direct wireless and wired | Keep encryption and explicit trust on every route. Test peer-to-peer Wi-Fi, Ethernet and the USB bridge independently. Verify cable use before labeling a route wired. |
| Dedicated desktop | Validate extended desktop creation, native resolution, teardown and independent app windows. Prefer supported APIs. Isolate any version-sensitive experiment so a macOS update cannot break normal mirroring. |
| 120 Hz | Separate local cursor, zoom and ink refresh from the video source. Require a true high-refresh source and count unique frames through presentation before claiming 120 fps. |
| Mac drawing apps | Check transmitted pressure, tilt and rotation against app behavior. Verify in named Mac apps before offering a professional drawing mode. |
| Optional workflows | Evaluate Mac app launch, trackpad gestures for Spaces and Mission Control, app-directed pinch, accessibility-based window sizing and a pointer-following magnifier. |
| Privacy-sensitive extras | Text and file transfer require separate per-connection permissions on the Mac. Desktop audio requires both devices to opt in. Off-LAN access remains out of scope. Recording, persistent thumbnails, display darkening and automatic Mac locking are outside the first release. |

## Independence

Use [Sill’s public project](https://github.com/Saffsanity/sill) as a reference for product capabilities. Glass uses its own Swift code, protocol, tests, visual identity and behavior. No Sill code, assets, tests, documentation or packages are included. Preserve the original [research](Research/README.md) and [HTML reference](index.html). The project stays independent of Studio Mac and requires no hosted service, subscription or analytics.
