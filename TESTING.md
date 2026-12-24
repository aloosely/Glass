# Glass test ledger

## Development environment

The local MacBook Air runs macOS 27.3 on Apple silicon. Xcode 27.0 has macOS 27.0 and iOS 27.0 SDKs. CoreDevice reported the paired physical 11-inch iPad Pro M5 running **iPadOS 27.2**, Developer Mode enabled. The simulator is a separate 11-inch M5 configuration with a 27.0 runtime.

## Repeatable checks

Run from the repository root. The signed setup commands are in [README.md](README.md).

| Command | Scope |
| --- | --- |
| `swift test` | Shared packet framing, geometry, input guard, keyboard mapping, quality, matching and mismatched TLS loopback, hardware H.264 and HEVC encode and decode over loopback. Requires a Mac with the requested video hardware. |
| `Scripts/glass check` | Package tests and builds of the unsigned host and simulator client. |
| `Scripts/glass window-test` | Mac-only ScreenCaptureKit test using a changing window owned by the test process. Builds the unsigned host and checks decoded colors in memory. |
| `Scripts/glass test` | XCUITest of the chooser, connection menu and discovery refresh. Run disconnected. |
| `Scripts/glass sim` | Build, install and launch on the selected simulator. |
| `xcodebuild -project Glass.xcodeproj -scheme Glass -destination 'generic/platform=iOS' -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build` | Device SDK compilation without installation. |
| `xcrun swift Scripts/Icons.swift` | Regenerate the checked-in AppIcon catalogs with AppKit. |

## Observations

* The existing HTML reference was opened in a browser. Switching hosts, Focus, enlarged controls, tiling, the quick menu, keyboard layouts and annotation were exercised as demonstrations.
* Built and installed a development-signed Mac host under the current user’s Applications directory. Both permissions were granted by the user. The iPad simulator build launched to the discovery screen. The device SDK build compiled unsigned. Automatic device provisioning failed with no Xcode account or matching profile. The user chose simulator-only work. No app was installed on the physical iPad.
* All 17 shared XCTest cases passed on the M4. The first TLS 1.3 pre-shared-key attempt failed to establish a channel. The pinned TLS 1.2 PSK suite then passed matching-key exchange and rejected a wrong key. An additional 2 MiB plus 137 byte binary payload arrived intact ahead of a following control message over loopback. A separate burst of 32 video packets and 32 interleaved heartbeats arrived in order on the main thread across several read-ahead windows.
* The H.264 and HEVC integration tests generate a flat 640 × 480 image. A separate H.264 case generates alternating bands at 2420 × 1566 in the same video-range NV12 format as capture. All three verified dimensions and pixel values after encrypted TCP delivery and decoding on the Mac. These tests use synthetic data and do not measure latency.
* The simulator chooser was visually checked. The XCUITest bundle compiled, but two attempts stalled before the first case started and were interrupted. The automated UI result is inconclusive. The regular client was reinstalled after the trial. The dedicated Glass 11 simulator was shut down to relieve high system load.

## Initial live mirror trial

The user approved a temporary view-only simulator pairing. Isolated test copies used the normal Bonjour, TLS, ScreenCaptureKit, VideoToolbox and renderer implementations. A local temporary handoff supplied the Mac token in place of camera scanning. Instrumentation disabled input, recorded stage names and counters, and removed the test trust records. No desktop image or video was saved. The normal host retained no simulator pairing.

* The simulator discovered the local Mac, authenticated, entered the stream and reported a 2420 × 1566 stream header. The Mac reported three real encoded desktop frames, the unacknowledged queue limit.
* **The initial live mirror test did not pass.** The simulator did not confirm a decoded image or a GPU completion before the Mac timed out. Initial UI construction took long enough to interrupt heartbeat processing. Deferring the UIKit surface until the first decoded image and expanding the initial watchdog to 25 seconds did not establish a successful live session. The last run reached the stream header and later reported reconnecting. The exact cause of the stall is unresolved.
* The simulator also experienced long install, startup and test runner delays. The Mac loopback result isolates the shared packet and Mac codec path. It cannot validate the iPad decoder, simulator performance or physical Wi-Fi behavior. Subsequent trials used system uptime for both processes on the same Mac and kept input disabled.
* Test builds confirmed the Mac and simulator removed temporary trust. The manual pairing and QR UI, remembered reconnect, input forwarding and physical response remain unverified.

## First-frame investigation

