# Install Glass from the private repository

Use [the latest release](https://github.com/aloosely/Glass/releases/latest) while signed in to GitHub. The two iPad options use the same unsigned arm64 app. Both require [AltStore Classic and AltServer](https://faq.altstore.io/altstore-classic/altserver) to sign and install it. Keep your Apple credentials in Apple's or AltStore's own setup flow. Use iPadOS 26 or later.

## Download on the iPad

1. Download **Glass.ipa** from the release in Safari and save it to Files.
2. In AltStore Classic open **My Apps**, tap **+**, and choose Glass.ipa. Keep AltServer available for signing and refresh.
3. Open Glass. Allow Local Network. Camera access is optional for QR pairing.

## Add a private local source

1. On the Mac download **Glass-Source.zip**, unzip it and open **Start Glass Source.command** from the extracted folder. You can also run `bash "Start Glass Source.command"` in that folder using Terminal. The launcher uses Python 3.9 or newer. Apple's developer tools include Python.
2. Use a trusted home network. Put the iPad on the same network as the Mac and allow local networking if prompted. Copy the printed URL into **Browse → Sources → +** in AltStore Classic and add Glass Personal. Select Glass to install.
3. Stop the command with Control-C after installation. It also expires after 30 minutes. Launch the latest extracted kit again to check for updates. If the Mac changes IP addresses, add the new URL.

The launcher serves only three resources on a private address using HTTP. Anyone who can reach that address and obtain the link can fetch those files while it runs. Avoid shared networks. Never expose the port to the internet. Use the signed-in GitHub download if local HTTP, the firewall or network isolation prevents adding the source. Never put a GitHub token into a source URL. No server is needed to use Glass after installation except for the normal AltStore refresh process.

## Mac host and pairing

The host is already installed on the development Mac. On a second Mac, install Xcode with the macOS 26 or newer SDK and clone this private repository. Use the matching release tag. Follow [the Mac setup](README.md#run-the-native-apps) with your own signing team, or open Glass.xcodeproj in Xcode, choose the Glass Host scheme, select your team and run on My Mac. Keep the signing identity stable across updates.

In the Mac menu bar, open Glass Host, grant Screen Recording and choose **Pair iPad**. On the iPad, choose that Mac and scan or enter its pairing code. Begin in view-only mode. Enable remote control and Accessibility only when ready. Hold two fingers on the streamed desktop for session controls. Forget the pairing at both ends to revoke it.

## Rebuild without a chat session

Run `swift test` and `Scripts/package` on the development Mac. Inspect `.build/ReleaseKit` for the IPA, the zipped source kit and SHA256SUMS. Run `python3 Scripts/altstore.py --check` to exercise the [AltStore Classic source](https://faq.altstore.io/developers/make-a-source) locally. Run `python3 Scripts/altstore.py` to offer that build to your iPad. To create a newer version, bump MARKETING_VERSION and CURRENT_PROJECT_VERSION in project.yml, regenerate with `Scripts/glass generate` and rerun the build. The launcher in a source checkout reuses the last packaged build until you rebuild.

The device build has not been signed or installed on the physical iPad here. Simulator builds cannot be installed via AltStore. The Mac app requires separate signing and permissions. See [test results](TESTING.md) and [remaining work](SCOPE.md).
