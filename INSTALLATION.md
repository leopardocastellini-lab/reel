# Installing Reel from Windows

You need the iPad, a USB cable, your Windows PC and an Apple ID. No Mac, no paid developer account.

> **December 2026: signing in often fails at the moment.** Since about 22 December, Apple rejects many sign-ins from AltStore, SideStore and iloader alike. AltServer shows *Invalid anisette data*, iloader shows *-29004*. It is not your Apple ID or your PC. Until this is fixed, use [iloader](#if-altserver-says-invalid-anisette-data) and skip section 1.

## 1. Install AltStore on the iPad (once)

AltStore installs Reel. Its companion on your PC, AltServer, renews the signature over Wi-Fi. No VPN is needed.

1. On the PC, install **iTunes** from the [Microsoft Store](https://apps.microsoft.com/detail/9PB2MZ1ZMB1S).
2. Download **AltServer for Windows** from [altstore.io](https://altstore.io) (*AltStore Classic*, not *AltStore PAL*). Extract the file and run `Setup.exe`.
3. Type *AltServer* in the Windows search and choose **Run as administrator**. If Windows asks, allow access to private networks. Its icon appears near the clock.
4. Connect the iPad by cable, unlock it and confirm **Trust**.
5. In iTunes, sign in with your Apple ID, select the iPad and turn on **Sync with this iPad over Wi-Fi**.
6. Click the AltServer icon › **Install AltStore** › your iPad, and enter your Apple ID. AltStore states that it is sent only to Apple.
7. On the iPad, open Settings › General › **VPN & Device Management**, select your Apple ID and trust it.
8. Open Settings › Privacy & Security, scroll down and turn on **Developer Mode**. The iPad restarts.

## 2. Install Reel

1. Download `Reel.ipa` from the latest [release](../../releases/latest) in Safari on the iPad.
2. With AltServer running on the PC and both on the same Wi-Fi, open AltStore › My Apps › **+** and pick `Reel.ipa`.
3. If asked about app extensions, **keep** them. The extension is the "Add to Reel" entry in the share sheet.

Updates work the same way: install the newer file over the old one. Your library stays.

## 3. Keep it running

Apps installed with a free Apple ID stop opening after **7 days** unless they are renewed.

- Let AltServer start with Windows. When the iPad is on the same Wi-Fi, AltStore renews its apps by itself during the week.
- To be sure, open AltStore › My Apps › **Refresh All** once a week.
- **Before a trip, refresh on the day you leave.** Renewing needs your PC and internet.
- If the signature runs out, nothing is deleted. Refresh and Reel opens again. If AltStore itself has expired, install it again with AltServer without deleting it. Your films are also in the Files app under *On My iPad › Reel*, where players such as VLC or Infuse should be able to open them.
- **Never delete the Reel app to fix a problem.** That deletes your library and films. Install over it instead.

A free Apple ID allows 3 sideloaded apps at once, including AltStore.

### If AltServer says "Invalid anisette data"

This is a [known fault](https://github.com/altstoreio/AltStore/issues/1906) between AltServer 1.8.6 or 1.8.7 and Apple. Reinstalling iTunes or AltServer does not reliably help. Use iloader instead:

1. Close AltServer and iTunes. Connect the iPad by cable.
2. Open **iloader** › **Settings** and set **Anisette Server** to **iloader**.
3. Click **Reset Anisette State** and confirm.
4. Sign in under **New Login**. When it works, a code appears on your Apple devices.
5. When you are signed in, choose **Import IPA** and pick `Reel.ipa`. Then trust your Apple ID and turn on Developer Mode, as in steps 7 and 8 above.

Repeat **Import IPA** every 7 days with the same Apple ID, without deleting Reel. A separate free Apple ID, used only for this, keeps your main account out of it.

#### If iloader shows an error

| Error | Meaning | What to do |
|---|---|---|
| *-29004* | Apple refused the device identity iloader made up. Your password was not checked | **Reset Anisette State, then log in again.** About half of all new identities are refused, and a refused one never works later. iloader keeps it until you reset, so logging in again without a reset cannot help. Stop after about 6 rounds and wait some hours |
| *-20970* | A second refusal, seen in other tools since 25 December. It appears before the password is checked | Check the address for typos once. Then stop and wait for an iloader update |
| *-22406* | Apple checked the password and refused it | Test it at [account.apple.com](https://account.apple.com). It also appears after too many attempts, so wait some hours |

Too many attempts can lock an Apple ID for a while. Do not change your password because of these errors.

### Other ways

- **Sideloadly**, from [sideloadly.io](https://sideloadly.io) only (other addresses with this name are not the official site). It installs `Reel.ipa` from the PC and can renew it automatically over Wi-Fi. Its site asks for iTunes and iCloud from Apple's website, linked there, instead of the Microsoft Store versions. On Windows it can sign in through Apple's own iTunes component, which may get past *-29004*. If one *Anisette* source fails, choose the other in its settings.
- **Paid Apple developer account**, 99 USD a year. Reel could then come through Apple's TestFlight, without these tools and without the 7-day limit.
- Avoid websites that sign apps with their own certificate. They can change the app, which holds your Real-Debrid token, and Apple often revokes such certificates.
- **SideStore** renews apps without a PC, but needs a helper app. *LocalDevVPN* had been removed from the App Store in all countries by December 2026. SideStore's team now points to the WireGuard app instead. Only worth it if you are often away from your PC for more than a week.

Do not install Reel with two of these at once, and do not switch the Apple ID. Either can lead to a second, empty Reel.

## 4. First start

1. Enter your **Real-Debrid token** from [real-debrid.com/apitoken](https://real-debrid.com/apitoken). It is stored in the Keychain and only sent to Real-Debrid.
2. Optional: under Settings › TMDB, add a free **TMDB key** for Italian descriptions and better matches.

## 5. Add films from Stremio

**Share sheet.** Where Stremio shows a share button for a stream, choose **Add to Reel**. If it is missing, tap **More** at the end of the app row and switch it on.

**Copy the link.** Hold a stream in Stremio, choose **Copy Stream Link**, then run the shortcut below, or tap **+** in Reel and then **Paste**.

**One tap.** In Stremio's settings, set the external player to **VidHub**. Tapping a stream then opens Reel's import screen. Do not use this if you have VidHub installed. Streams no longer play in Stremio while it is set.

### Shortcut: add the copied link

1. Open Shortcuts and tap **+**.
2. Add the action **Get Clipboard**.
3. Add the action **Add to Reel**. Its field should show *Clipboard*. If not, tap the field and choose it.
4. Name it *Add to Reel* and tap **Done**.

Put it on the Home Screen, in Control Center or on the Action button. The first time, allow it to read the clipboard.

### Shortcut: share sheet

Only needed if Reel's own entry does not appear.

1. Create a shortcut, tap **ⓘ** and turn on **Show in Share Sheet**.
2. Set *Receive* to **URLs** and **Text**.
3. Add the action **Add to Reel** and set its field to **Shortcut Input**.

## Troubleshooting

| Problem | Solution |
|---|---|
| "Reel is no longer available" | The 7 days are over. Refresh in AltStore |
| AltStore cannot find AltServer | Check that AltServer is running and both devices are on the same Wi-Fi. A cable always works |
| AltServer says "Invalid anisette data" | Use iloader, see [above](#if-altserver-says-invalid-anisette-data) |
| Maximum of 3 apps reached | Remove another sideloaded app |
| "This is a title page, not a video" | You shared the film's page. Hold a stream and copy its link |
| "This stream only exists inside Stremio" | The stream is a torrent without debrid. Choose one marked with your debrid service |
| "The source is not ready" | Real-Debrid is still preparing the file. Play it once in Stremio, or pick another stream |
| "Source needs to be replaced" | The link is dead and no new one could be made. Open the film › **⋯** on the file › **Replace Source** |
| Downloads stop after swiping Reel away | iOS cancels downloads of apps closed that way. Open Reel and they continue |
| Downloads wait | Settings › **Only on Wi-Fi** may be on |
| Something else | Settings › Diagnostics shows recent events without links or tokens |
