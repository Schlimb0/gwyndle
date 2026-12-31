<img src="pictures/icon-round.png" alt="" width="160">

# Gwyndle 0.2.0

An iPhone-style launcher for KOReader on Kindle: a Home page with your current book, app pages, a control
centre, a short Settings page, Back and Home buttons that are always on screen, and a store for community plugins.
It also shows a book you reopen in about 0.1 seconds, against 0.7 to 1.0 in KOReader alone. See [Speed](#speed).

**Download:** the zip under [Releases](https://github.com/Schlimb0/gwyndle/releases), not the green Code button.

**This is a test version.** Uninstalling puts your earlier settings back.

<table><tr>
<td width="33%" align="center" valign="top"><img src="pictures/home.jpg" alt="Home"><br><b>Home</b></td>
<td width="33%" align="center" valign="top"><img src="pictures/apps.jpg" alt="Your apps"><br><b>Your apps</b><br>Who's Where, top left, is not in this release</td>
<td width="33%" align="center" valign="top"><img src="pictures/control-centre.jpg" alt="Control centre"><br><b>Control centre</b></td>
</tr></table>

## What you need

- A jailbroken Kindle with a touch screen, and KOReader **v2026.07.1** or newer already working on it.
- A computer and a USB cable. About 40 MB free on the Kindle.

It has only been used on **one Kindle Colorsoft, firmware 5.20.3.0.2, with KOReader v2026.07.1**. On any other
Kindle or KOReader version, Gwyndle warns you first and may not look or work right.

## Install

1. In KOReader, open the menu and choose Exit, so KOReader is closed.
2. Connect the Kindle to the computer with the USB cable.
3. Unzip the download on the computer. You get three folders: `gwyndle`, `patches` and `plugins`.
4. Open the `koreader` folder on the Kindle. Copy the three folders into it. If the computer asks, choose to
   **merge** the folders. On a Mac, hold Option while dragging to see Merge; do not choose Replace, which
   deletes the plugins already there.
5. Eject the Kindle, unplug it and open KOReader.
6. After a few seconds Gwyndle asks whether to install. Tap **Install** and answer the one or two questions:
   - whether to use Gwyndle's layout or keep yours, if you already use SimpleUI;
   - whether to turn off the External Keyboard plugin. Keep it on if you use a real keyboard with KOReader.
7. KOReader restarts and opens on Home.

<img src="pictures/install.png" alt="Gwyndle asks before it installs" width="280">

If you tap Not now, you can install later from KOReader's menu: tools tab, page 2, Gwyndle.

Nothing is changed until you tap Install. Your settings are copied to `koreader/gwyndle-backup` first. If you
already have a plugin or patch with the same name as one of Gwyndle's, yours is moved there and comes back when
you uninstall.

## Finding your way

- **Triangle** at the bottom: back. **Circle**: Home.
- **Tap the battery** at the top right, or swipe down from there: Wi-Fi, light, night mode and more.
- **Swipe left on Home**: your apps. Hold an app to move, hide or delete it.
- **Tap near the top or bottom of a page** in a book: reading settings, such as text size, font and contents.
- **Tap the top edge** outside a book: KOReader's own menu.
- **Return to Kindle**, on the app page: closes KOReader.

<table><tr>
<td width="33%" align="center" valign="top"><img src="pictures/store.jpg" alt="Store"><br><b>Store</b></td>
<td width="33%" align="center" valign="top"><img src="pictures/library.jpg" alt="Library"><br><b>Library</b></td>
<td width="33%" align="center" valign="top"><img src="pictures/settings.jpg" alt="Settings"><br><b>Settings</b></td>
</tr></table>

## Speed

Gwyndle shows a book you have read before in about 0.1 seconds, where KOReader on its own takes 0.7 to 1.0.
KOReader itself starts more slowly with Gwyndle: about 4.2 seconds instead of 2.2.

| Typical time in seconds | KOReader | Gwyndle |
|---|---|---|
| Reopen a novel: page on screen | 0.78 | **0.11** |
| Reopen a novel: ready for taps | 0.87 | **0.74** |
| Reopen a large history book: page on screen | 1.04 | **0.11** |
| Reopen a large history book: ready for taps | 1.12 | **1.01** |
| Reopen a comic: page on screen | 0.67 | **0.10** |
| Reopen a comic: ready for taps | 0.75 | **0.66** |
| Open a comic for the first time (one try) | 2.9 | **1.8** |
| Comic page turn: ready for the next tap | 2.3 | **1.3** |
| Leave a book | 0.54 to 0.59, after opening the menu | **0.36 to 0.39**, one tap |
| Turn a page | 0.26 to 0.33 | 0.27 to 0.33 |
| Open a large book for the first time (one try) | 7.6 | 7.5 |
| Start KOReader | **2.2** | 4.2 |

- Gwyndle shows a saved picture of your last page while the book loads behind it. That is why the page appears well
  before it answers taps.
- Measured on one Kindle Colorsoft with KOReader v2026.07.1, both with their standard settings. Middle value of five
  reopenings, six closings, eight page turns and four starts, unless marked as one try.
- The screen itself adds about 0.3 seconds to every time, in both.
- KOReader goes back to its file list and Gwyndle to Home, which then refreshes for up to 2.6 seconds.
- Measured without a picture behind Home.

## Update from 0.1.0-beta

Copy the three folders over the old ones, as in Install, and open KOReader. Tap **Update** when it asks. Your
layout and settings stay as they are.

## Uninstall

1. Open KOReader's menu, go to the tools tab (page 2) and choose **Gwyndle > Uninstall Gwyndle**.
   Or open the Gwyndle app on the app page.
2. Tap **Uninstall**. KOReader restarts without Gwyndle and with your earlier settings.
3. When you are happy, you can delete `gwyndle-removed` and `gwyndle-backup` from the `koreader` folder.

These settings are put back: the start page, home folder, library view, External Keyboard, sleep screen, collection
marks and any SimpleUI layout you had. Other KOReader settings you changed since stay as they are. Plugins you added with the
Store also stay. Books and reading positions are never touched.

## If KOReader will not open

1. Connect the Kindle to a computer with USB.
2. In the `koreader` folder, make an empty text file named `gwyndle-uninstall.txt`.
3. Eject the Kindle and open KOReader. Gwyndle removes itself before anything else loads. The library may keep
   its cover grid; change that in KOReader's file browser menu.

If that does not help either:

1. Connect with USB again, and make a folder on the computer for the files you are about to move.
2. From `koreader/patches`, move out `1-gwyndle.lua`, `2-app-screen.lua`, `2-control-centre.lua`,
   `2-home-wallpaper.lua`, `2-nav-bar.lua`, `2-reader-settings.lua`, `2-settings-page.lua` and `2-speed.lua`.
3. From `koreader/plugins`, move out `gwyndle.koplugin`, `simpleui.koplugin`, `store.koplugin` and
   `pinsleep.koplugin`.
4. In `koreader`, rename `settings.reader.lua` to `settings.reader.broken.lua`, then copy
   `gwyndle-backup/settings.reader.lua` in its place.
5. If `gwyndle-backup/replaced` exists, copy what is in it back to `patches` and `plugins`.
6. Eject and open KOReader.

## Pinterest sleep screen (experimental)

Off until you enter the link to a public Pinterest board: open Pinterest sleep on the app page. The Kindle then
shows a random picture from the board while it sleeps, and Home can use the last one as its background.

<table><tr>
<td width="33%" align="center" valign="top"><img src="pictures/sleep.jpg" alt="A sleep picture"><br><b>A sleep picture</b></td>
<td width="33%" align="center" valign="top"><img src="pictures/wallpaper-1.jpg" alt="Home with one picture"><br><b>Home with one picture</b></td>
<td width="33%" align="center" valign="top"><img src="pictures/wallpaper-2.jpg" alt="Home with another"><br><b>Home with another</b></td>
</tr></table>

- Once, on the test Kindle, Amazon's own display program crashed while this was in use, and the power button
  stopped working until the Kindle was restarted. The cause is not known. If that happens to you, hold the power
  button for about 40 seconds to restart the Kindle, and switch the feature off.
- It reads the board's public feed, which lists only the newest 25 pins.
- "Full light at once when waking" is off, because it has not been tried in everyday use.

## Known problems

- Installing, updating and uninstalling this version were checked with offline tests, but not tried on a Kindle.
- KOReader takes about 2 seconds longer to start.
- Reading settings and the faster opening have not been tried with PDFs or in night mode.
- Books have slightly shorter pages, because of the bar at the bottom, so page numbers change.
- After an update of KOReader or SimpleUI, parts of Gwyndle may stop working. SimpleUI's own update check is
  turned off for that reason.
- Deleting the Gwyndle app from the app page removes only the uninstaller. Use Uninstall instead.
- Installing with the Store relies on other people's plugins. Gwyndle does not check that they are safe.
- The Store has not been tested on a Kindle with a real install, update or deletion.

## Privacy

Gwyndle sends nothing about you anywhere. The Store contacts GitHub, and Pinterest sleep contacts Pinterest, each
only when you use it (Pinterest sleep then checks at most once a day).

To reopen books quickly, Gwyndle keeps a picture of the last page you read in each of your five latest books, in
`koreader/speed` on the Kindle. Uninstalling moves them to `gwyndle-removed`.

## Credits

- [SimpleUI](https://github.com/doctorhetfield-cmd/simpleui.koplugin) 3.2.1 by Doctor Hetfield, included
  unchanged: the home screen everything here is built on.
- [KOReader](https://github.com/koreader/koreader) and its contributors. Not included.

Gwyndle is not made or endorsed by either project, by Amazon or by Pinterest.

The bonfire is from Dark Souls and belongs to its makers. The book covers, wallpapers and other artwork in the
screenshots belong to their owners. They are shown for illustration only, are not covered by Gwyndle's licence, and do
not mean that their owners endorse Gwyndle.

Gwyndle's own files are free software under the GNU General Public License, version 3 or later. They come with no
warranty. See `LICENSE` and `THIRD-PARTY.md`.
