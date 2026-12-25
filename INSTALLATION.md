# Installing Reel from Windows

You need the iPad, a USB cable, your Windows PC and an Apple ID. No Mac, no paid developer account.

## 1. Install SideStore on the iPad (once)

SideStore installs Reel and renews its signature on the iPad itself.

1. On the iPad, install **LocalDevVPN** from the App Store and connect it once.
2. On the PC, install **iTunes** [from Apple](https://www.apple.com/itunes/) and **iloader** from [iloader.app](https://iloader.app). Use only this site or its GitHub page.
3. Connect the iPad by cable and confirm **Trust** on the iPad.
4. In iloader, sign in with your Apple ID, select the iPad and choose **Install SideStore (Stable)**.
5. On the iPad, open Settings › General › VPN & Device Management, select your Apple ID and trust it.
6. Open Settings › Privacy & Security, scroll down and turn on **Developer Mode**. The iPad restarts.
7. Connect LocalDevVPN, open SideStore, sign in with the same Apple ID and tap the **7 DAYS** counter next to SideStore once.

Do not use SideStore 0.6.4 or older: Apple changed its servers and signing in fails. Version 0.7.0-alpha or newer is needed.

## 2. Install Reel

1. Download `Reel.ipa` from the latest [release](../../releases/latest) in Safari on the iPad.
2. Connect LocalDevVPN and open SideStore › My Apps › **+**, then pick `Reel.ipa`.
3. If asked about app extensions, **keep** them. The extension is the "Add to Reel" entry in the share sheet.

Updates work the same way: install the newer file over the old one. Your library stays.

### Without SideStore

Connect the iPad by cable and use **Import IPA** in iloader, or [Sideloadly](https://sideloadly.io). Repeat this every 7 days, with the same Apple ID.

## 3. Keep it running

Apps installed with a free Apple ID stop opening after **7 days** unless they are renewed.

- In SideStore › My Apps, tap **Refresh All** with LocalDevVPN connected. Once a week is enough.
- **Before a trip, refresh on the day you leave.** Renewing needs internet.
- If the signature runs out, nothing is deleted. Refresh and Reel opens again. Your films are also in the Files app under *On My iPad › Reel*, where players such as VLC or Infuse should be able to open them.
- **Never delete the Reel app to fix a problem.** That deletes your library and films. Install over it instead.

A free Apple ID allows 3 sideloaded apps at once, including SideStore.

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
| "Reel is no longer available" | The 7 days are over. Refresh in SideStore |
| SideStore cannot refresh | Connect LocalDevVPN. If it still fails, renew the pairing file with iloader, or install `Reel.ipa` with iloader directly |
| Sign-in to SideStore fails | Install the newest SideStore with iloader |
| Maximum of 3 apps reached | Remove another sideloaded app |
| "This is a title page, not a video" | You shared the film's page. Hold a stream and copy its link |
| "This stream only exists inside Stremio" | The stream is a torrent without debrid. Choose one marked with your debrid service |
| "The source is not ready" | Real-Debrid is still preparing the file. Play it once in Stremio, or pick another stream |
| "Source needs to be replaced" | The link is dead and no new one could be made. Open the film › **⋯** on the file › **Replace Source** |
| Downloads stop after swiping Reel away | iOS cancels downloads of apps closed that way. Open Reel and they continue |
| Downloads wait | Settings › **Only on Wi-Fi** may be on |
| Something else | Settings › Diagnostics shows recent events without links or tokens |