After moving framing off the UI thread, an instrumented session received all three initial H.264 packets, including a 190,974-byte first access unit. The first decode callback arrived 1.07 seconds after submission. The renderer started initializing about 0.34 seconds later. No draw occurred before the 25-second startup watchdog closed the connection. The trace does not identify a specific framework call inside UI construction. This run established that decoding could succeed while presentation still stalled. The earlier failed run did not isolate a single root cause.

The simulator now composites the decoded BGRA surface with Core Animation. The physical iPad path retains Metal. The test observes the presentation layer on a display link, checks for a visible window and compares samples in memory across successive images. It saves only timing and counters. A first acknowledgement from the client releases the Mac capture queue. A run needs to progress well beyond the three outstanding frames and show changing contents.

## Live view-only verification after the fix

**Two successful independent pairings** on the M4 Air with the dedicated 11-inch iPad simulator, using real ScreenCaptureKit content and H.264 over the authenticated local connection. No remote input was sent. No screenshots, decoded pixel data or video files were retained. The test copies used a temporary local handoff for the random pairing code and removed both trust records after each run. Camera scanning, manual entry and remembered connections were outside this test.

| Run | Observed result |
| --- | --- |
| Cold launch | The simulator first presented frame 3 at 2420 × 1566 and the host received its acknowledgement. At least 30 presentations occurred at this size. The stream automatically changed to 1920 × 1242 and presented at least another 530 images, with 529 changes between them. A further switch to 1440 × 932 reached decode before the test stopped. Presentation at that last size was not established. |
| Fresh pairing in the running client | The stream remained at 2420 × 1566. First presentation came 1.34 seconds after the stream header. The host received the acknowledgement for frame 3 about 12 ms later. The last reported presentation was number 610, at source frame 727, 22.30 seconds after the first. The client received through frame 736 and the host logged acknowledgements through at least frame 720. The test deliberately disconnected. |

The second run observed 609 transitions across 22.30 seconds, about **27.3 presented updates per second** over that interval. The observer compared a 59 × 31 grid of samples in memory on each presentation callback. All 610 buffers had spatial variation and all 609 successive comparisons changed. At the logged checkpoints the layer in the presentation tree held the submitted image, with nonzero opacity and a key window. Counts were logged at intervals, so they are lower bounds. The instrumentation used temporary build copies. No automatic pairing mechanism ships in the regular apps.

These are same-machine simulator observations under heavy system load. The simulator had long launch delays and some attempts expired before pairing. A presentation-tree check does not measure physical display scan-out. This run does not demonstrate 60 fps, hardware Metal behavior on iPad, a peer-to-peer wireless route, responsiveness to remote input or long-session stability.

To repeat a visual check, leave **Allow remote control** off, run the normal simulator app, choose **Pair iPad** on the Mac, enter the current code manually and watch a changing Mac window for at least 30 seconds. Confirm the picture continues to change, including after pausing and resuming movement. Disconnect and forget on both sides. The session menu reports decoding, which can exceed the number of displayed updates.

## Interaction and window feature pass

The live desktop results above predate this pass. All **27 shared tests** passed on the M4. The ten additional cases cover relative motion and edge following, held keys and shortcut exclusion, command lifetime and transport, window selection and sizing, packet limits and recovery after interrupted video. The Mac window probe decoded eight frames and observed both test colors. It exercised only its own panel.

The development-signed host, simulator app with its UI test bundle and unsigned iPad device build compiled. The regular Mac and simulator apps were updated and the installed binaries checked against the builds. The host was relaunched and the dedicated simulator shut down. No new pairing, desktop images or remote input were used. The new features have yet to pass the following paired checks.

1. Start view-only. Verify a changing desktop, pause on a static image and resume changes. Interrupt initial video while heartbeats continue and confirm a fresh frame arrives. Confirm an idle stream stays connected.
2. Allow window selection on the Mac for a disposable window. Find it by title, cover it, resize it and verify the iPad view. Confirm remote input is blocked. Test **Return to desktop** explicitly, then separately close the window, revoke permission and interrupt the link. Check that none of the interruptions automatically exposes the desktop.
3. In an authorized control session, test a harmless menu command in a disposable document. Check disabled items, nested menus, search, stale choices and changes to the frontmost window. Switch between direct touch and trackpad, reach all edges while zoomed and verify finger scrolling in both directions.
4. Repeat arrows and deletion. Release, disconnect and change the modifier mapping while keys are down. Confirm releases stop repeats and shortcuts fire once. Forget temporary test pairings on both devices.

## 0.2 preview and subsequent source work

