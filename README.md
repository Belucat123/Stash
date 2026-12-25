<img src="docs/icon.png" width="128" alt="Stash app icon">

# Stash

An iPhone and iPad app that saves videos from Instagram, TikTok and YouTube. Share a video to Stash and it downloads on the device, saves to your gallery, and opens the share menu so you can send it on. No server or computer is involved.

<img src="docs/screenshot.png" width="300" alt="Stash waiting for a video">

## Put it on your iPhone

You need a Mac with Xcode 26 or later, and an iPhone or iPad with iOS 17 or later.

1. Clone this repository and run `./setup.sh` in its folder. It downloads Python for iOS and yt-dlp.
2. Create `Config/Local.xcconfig` with an ID of your own:
   ```
   APP_BUNDLE_ID = com.yourname.stash
   ```
3. Open `Stash.xcodeproj`. In Xcode ▸ Settings ▸ Accounts, sign in with your Apple Account.
4. Click the Stash project, then for the **Stash** and **StashShare** targets open Signing & Capabilities and choose your team. To keep your team out of the project file, put `DEVELOPMENT_TEAM = <your team ID>` in `Config/Local.xcconfig` instead.
5. Connect your iPhone, select it at the top of the window, and press Run.
6. The first time, iOS asks you to turn on Developer Mode (Settings ▸ Privacy & Security) and to trust your certificate (Settings ▸ General ▸ VPN & Device Management).

With a free Apple Account the app stops opening after 7 days. Press Run again to renew it. Paid developer accounts get a year.

## Using it

- In Instagram, TikTok or YouTube, tap Share ▸ More ▸ Stash. Stash opens, downloads the video, and opens the share menu so you can send it on. Then Back to Instagram (or TikTok, or YouTube) returns to that app and clears Stash's screen.
- Videos also save to your gallery. Stash keeps only the latest download, for sharing again, for about an hour.
- Settings ▸ Audio only downloads MP3s instead. Photos doesn't take audio, so each MP3 moves to the Files app (On My iPhone ▸ Stash) when the next download starts. Videos do the same if Photos access is off.
- **Shortcut (iOS 27):** a shortcut with the Save to Stash action saves to the gallery without opening Stash or the share menu.

## If downloads start failing

Sites change often. In Stash, open Settings ▸ Update engine. It installs the latest yt-dlp from PyPI, checks its hash, and goes back to the built-in copy if the new one doesn't load.

## Limits

- Video tops out at 1080p: YouTube's 1440p and 4K use formats this app can't merge for iOS.
- Private, age-restricted, copy-protected and live videos don't download.
- Instagram photos are skipped. Some Instagram posts need the optional sign-in in Settings.
- On iOS 26 and later long downloads continue in the background if you leave after they've got going, and iOS shows its own progress display for them. Earlier versions allow about 30 seconds. The simulator doesn't support this, so test it on an iPhone.
- The Stash icon in the share menu has to open the app, because iOS doesn't let share extensions start it in the background. The Save to Stash shortcut doesn't have this limit.
- Apple rejects apps like this from the App Store (guideline 5.2.3), and downloading can break the sites' terms. Only save videos you own or have permission to save.

## How it's put together

| Part | Job |
| --- | --- |
| `ShareExtension/` | The sheet in other apps. Saves the link to the App Group and opens Stash. |
| `App/SaveLinkIntent.swift` | The shortcut's action, which downloads without opening Stash. |
| `Shared/Theme.swift` | Colours and shared buttons. The colours themselves are in `App/Assets.xcassets`. |
| `App/FinishedPicture.swift` | The video playing behind the glass. |
| `App/HomeView.swift` | The only screen: progress, then Share. |
| `App/Library.swift` | The latest download, and saving to the gallery. |
| `App/DownloadQueue.swift` | Runs downloads one at a time. |
| `App/Processor.swift` | One link to finished files. |
| `App/MediaTools.swift` | Merges video and audio, encodes MP3, prepares artwork. |
| `PythonApp/stash_engine.py` | Runs yt-dlp, picks formats, solves YouTube's challenges in JavaScriptCore. |
| `Vendor/` | Python 3.14 for iOS (BeeWare) and the LAME 3.100 MP3 encoder. |

## License

Stash's own code is under the [MIT License](LICENSE). LAME is included here, and `setup.sh` downloads the rest. Each keeps its own license:

| Part | License |
| --- | --- |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) 2026.12.12 | Unlicense |
| [yt-dlp-ejs](https://github.com/yt-dlp/ejs) 0.9.0 | Unlicense, MIT and ISC |
| [certifi](https://github.com/certifi/python-certifi) | MPL 2.0 |
| [LAME](https://lame.sourceforge.io) 3.100 | [LGPL](Vendor/lame/COPYING). `config.h` was written for Stash. |
| [Python for iOS](https://github.com/beeware/Python-Apple-support) | PSF License |

Stash isn't connected with Instagram, TikTok or YouTube.
