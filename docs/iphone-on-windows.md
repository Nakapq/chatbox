# Test Chatbox on an iPhone from Windows

Chatbox packages the SwiftUI sources in `ios/` with SwiftPM and `xtool`. The device bundle identifier is `dev.jack.chatbox.csc660`. If Apple reports that the ID belongs to another team, set `bundleID` in [`ios/xtool.yml`](../ios/xtool.yml) to one available to your team.

## Import the iOS SDK and sign in

On Windows, sign in to Apple Developer and download **Xcode 27.1** to Downloads. Open **Ubuntu 24.04** from the Start menu or run `wsl -d Ubuntu-24.04`. Run the following inside Ubuntu. [Apple Developer downloads](https://developer.apple.com/download/all/?q=Xcode%2027.1) · [xtool setup guide](https://xtool.sh/documentation/xtool/installation-linux/)

```bash
xtool sdk install /mnt/c/Users/Jack/Downloads/Xcode_27.1.xip
swift sdk list
cd /mnt/c/Users/Jack/Documents/Chatbox/ios
xtool dev build
xtool auth
```

`swift sdk list` should include `darwin`. `xtool dev build` checks whether the iPhone app compiles before account setup. Enter your signing credentials in the local `xtool auth` prompt. For a paid Apple Developer Program team, xtool supports an App Store Connect **Team API key** with the **App Manager** role. Its Apple Account option prompts for the account password and two-factor code. [Apple’s Team API key instructions](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api)

## Attach and install

1. Leave Ubuntu open. Connect the iPhone with a data cable, unlock it, and tap **Trust** if prompted. Enable **Developer Mode** under **Settings → Privacy & Security** when available. [Apple Developer Mode instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
2. In Windows PowerShell, use `usbipd list` to find the iPhone’s bus ID. Run `usbipd bind` once for that device in an **Administrator PowerShell**. Then attach it to Ubuntu. Replace `<BUSID>` with the value shown for your iPhone. [Microsoft USB passthrough guide](https://learn.microsoft.com/en-us/windows/wsl/connect-usb)

   ```powershell
   usbipd list
   usbipd bind --busid <BUSID>
   usbipd attach --wsl Ubuntu-24.04 --busid <BUSID>
   ```

3. In Ubuntu, confirm the phone appears, then build, sign, and install Chatbox. If the phone needs pairing, unlock it and run `idevicepair pair`, accepting the device prompt. [xtool device tutorial](https://xtool.sh/tutorials/xtool/first-app/)

   ```bash
   idevice_id -l
   cd /mnt/c/Users/Jack/Documents/Chatbox/ios
   xtool dev run --usb
   ```

4. Open **Chatbox** on the iPhone. Select **Try demo** to test the UI with sample data. When finished, release the USB connection from Windows with `usbipd detach --busid <BUSID>`.

## Connect to the Windows backend

Put the iPhone and PC on the same private network. In Windows PowerShell, use `ipconfig` to find the PC’s IPv4 address on that network. From the Chatbox folder, start the backend bound to that address. Replace `192.168.1.20` with the PC’s address.

```powershell
$env:CHATBOX_HOST = '192.168.1.20'
node backend/server.mjs
```

On the iPhone, visit `http://192.168.1.20:8080/health` in Safari and confirm it returns `{"status":"ok"}`. On the Chatbox sign-in screen, expand **Server address**, enter `http://192.168.1.20:8080`, and tap **Save address**. Allow local-network access if prompted, then create a test account and follow the [two-account walkthrough](../README.md#two-account-walkthrough). With one iPhone, switch between test accounts to verify each participant can read the same conversation history.

If Safari cannot reach `/health`, make sure the backend is running and that the network and Windows Firewall allow incoming connections to TCP 8080 on your private network. The local server uses HTTP, so use test credentials for the demo.