* **39 shared tests passed** on the M4. Tests include control preferences, app selection expiry, interface restrictions, video profiles, render counting, clipboard bounds and file exchange. A generated 524,301-byte payload crossed the authenticated loopback link after approval and matched the original. No real clipboard or personal files were used.
* The development-signed Mac host, simulator test target, unsigned device target and Release IPA compiled. The 0.2.0 Mac app was installed and launched. The local release kit passed its loopback source, icon and IPA checks. The initial 0.1.0 GitHub release also passed checksum and feed verification after downloading it again.
* **Scripts/loopback-test passed** with six alternating decoded color samples per stage. Run it after building the Debug Mac host. The only source was a panel owned by the probe. The four streams exercised the initial display description, window choice, a lower-power profile and explicit return. This exercises real capture, encoding, transport and decoding through a test host and receiver. It does not validate desktop pixels, iPad presentation or live input.
* The isolated simulator probe installed but its launch stalled before a connection. The test app was removed. The normal simulator update was stopped when it also stalled. The simulator was shut down with the previous client still present. No simulator trust was added. No new physical installation was attempted.
* After the build pause, pointer speed, drag timing, keyboard behavior, Pencil style editing, refit, discovery, markup continuity and file-aware quality changes received source review only. The next preview included those changes and ran the two additional cases. No physical speed or latency result follows from the loopback tests.

## 0.3.0 preview

* The Mac host, iPad simulator target and unsigned arm64 device release compiled. The signed host is installed. The local AltStore kit passed its feed, IPA, icon and access checks.
* All 47 Swift tests passed. They include an unposted tablet event, Pencil axes, silent stereo packet bounds, unambiguous USB selection, display eligibility and one synthetic 2420 × 1668 HEVC frame at the 120 fps encoder setting. This last check only establishes that the configuration worked for one frame.
* After Debug builds, run `Scripts/loopback-test` on Mac. The four streams each delivered six alternating decoded color samples from the probe’s own panel. The test exercised initial streaming, window selection, power saving and desktop return with no input. It did not capture a personal desktop.
* `Scripts/cable-test` passed with a local socket standing in for the Mac USB service. A short-lived response exposed a read race. Buffering the header and body together fixed it. The fixture relayed 1 MiB plus 17 bytes over TLS and received a return acknowledgement. Test a real paired iPad and cable separately.
* The dedicated iPad simulator reached boot readiness, but `simctl install` of the isolated client timed out at 90 seconds. The simulator was shut down. A standalone diagnostic also stalled during runtime loading. No new presentation result or device pairing was recorded. The earlier successful live desktop runs belong to the earlier client.
* No Mac desktop input, user clipboard, real audio, physical USB device or virtual screen was exercised. Confirm each opt-in feature separately on the intended hardware. For window buttons check occlusion, focus changes and duplicate window titles. For audio check that disconnect, window mode and either peer turning audio off stop playback. For the extended desktop verify removal and restoration after sleep.

## 0.4.0 responsiveness preview

