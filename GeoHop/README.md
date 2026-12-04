# GeoHop

GeoHop sets your iPhone's GPS location to any spot you choose. You can pick the spot by
tapping a map, searching for a place, or typing coordinates. Every app on the phone then sees
that spot. One button takes you back to your real location.

It runs entirely on the iPhone, with no jailbreak and no computer after setup. It uses the
same "simulate location" feature that Apple's developer tools use. It reaches that feature
through LocalDevVPN, the VPN app you already use with SideStore.

Requirements: **iOS 27 or later** (written for iOS 27.2), SideStore, LocalDevVPN, and Wi-Fi.

---

## Part 1: Get the app built (on your Windows PC, about 20 minutes, one time)

You don't need a Mac. GitHub builds the app for free on one of its Macs in the cloud.

1. **Make a GitHub account** at <https://github.com/signup> if you don't have one (it's free).
2. **Make a new repository** (a project folder on GitHub):
   - Go to <https://github.com/new>.
   - Repository name: `GeoHop`.
   - Choose **Public**. Public projects get free Mac build time; private ones only get a little.
     Nothing personal goes into this project.
   - Click **Create repository**.
3. **Upload the files:**
   - On the new repository page, click the link **"uploading an existing file"**.
   - Open the `GeoHop` folder on your PC in File Explorer. Select **everything inside it**
     (press Ctrl+A), including the `.github` folder, and drag it all onto the GitHub page.
   - Wait for the uploads to finish, then click **Commit changes** at the bottom.
4. **Check that the build started:**
   - Click the **Actions** tab at the top of your repository.
   - You should see **"Build GeoHop"** running (yellow dot). The first build takes
     about 15 to 25 minutes. Later builds are faster.
   - If you don't see it, the `.github` folder probably didn't upload. Go to
     **Add file → Create new file**, name it `.github/workflows/build.yml`, paste in the
     contents of that file from your PC, and click **Commit changes**.
   - A **green check** means it worked. A **red X** means it failed. Click the failed run,
     copy the red error text, and send it to me.

## Part 2: Install it on your iPhone with SideStore

1. On your **iPhone**, open Safari and go to your repository:
   `https://github.com/YOUR-USERNAME/GeoHop/releases`
2. Under the newest **GeoHop build**, tap **GeoHop.ipa** to download it.
3. Turn on **LocalDevVPN** (connect it), like you do when you refresh apps.
4. Open **SideStore**, go to **My Apps**, tap **+** at the top, then pick **GeoHop.ipa**
   from Downloads. SideStore signs it with your Apple ID and installs it.
   - A free Apple ID allows 3 sideloaded apps at once (SideStore itself counts as one).
     If you're at the limit, SideStore will ask you to remove one.
   - Like your other SideStore apps, GeoHop needs a refresh in SideStore every 7 days.

## Part 3: Set up GeoHop (one time, on the iPhone)

1. **Turn on Developer Mode**: Settings → Privacy & Security → **Developer Mode** → On. The
   iPhone restarts. After it restarts, tap **Turn On** when asked.
2. **Connect to Wi-Fi.** Any Wi-Fi works, even one without internet.
3. **Turn on LocalDevVPN.**
4. Open **GeoHop**. The Setup screen opens. Tap **Start pairing**.
   - Tap **Allow** if iOS asks about finding devices on your local network, notifications,
     or location.
5. Leave GeoHop in the background and open **Settings → Privacy & Security → Developer Mode**.
   Tap **Pair with GeoHop-XXXX**.
6. GeoHop shows a **6-digit code**, on its screen and as a notification. Type it into Settings.
7. GeoHop now says **"Paired"**. Setup is done.

Pairing is saved. You only redo it if you change your iPhone passcode or reset the phone.

## Everyday use

1. Make sure **Wi-Fi is on** and **LocalDevVPN is connected**.
2. Open GeoHop and choose a spot. You can tap the map, search for a place, or tap the **#** button
   to type coordinates like `48.85837, 2.29448`.
3. Tap **Set Location**. A red pin marks where your iPhone now thinks it is. Open Apple Maps
   to check.
4. To go back, open GeoHop and tap **Back to Real Location**.

Tips:
- Keep GeoHop open in the background (don't swipe it away) while you use a fake location.
  It plays silent audio and uses location in the background so iOS keeps it running. You
  may see a blue location indicator at the top of the screen; that's expected.
- If you restart the iPhone, the fake location is removed automatically.
- If something stops working, tap **Back to Real Location**, then set the spot again.

## Troubleshooting

| Message | What to do |
|---|---|
| "Could not reach the phone's developer service" | Turn LocalDevVPN on, make sure Wi-Fi is connected, and check that Developer Mode is on. |
| Pairing waits forever / "Pair with GeoHop" doesn't show in Settings | Make sure Wi-Fi is on. In Settings → Privacy & Security → Local Network, turn GeoHop on. Cancel and start pairing again. |
| "Pairing file could not be read" | Open Setup (gear button) → Pair again. |
| "Location service is not available" | Check that Developer Mode is on, restart the iPhone, and try again. |

## How it works (for the curious)

- GeoHop uses the open-source [idevice](https://github.com/jkcoxson/idevice) library (MIT
  licence) to talk to iOS's developer services.
- **Pairing:** on iOS 27 an iPhone can pair with a "computer" over the network. GeoHop
  pretends to be that computer by advertising itself on Bonjour. You accept it in Developer
  Mode settings, and GeoHop saves the resulting pairing record.
- **Setting the location:** LocalDevVPN routes `10.7.0.1` back to the phone itself. GeoHop
  opens the encrypted developer tunnel (Remote Pairing → RSD) through it, then asks the
  instruments "LocationSimulation" service to simulate a coordinate. "Back to Real Location"
  tells the service to stop simulating.
- **Building:** `.github/workflows/build.yml` builds idevice for iPhone with Rust, generates the
  Xcode project from `project.yml` with XcodeGen, builds GeoHop without signing, and packs
  `GeoHop.ipa`. SideStore does the signing.

## Credits and licences

- GeoHop: MIT licence (see `LICENSE`).
- [idevice](https://github.com/jkcoxson/idevice) by Jackson Coxson and contributors: MIT licence.
  It is downloaded and compiled during the build. See `THIRD_PARTY_NOTICES.md`.
- GeoHop is not affiliated with Apple, SideStore, LocalDevVPN or any other location app.

Use it responsibly. Some apps and games forbid faking your location in their terms of service.
