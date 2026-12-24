# Glass feasibility study

**Recommendation — prototype an iPad remote for two Macs.** Start with direct touch, Pencil hover and a quick way to switch hosts. Compare it with Sidecar before committing to a custom video engine for everyday use. If mirroring one nearby Mac is the only goal, Sidecar already covers much of it.

## What your devices change

| Device | Evidence | Design choice |
| --- | --- | --- |
| [15-inch M4 Air](https://support.apple.com/en-us/122210), 16 GB | Native panel 2880 × 1864. The attached Mac reported macOS 27.3, a 1710 × 1107 desktop, 3420 × 2214 backing pixels and 60 Hz. | Start here. Capture the active desktop at 60 fps or less. Map touches to the actual Mac desktop coordinates, even when the resolution changes. |
| [13-inch M3 Air](https://support.apple.com/en-us/118551), 8 GB | Native panel 2560 × 1664. Hardware H.264 and HEVC encoding, as on the M4. No live measurements from this Mac. | Run the same host. Start at 1920 pixels wide with bounded buffers. Check memory pressure during real work before choosing a default. |
| [11-inch M5 iPad Pro](https://support.apple.com/en-us/125406), 12 GB | Xcode reported a paired iPad on iPadOS 27.2. Landscape panel 2420 × 1668, adaptive 10–120 Hz. Hardware H.264 and HEVC decoding. | Use the higher refresh rate for local Pencil feedback and zoom. The 60 Hz M4 desktop cannot supply 120 distinct refreshes per second. |
| [Apple Pencil Pro](https://support.apple.com/en-us/120123) | Hover, squeeze, double tap and barrel roll. | Hover moves the pointer. Press and drag selects. Offer a squeeze menu following the user's [Pencil preferences](https://developer.apple.com/documentation/applepencil/handling-squeezes-from-apple-pencil). |

Both Airs support Wi-Fi 6E and the iPad supports Wi-Fi 7. The first trial should use the same local network in the same room. Measure performance again from the couch. A device's Wi-Fi generation alone tells us little about latency under load.

### Full-screen fit

Fitting the entire M4 desktop to the landscape iPad gives roughly **2420 × 1566** visible pixels. The M3 gives **2420 × 1573** before rounding. That leaves about 51 or 48 pixels above and below. Leave the margins black. Filling by cropping would cut off around 6% of the desktop width in total, including important controls near the corners.

Make pinch zoom local and keep the point under the fingers fixed. A second gesture restores the entire desktop. Ignore taps outside the rendered image. Invert the exact image transform for input, account for the display origin, and cancel active drags when the host or display configuration changes. Check all four corners and the menu bar. For a comfortable reading mode, let the user enlarge just the active window locally without resizing the desktop on the Mac.

## What we'd replace

- **[Sidecar](https://support.apple.com/en-us/102597)** already supports mirroring, Apple Pencil and expanded finger input on version 27 of both systems. As a baseline, use Screen Mirroring on the Mac and turn off Show Sidebar and Show Touch Bar in Displays. Compare USB with wireless. Choosing which OS receives the system edge gestures requires 27.3 on both devices. The paired iPad reported 27.2. Ordinary touch does not require that update.
- **[Screens 5](https://help.edovia.com/en/screens-5/faq/s5-pricing)** lists $29.99/year in the US. Its [direct Pencil interaction](https://help.edovia.com/en-GB/screens-5/features/pencil-support) includes tap, drag, hover and configurable gestures. This is the closest paid comparison for local control.
- **[Astropad Studio](https://astropad.com/product/studio/)** lists $99.99/year. Custom pressure curves and smoothing set a higher bar for drawing. Treat pressure in third-party Mac apps as a separate compatibility project. A mouse drag alone does not provide a Mac app with stylus data.
- **[Duet](https://duetdisplay.com/ipad-drawing-tablet)** targets a drawing tablet and extra display. Leave extended displays to Sidecar initially. Our prototype only needs an existing display to mirror.

## Local encoder experiment

On the M4, the [standalone Swift probe](GlassProbe.swift) submitted a repeating, synthetic scrolling pattern to VideoToolbox at 60 Hz. It discarded 30 warm-up submissions per configuration, then timed 180. All 720 measured submissions returned samples. No desktop content was captured. No iPad app was installed.

| Frame | Codec | Median | 95th percentile |
| --- | --- | ---: | ---: |
| 1920 × 1242 | H.264 | 5.69 ms | 6.29 ms |
| 1920 × 1242 | HEVC | 6.16 ms | 6.86 ms |
| 2420 × 1566 | H.264 | 8.39 ms | 8.85 ms |
| 2420 × 1566 | HEVC | 9.01 ms | 9.40 ms |

These are times from frame submission to encoded callback. Each session requested [hardware-only encoding](https://developer.apple.com/documentation/videotoolbox/kvtvideoencoderspecification_requirehardwareacceleratedvideoencoder) and [low-latency rate control](https://developer.apple.com/videos/play/wwdc2021/10158/), with reordering off and a target of 20 Mbps. Session creation succeeded. A separate optional hardware status query returned unsupported property code `-12900`. A first exploratory run also found the optional speed-priority setting unsupported, so the measured configuration omits it.

At 60 Hz one frame period is 16.67 ms. The short synthetic run justifies trying full-width H.264 on the M4. It cannot establish sustained frame rate, detail under motion, expected bandwidth, battery drain or touch-to-screen delay. Input, app response, waiting for a new frame, capture, Wi-Fi, decoding and presentation still need testing.

Run from the repository root on each Mac with Xcode installed.

```sh
mkdir -p .build/glass
xcrun swiftc -O Research/GlassProbe.swift -o .build/glass/GlassProbe
.build/glass/GlassProbe m4
```

Use `m3` on the smaller Air. The argument only changes the source aspect ratio. It cannot simulate the other chip.

## First prototype and decision tests

1. **Connect and switch.** Pair each Mac explicitly. Use [Bonjour discovery](https://developer.apple.com/documentation/network/building-a-custom-peer-to-peer-protocol) and [authenticated local TLS](https://developer.apple.com/documentation/network/creating-an-identity-for-local-network-tls). Remember approved peers in Keychain. Keep one active input destination. On switching, release held keys and buttons on the old Mac, clear its picture and wait for a fresh frame from the new Mac before enabling input. Provide a visible session indicator and immediate stop control on the host.
2. **Mirror.** Implement display selection directly in the standalone Mac host. Use [SCStreamOutput](https://developer.apple.com/documentation/screencapturekit/scstreamoutput) for live frames, VideoToolbox on both ends and Metal on iPad. Limit pending frames before compression, keep input independent of video backlogs, and reduce dimensions before allowing delay to grow.
3. **Control.** Test [screen recording](https://support.apple.com/guide/mac-help/mchld6aa7d23/mac) and [Accessibility](https://support.apple.com/guide/mac-help/mh43185/mac) permissions separately. Start in view-only mode. Route taps, drags and scrolls through [Core Graphics](https://developer.apple.com/documentation/coregraphics/cgevent). A two-finger hold should expose the host switcher without depending on Pencil. A squeeze should offer the same controls when enabled. Test for conflicts with iPad gestures.
4. **Check the feel.** Compare Sidecar and Glass with the same Finder drag, small text selection, scrolling and Pencil tracing tasks. Film physical contact and the first changed Mac content on the iPad together at high frame rate. Compare 30 or more trials per setup. Report median and slowest 5% threshold separately from locally drawn feedback. Reject a configuration that feels fast only because it draws a local cursor.
5. **Check stability.** Switch hosts 20 times, including mid-drag. Require zero input on the wrong Mac and no stuck buttons. Test loss of network and host lock. Stop input immediately and discard stale packets. Run 30 minutes of normal work on each Air and inspect memory pressure, dropped frames, power and thermal behavior.
6. **Decide on drawing.** Start with local [PencilKit](https://developer.apple.com/documentation/pencilkit/) markup on a frozen frame, export to Photos or Files, and test actual pen pressure separately in a named Mac app before claiming tablet support.

Keep the first build local to the network, with the Macs awake and unlocked. Internet access, unattended login, a virtual second monitor and system-wide pen pressure are outside this experiment.

## Direct connections and high refresh

Use [Apple peer-to-peer Wi-Fi](https://developer.apple.com/documentation/technotes/tn3111-ios-wi-fi-api-overview) for nearby Macs. Opt in to [includePeerToPeer](https://developer.apple.com/documentation/network/nwparameters/includepeertopeer) on discovery, listener and connection parameters. Keep Bonjour service declarations and the local network usage string in both bundles as applicable. Use the same peer verification as LAN mode. Apple [describes route selection](https://developer.apple.com/forums/thread/751839) as system controlled. Never infer a direct link from the toggle alone. Compare the normal LAN with both devices disconnected from shared networks and their Wi-Fi radios still on. Test cold discovery, reconnect, throughput and p95 response. A cable-only Glass session is separate research. A wired Sidecar session gives us a reference measurement.

A [capture frame interval](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/minimumframeinterval) throttles the source. Requesting 1/120 cannot create new desktop updates on the measured 60 Hz mirror. Render the latest decoded screen as a texture. Redraw the Pencil indicator, local strokes and pinch transform independently using [adaptive display timing](https://developer.apple.com/documentation/quartzcore/cadisplaylink/preferredframeraterange). Keep speculative ink separate from confirmed Mac changes. Check for double cursors and snap-back. For true 120 fps research, first confirm a source running at 120 Hz independent of the built-in panel, count unique source updates during motion, then verify sustained encode, network, decode and presentation throughput. Measure frame spacing and motion-to-photon delay separately. A 120 Hz frame period is 8.33 ms. Pipeline stages can overlap.

The [M4 Air external display specification](https://support.apple.com/en-us/122212) includes one 5K 120 Hz external display. That gives us a possible independent test source. The 60 Hz built-in display can stay on. A reported refresh rate alone is insufficient evidence for a virtual display, as [BetterDisplay's developer discussion](https://github.com/waydabber/BetterDisplay/discussions/4280) illustrates. Use frame IDs from a moving test scene and compare counts at capture and presentation.

## Adaptive controls and text entry

Glass targets the M3 and M4 Airs. Use the [PROLED XDR MacBook Pro gestures](https://support.apple.com/guide/macbook-pro-proled-xdr/use-touch-gestures-wv2xzgrweunx/mac) as the interaction reference. Touch simulation in a remote client does not establish that macOS on an Air will present the same controls. Implement the adaptations on iPad.

- **Finger.** A tap near the traffic lights opens larger, labeled controls. Consume the first tap locally. Only the second tap invokes an action on the verified window. Give menus more spacing and keep them within reach. Drag a title bar, flick to tile, hold for secondary click, or scroll content with one finger. Distinguish hold-to-drag from scrolling. Don't steal system edge gestures.
- **Pencil.** Track [Pencil hover](https://developer.apple.com/documentation/uikit/adopting-hover-support-for-apple-pencil) separately from pointer hover. Show the hit point for precise targeting and a brush preview for local markup. Hover alone must never click or open the keyboard. Honor [squeeze preferences](https://developer.apple.com/documentation/applepencil/handling-squeezes-from-apple-pencil) and the double-tap preference, including Off. Provide a touch alternative for every action.
- **Trackpad or mouse.** Keep compact controls for precise pointers. Hover the green button to reveal tiling. Relay movement, drag, selection and secondary click with the correct button transitions. Use [UIKit pointer interactions](https://developer.apple.com/documentation/uikit/pointer-interactions) and distinguish [continuous and discrete scrolling](https://developer.apple.com/documentation/uikit/uiscrolltypemask). Avoid simultaneous local and streamed cursor images. Changing the pointer source must never leave a drag held down.
- **Host metadata.** Explore sending just the relevant focused window ID, display transform generation, role, action availability and control bounds via the authorized Mac Accessibility session. Recheck window identity and focus on action. When metadata is missing, use local magnification and precise clicks. Never infer a destructive action from red pixels or stale bounds.

### Keyboard support policy

The first acceptance device should be a standard iPadOS-compatible Bluetooth keyboard case with a trackpad. Test a standalone keyboard paired with a separate Bluetooth mouse or trackpad too. Use the same input paths for Magic Keyboard and other Smart Connector accessories. Do not gate features on vendor identity. Some accessories expose only a mouse, wheel events or a subset of gestures. Preserve usable click, scroll and modifier fallbacks. Verify [Bluetooth pointer behavior](https://support.apple.com/en-us/105004), [Magic Keyboard gestures](https://support.apple.com/guide/ipad/ipad66ce6358/ipados) and [reserved shortcuts](https://support.apple.com/en-us/102393) on hardware.

1. Send hardware key transitions for available navigation, shortcuts and modifier combinations. Use standard text input for composed characters, accents, emoji and IMEs. Give each input one path so text cannot be entered twice. Allow remapping Alt/Option, Windows/Command and Control on PC layouts. Provide an optional strip for Esc, Tab, Command, Option, Control, Shift and arrows. Leave Globe, OS commands and intercepted trackpad gestures with iPadOS. Include a dedicated Mac action in the quick menu when a useful shortcut is unavailable.
2. With a case attached, keep the Mac visible and use typing or trackpad selection directly. Allow software input on request. Use keyboard and pointer capabilities independently. On disconnect, focus loss, host change or interruption, release old buttons and modifiers, invalidate outstanding composition and require a fresh target. Never forward local Glass shortcuts from a text editor.
3. Without a case, a confirmed editable target can open a nearby native text field. Keep a manual Type action when focus metadata is missing, such as a custom canvas. Avoid covering the insertion point. Use [UIKeyboardLayoutGuide](https://developer.apple.com/videos/play/wwdc2023/10281/) with undocked tracking to reposition only when the keyboard intersects the caret. Support portrait, landscape and window resizing. Let the user control [floating versus full-width](https://support.apple.com/guide/ipad/ipad02663f08/ipados) with iPadOS. Full width means the standard bottom keyboard. No forced half-height or split keyboard.
4. Use a standard UITextView or UITextField for [Scribble](https://developer.apple.com/videos/play/wwdc2020/10106/). For verified remote field bounds, explore UIIndirectScribbleInteraction to start writing near the mirrored caret. Commit converted text only after composition is complete and focus still matches. Keep drawing separate from text. For secure fields, disable mirroring of field values, drafts, logging, prediction and handwriting. Use direct secure input only where verified. Never copy text through the shared clipboard as a fallback.

### What the HTML demonstrates

Tap the traffic lights with a finger or press W. Tap Window in the simulated Mac menu bar, then compare it with a pointer click. Type opens a local Notes example. System, Scribble and External use a standard browser text field. Floating and Full width are interactive diagrams, independent of system keyboard configuration. M simulates a quick menu only outside text entry. Done retains sample text per host in memory until reload. The native design should accept input at the original field without switching applications. Physical Pencil hover, gesture delivery, Scribble conversion, case hot-plugging and Mac text forwarding still require device tests.