* 53 Swift tests passed on the M4. A synthetic video-range red patch was encoded and decoded with H.264 and HEVC. Both retained the 709 matrix and all three native YCbCr samples within four code values. No colorimeter or physical OLED comparison was made.
* The Mac probe used its own changing panel for three HEVC streams and an H.264 return stream. Six alternating decoded colors were confirmed in each. The mock USB socket and TLS transfer also passed. The simulator target compiled. This run did not boot the simulator or pair with a desktop.
* Tests cover finger motion thresholds, scrolling at 60 and 120 Hz, zoom behavior, IME commit decisions, field key packet transport, bitrate changes without resizing, log rotation and metric serialization. The report reader was checked with synthetic current and previous sessions and an incomplete line.
* For a hardware check, use a disposable document. Tap a text field and type, delete, press Return and dismiss the keyboard. Try Scribble separately. Tap small controls, stop a scroll with a touch, zoom and pan, then open the sliders button. Check the [session report](IMPLEMENTATION.md#session-diagnostics) after disconnect. Changes in measured responsiveness are unconfirmed until a real session is available.

## 0.4.1 settings patch

iPadOS watchdog reports from 0.3.0 and 0.4.0 showed main-thread layout in UIKit. The 0.4.0 stack included a scroll gesture, sheet offset changes, a status-bar update and safe-area computation. That stack identifies what was executing at termination. It does not establish that every freeze has the same cause.

The session panel no longer uses a resizable sheet, navigation controller or system search bar. Only the metrics footer refreshes once per second. The iPad menu is closed on a stream reset. Input into the underlying desktop is disabled while the panel is visible.

The simulator-only test `testRepeatedSessionPanelScrolling` opens, scrolls and closes settings five times without a network connection. The test source was type-checked. Execution and physical confirmation are pending. On the iPad, repeat the scroll test, open and return from the window list and app switcher, rotate with the panel open and check that tapping outside closes the panel without clicking the Mac. Keep the 0.4.0 host running.

## Performance

The [original M4 probe](Research/README.md#local-encoder-experiment) measured synthetic submission-to-encoder-callback times. At 2420 × 1566 H.264 median was 8.39 ms and p95 was 8.85 ms. HEVC median was 9.01 ms and p95 was 9.40 ms. These exclude capture, input, radio transport, decoding, compositing and scan-out. Reproduction commands and the 1920-pixel comparison remain in the study. No M3 or iPad performance is inferred.

The session menu reports decoded access units per second. An idle desktop may deliver very few frames. A ProMotion display update, repeated frame, encoder callback, GPU completion and unique source change are different measurements. No end-to-end latency, sustained 60 fps or unique 120 fps result has been established.

## Physical acceptance sequence

1. Test each Air on an awake unlocked account. Deny permissions individually. Confirm view-only with Accessibility denied, no stream with capture denied, and no input before the first image. Reject a wrong code, let one expire, pair once, reconnect and revoke. Test Mac stop and relaunch. Check no frame or input reaches an untrusted device.
2. Compare same-room LAN, couch LAN, and both Wi-Fi radios enabled with neither peer on a shared network. Observe actual network interfaces and traffic, discovery and reconnect time. Leave the path unclassified when evidence is insufficient. Repeat with peer-to-peer disabled.
3. Check Fit margins, the four corners, menu bar and Dock in landscape and portrait. Repeat zoom around a known anchor, pan and Focus on a second display with nonzero origin. Select an external display and unplug it mid-drag. Change resolution while a modifier is held.
4. Use a disposable local document. Exercise tap, double tap, drag, hold, scrolling, Pencil hover, squeeze, primary and secondary pointer clicks, wheel and trackpad momentum. Start with a Bluetooth keyboard case and separate mouse, then test Magic Keyboard. Verify navigation, function keys, modifier swaps, hot unplug and reserved shortcuts.
5. Check a supported text field, custom canvas and secure field. Verify accents, composed emoji and IME commits, native floating and docked keyboards, field changes before Insert and Pencil Scribble. Never enter real secrets. Verify no insertion into the wrong field. Mark up a snapshot and check export, alignment, pressure, tilt and roll separately.
6. Switch hosts twenty times, including during drag, text composition and held modifiers. Require zero misdirected events and stuck buttons. Test lock, sleep, network loss, app background, foreground and immediate stop.
7. Record at least thirty physical contact-to-remote-change trials per setup with an external high-speed camera. Exclude local hover and ink. Report median and nearest-rank p95 alongside Sidecar under matching conditions. Repeat both codecs. Run thirty minutes on each Air with Instruments for memory, CPU/GPU, power, dropped frames and thermal state. A 120 Hz experiment requires a separate source with unique frame numbers visible through capture and presentation.

## 0.5.0 responsiveness preview

- All 60 Swift tests passed. The deterministic credit test submitted 600 frames over ten simulated seconds at 60 Hz with 90 ms replies and a socket ready before the next capture. Separate cases blocked local writes, stopped replies, exceeded the byte threshold and checked recovery. This measures sender admission only.
- The encrypted loopback test checked a 750,000-byte synthetic frame, tap and receipt with the media connection both accepted and deliberately ignored. The single-connection timeout path preserved stream ordering.
- The hardware codec tests checked H.264 and HEVC parameter sets for P3 D65 and 709 primaries, sRGB transfer and a 709 matrix. A synthetic red patch retained the expected video-range values after decoding.
- The signed Mac host built. The iPad simulator target passed a compiler check without booting a simulator. The split-connection Mac probe decoded six alternating samples in each of four streams from its own test panel, including P3 capture, a profile change and H.264 return. The USB fixture passed TLS and a 1 MiB + 17 byte transfer using a stand-in service.
- The device still needs a live trial. Run Adaptive first. Try a window drag, slow scrolling, a pinch, small buttons, typing with backspace and Return, and repeated settings opens. Compare Sharp text using the same document. For an interactive comparison use the same tasks and link type with Sidecar.
- Run `Scripts/report` after disconnect. Compare replaced captures per second of comparable motion, host and iPad stalls, socket writes, input receipts and receive-to-visible timings. Input-to-next-frame is a proxy. It can miss a static screen or count an unrelated change. ACK time includes return traffic and cannot measure display latency by itself.

The 0.5.0 build 6 device package passed the local AltStore source check, including IPA structure, icon and access restrictions. The IPA is unsigned until installed through AltStore.

## 0.5.1 diagnostic update

All 63 Swift tests passed. The new cases cover pressure classification, microsecond precision, capped intervals, diagnostic packet round trips, missing responses and separate applied, fence and next-frame timings. The signed Mac host built, the simulator target passed type-checking, and the four-stream loopback and USB protocol checks passed. The iPad device IPA passed source validation. A synthetic report fixture distinguished an 11 ms first reply, 84 ms capture confirmation and 153 ms next presentation. These are test inputs. Validation on the physical iPad is still pending.

## 0.6.0 responsiveness preview

The 69 Swift tests passed, including a burst of 5,000 updates behind two occupied GPU slots with a single scheduled follow-up, input ordering, write feedback, age-limited admission, cumulative acknowledgements and compatibility with the Sharp text profile. The Mac host built with signing. The iPad simulator sources passed type-checking. The device IPA passed local source validation. The four-stream Mac loopback and USB service fixture passed.

The Metal probe rendered an in-memory NV12 color chart on the Mac. It checked letterboxing and video-range black, white, red and blue at all four sharpening strengths. This exercises the actual shader and texture handling. The iPad display, thermal behavior and scheduling under a real stream still need a hardware trial.

The synthetic HEVC trial measured submission to callback including the encoded byte copy. After warmup, 1920 × 1242 at 11 Mbps produced a 7.80 ms median and 8.80 ms p95. At 2420 × 1566 and 20 Mbps the median was 11.83 ms and the p95 was 12.09 ms. The content is a generated pattern. The trial excludes desktop capture, network delivery and display.

The same experiment sealed fragments in memory and deliberately withheld one. With a simulated six-frame wait until a fresh sync frame, 114 of 120 frames decoded at each resolution. The six-frame recovery interval was imposed by the test. This demonstrates the need for loss recovery before shipping a datagram path. Glass continues to use the existing encrypted reliable transport. No live datagram endpoint is enabled.

To repeat these checks after a Debug Mac host build, run the following commands from the checkout.

```sh
d=.build/Xcode/Build/Products/Debug
xcrun swiftc -swift-version 5 -parse-as-library Pad/VideoPass.swift Scripts/VideoPassProbe.swift -o .build/VideoPassProbe
.build/VideoPassProbe
xcrun swiftc -O -swift-version 5 -parse-as-library -I "$d" "$d/GlassCore.o" Research/DeliveryTrial.swift -o .build/DeliveryTrial
.build/DeliveryTrial
```

For live validation, select Responsive and compare the same scrolling, typing and window drag with Adaptive and Retina. Compare Wi-Fi with a wired path where available. Review actual presentation intervals, sustained motion, input replies, time to next eligible frame, merged frames, rate cuts, recovery steps and fallback counts. A comparison with Sidecar needs the same workload and a separate external measurement of physical input to display.

## 0.7.0 delivery and pacing

All 73 tests passed. The two-connection test verifies diagnostic return traffic and separate TCP samples as well as the single-connection fallback. Other coverage includes motion receipts, delayed acknowledgements, stale render suppression, discovery policy and bounded frame timing records. The four-stream window fixture, USB protocol fixture and Metal color chart passed on the Mac. The iPad device package passed the local AltStore check.

The 2420 × 1566 HEVC pacing probe submitted synthetic alternating images at a target of 60 Hz over two loopback TLS connections. It withheld decode acknowledgements for 100 and 430 ms. The run decoded 389 changing images over 420 timer ticks. Admission stopped on 31 ticks and peaked at four outstanding frames. Median submission through decode was 13.5 ms and p95 was 14.7 ms. This excludes desktop capture, physical Wi-Fi, actual input and iPad display time. The injected pauses were in acknowledgements only.

The separate in-memory fragment loss trial decoded 114 of 120 frames at both sizes. The fixture discards six dependent pictures while waiting for a simulated sync refresh. It does not measure a production datagram path.

Run after a Release host build with the local derived data directory.

```sh
d=.build/Xcode/Build/Products/Release
xcrun swiftc -O -swift-version 5 -parse-as-library -I "$d" "$d/GlassCore.o" Scripts/PacingProbe.swift -o .build/PacingProbe
.build/PacingProbe
```

On the iPad, start with Adaptive on the same Wi-Fi network. Repeat a steady scroll and a window drag, type in a disposable document, then disconnect. Repeat on USB if available. Use `Scripts/report --timeline` for matched gaps and TCP counters and `Scripts/report --compare-back 1` for the previous run. Compare equivalent activity, resolution and mode before drawing conclusions. End-to-end latency and Sidecar parity remain unverified.
