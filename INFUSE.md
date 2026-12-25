# Films offline with Infuse

No app to sign, nothing to renew. A shortcut passes the link from Stremio to [Infuse](https://apps.apple.com/it/app/infuse/id1136220934), which downloads the film to the iPad, finds its poster and keeps it in your library.

## 1. Check that Infuse can do it

Install Infuse, open it once, then open this page on the iPad and copy each line into Safari's address bar.

**Small sample (1 MB).** Infuse should open and save it:

```
infuse://x-callback-url/save?url=https%3A%2F%2Ffiles.firecore.com%2Finfuse%2Fsample-5s-360p.mp4&download=1
```

**Larger video (344 MB), for the locked screen test.** Start it, lock the iPad for two minutes, unlock it and see whether the download went on:

```
infuse://x-callback-url/save?url=https%3A%2F%2Fdownload.blender.org%2Fdemo%2Fmovies%2FCycles_Demoreel_2015.mov&download=1
```

## 2. Make the shortcut

It works from the share sheet and with a copied link.

1. Open **Shortcuts**, tap **+** and name it *Save to Infuse*.
2. Tap **ⓘ** and turn on **Show in Share Sheet**. A first block, *Receive … from Share Sheet*, appears.
3. In that block, tap the content types, clear them and choose only **URLs** and **Text**. Where it says *If there's no input: Continue*, choose **Get Clipboard**.
4. Add **Get URLs from Input**. Its field should show *Shortcut Input*.
5. Add **URL Encode**. Its field should show *URLs*.
6. Add **Text** and put this in it, with the variable *URL Encoded Text* in the middle, no spaces or line breaks:

   `infuse://x-callback-url/save?url=` **URL Encoded Text** `&download=1`

7. Add **Open URLs**. Its field should show *Text*.

To save a link without downloading, duplicate the shortcut, name it *Infuse: later* and use `&download=0`.

## 3. Use it

- In Stremio, hold a stream, choose **Copy Stream Link**, then run the shortcut. Put it on the Home Screen or in Control Center.
- If Stremio shows a share button for the stream, choose **Save to Infuse** there.
- Share a *stream*, not the film's page. Streams from your debrid service work, torrents and magnet links do not.

Stream links from Torrentio contain your Real-Debrid key. Do not send them to anyone, and do not paste them into a chat.

## 4. What to check with your first film

| Check | If it fails |
|---|---|
| Plays in airplane mode | Look at the size in Infuse. A few MB means Torrentio sent a notice instead of the film: pick another stream |
| Sound and picture at your usual quality | The free version may not include the format. Try another stream before paying for Pro |
| Right title and poster | Correct it in Infuse with *Edit Metadata* |
| Download goes on with the screen locked | Keep Infuse open while it downloads |
