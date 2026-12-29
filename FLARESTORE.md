# Glass 0.10.0 (12) for FlareStore testing

Add the [Glass Testing source](https://raw.githubusercontent.com/aloosely/Glass/flarestore-testing/source.json) to FlareStore on an iPad running iPadOS 26 or later. Choose **Glass** and check that the version is **0.10.0**.

```text
https://raw.githubusercontent.com/aloosely/Glass/flarestore-testing/source.json
```

FlareStore signs the iPad app at install time. The beta uses the same bundle identifier as the stable app and may replace your current installation. The [stable source](https://raw.githubusercontent.com/aloosely/Glass/main/source.json) stays on the regular release channel.

## Connect a Mac

1. On macOS 26 or later, open the [matching source](https://github.com/aloosely/Glass/tree/v0.10.0-test.12) in Xcode. Select **Glass Host** and **My Mac**, choose your usual signing team and run it. Quit any earlier copy first.
2. Open Glass Host in the menu bar and allow screen recording. On a first connection choose **Pair iPad**. Select the Mac in Glass, check that the Mac IDs match, then scan the QR code. To type the code instead, choose **Show code** on the Mac. The code expires after two minutes.
3. Start with the desktop in view-only mode. To test window switching and tiling, open **Access**, enable **Allow remote control** and grant Accessibility. Enable **Allow window selection** only if you want the iPad to see window titles and covered windows. Window previews have a separate permission.

## Try switching

* Open three resizable windows in the same Mac Space. Drag a sidebar window toward the desktop. Check the selected window, cancel and repeat. Choose a second window, swap sides and tap **Tile windows**.
* Select the third window and tap **Switch back**. Check that both windows return together. Switch focus within the pair, then try another round trip. Removing the pair in **Session settings → Apps & windows** should leave both windows open.
* Set **Input & gestures → Three-finger swipes** to **Glass windows**. Swipe sideways to preview a destination and lift to select. Pull back before lifting to cancel. Try a slow swipe and a short flick. Swipe up for overview or down to start a pair when available. Repeat with Reduce Motion enabled.
* Check **Stop sharing** on the Mac while the Access page is open. To revoke trust, use **Forget** on each device.

[All nine UI tests passed](https://github.com/aloosely/Glass/actions/runs/52461885605) on an 11-inch iPad Pro simulator. All 106 shared tests passed. The switching tests use sample windows. Real Mac window placement, camera pairing, three-finger recognition and animation smoothness on hardware still need a device session.
