# v2.5.1 - 2026-12-21

This update adds proper support for more than one display, and fixes issues found in 2.5.0.

## Multiple displays

Each display now has its own history. When more than one display was recorded, a switcher appears at the top of the snapshot: pick a display, or choose **All** to see them side by side. Press 1–9 to switch displays and 0 for All.

- In All, the timeline shows one lane per display.
- Search, the timeline's filters, and timelapse export can each be limited to the displays you choose. Timelapse can also export all displays side by side.
- Time per app and sessions now follow the app you were using, not whatever was showing on another display.
- MCP results name their `display`, and `get_screen_at` returns the screen of every display.

## Fixes and changes

- If TimeScroll quits while moving your data to a new storage folder, it now asks at the next launch whether to finish the move or stay with the old folder.
- The **Restore Windows…** preview shows the displays connected right now, and restored windows stay clear of the menu bar and the Dock.
- Pressing Return in the search field now opens the selected result instead of running the same search again.
- Deleting a range and starting capture now tell you why when they can't go ahead.
- Fixed snapshots showing the wrong frame after a time zone or clock change.
- Fixed Copy copying the previous snapshot while the next one was still loading.
- Fixed TimeScroll quitting when an MCP client disconnected in the middle of a reply.
- Lower CPU usage while moving the mouse over the timeline.
- Other fixes for the vault, storage moves, Time Warp, and MCP.

---

# v2.5.0 - 2026-12-20

This update redesigns search and expands Warp points to save your whole workspace, including every open window and its position.

## New search

Search now shows a list of results with a large preview beside it, grouped into one row per page, file, or window. Thumbnails crop to the words you searched for, and the preview highlights every match (click it or press Space to zoom in).

- When a page has matches in several places, the row shows how many there are and expands when you click it. Press ← and → to step through all the snapshots behind a row.
- Using **Show in Timeline** keeps your search active and marks the matches on the timeline. Press ⌘G and ⇧⌘G to jump between results, and Esc to go back to the list.
- Pages, files, and windows recorded by Time Warp now appear in search when their name matches. You can turn this off in Settings ▸ Time Warp ("Show pages and files in search").
- Sort results by Best match, Newest, or Oldest.
- AI search is now a button at the end of the search field.
- When many matches collapse into just a few rows, click **Load More** to keep searching further back.
- Removed the "Group search results into sessions" setting, since the new layout replaces it.

## Time Warp

Warp points now save every open window along with its tabs, files, and position. Clicking a Warp point on the timeline that has saved windows opens the new Warp Points window, where you can tick what you want to reopen. When you want the layout back too, **Restore Windows…** shows a preview first and then puts your windows back where they were.

- Adding a Warp point now opens a window with **Save** and **Discard** buttons. Clicking outside keeps the point, and pressing Esc discards it.
- Apps without a page or file, like chat and notes apps, are now remembered by their window title (terminals and browsers are excluded).
- Time Warp keeps recording while the vault is locked. Anything captured is encrypted and added once you unlock.
- Time away from your Mac no longer counts. After 5 minutes without input, time stops adding up unless a video or call is keeping the display awake, and nothing is recorded on the lock screen or while the display is asleep.
- You can now include Time Warp's page links, file paths, and window titles in MCP results. This is off by default; turn it on in Settings ▸ MCP.
- Fix: Snapshots taken right after opening a page no longer offer the previous page.
- Fix: Page titles now update once a page finishes loading.
- Fix: Anything left open for more than 6 hours no longer drops out of Time Warp.
- Fix: TimeScroll now tells you if another app already uses the Warp point shortcut, or if you press it while screen recording is off, instead of just beeping.

## MCP

Two new tools are available: `get_screen_at` tells an assistant what was on your screen at a given time, and `get_activity` summarizes a stretch of time, breaking down time per app, sessions, and (if you allow it) the pages and files you used.

- Results now include a `timescroll://` link that opens TimeScroll at that moment.
- Dates without a time zone now use your local time zone.
- These changes need the MCP helper bundled with this version. If your MCP client still points to an older copy, update its path in Settings ▸ MCP.

## Settings and interface

- When an action fails, TimeScroll now tells you why instead of beeping. This covers deleting, copying, saving, or opening a snapshot, as well as opening Time Warp while the vault is locked (which now offers to unlock it).
- Deleting a snapshot or a selection now asks for confirmation in a sheet attached to the window.
- Cleaned up labels across Settings. "Skip near-duplicates" and "Adaptive sampling" moved from Storage to General ▸ Capture, and "Refresh timeline on new snapshot" is now "Show new snapshots as they are captured" under General ▸ Timeline.
- Settings ▸ Security shows whether the vault is locked, with one button to lock or unlock it.
- Settings ▸ Stats now uses a table layout.

## Fixes

- Fixed a crash in "Check for Updates" when a new version was found.
- Setup now picks up permissions you grant in System Settings and offers to relaunch when Screen Recording needs it.
- Fixed an issue where restarting capture, changing a display's resolution, or toggling the vault could overwrite part of the current minute's recording.
- Moving your data to a new storage folder is now all-or-nothing, so a partial failure leaves everything in the original folder. If a failed move can't be rolled back, TimeScroll stays with the folder that still holds your history instead of opening empty in the new one.
- Leftover unencrypted preview images are now encrypted when the vault is on, and Settings ▸ Security tells you if any older recordings are still stored unencrypted.
- Quitting no longer hangs if another app is unresponsive.
- While search results are open, the arrow keys and Delete no longer act on the timeline behind them.
- Fixed AI search stopping after the first page on very large histories.
- Fixed missing highlights for some words (such as "return" and "learn") when Fuzziness is set to Medium or High.
- Screen recording now pauses while the screensaver is showing (audio keeps recording), fixing a bug where animated screensavers slowed to one frame every few seconds.

## Performance

- On large histories, AI search starts up much faster (especially with the vault on) and writes far less to disk while recording.
- Lower CPU usage per captured frame.
- Encrypting existing recordings, compacting old ones, and deleting individual snapshots are all much faster on large histories.
- Recordings captured while the vault was locked are now added in the background after you unlock.

---

# 2.4.1 - 2026-11-15

## Fixes for Encrypted Vault

- Fix: With the vault on, screen recordings are now encrypted before they are saved. Previously the current minute of video was briefly stored unencrypted on disk.
- Fix: If turning encryption on fails (for example, when the disk is full), the vault now shows it clearly.
- Fix: Turning encryption off
- Fix: Turning encryption back on in a folder that already has a vault now asks for that vault's recovery passphrase, to preserve the earlier encrypted recordings.
- Fix: Moving your data to a new storage folder
- Fix: Recordings captured while the vault was locked are no longer lost when you turn encryption off.
- Other correctness fixes.

- Improvement: Reduce disk writes by ~half when recording in encrypted mode.

---

# 2.4.0 - 2026-11-14

This update adds **Time Warp**: travel back in time! TimeScroll can now restore the open files, pages and apps at any point in your timeline. If you're coming back to your work from a week ago, you won't have to manually look for your files anymore.

I've been working on this big feature for some time now, and I'm happy to release the first version!

## Time Warp

Pick a moment or a block of time, and TimeScroll remembers what you were using at that time - including your apps, tabs, files and more. After you click Open, the app restores your work immediately.

- Warp to a single moment: click the Time Warp button on a snapshot, right-click the timeline and choose **Time Warp to This Moment…**, or press ⌘⇧W.
- Warp to a block of time: select a range on the timeline and click Time Warp, or right-click a session and choose **Time Warp to This Session…**.
- Also see how long you used each page/document/folder/etc.
- **Skip what's already open** (on by default) leaves out pages, files and apps you already have open.

**Warp points** are like pins that you can come back to. Press ⌃⌥⌘W or use the menu bar, and add a note if you like. Click on a warp point to instantly travel there.

The feature works with: Safari, Chrome, Brave, Firefox, Zen, Terminal, iTerm, Finder, and any app that reports its open document (Preview, TextEdit, VS Code, Xcode and more).

**To make it more powerful** by recording all your tabs, go to Settings ▸ Time Warp and turn on "record everything that's open".

**Privacy**: Time Warp never records private browser windows, excluded apps, or anything while capture is paused. It also supports "Encrypted Vault".

## New snapshot toolbar

The "…" Snapshot Actions panel is replaced by a redesigned toolbar that hopefully makes the actions easier to access.

- Copy the image or text, save, find text in the snapshot (⌘F), Time Warp, and open the page or file the snapshot shows.
- Show in Finder and Delete Snapshot are in the ⋯ menu.
- Drag the toolbar anywhere on the snapshot.

---

# v2.3.0 - 2026-11-09

## Privacy

- Common password managers are now excluded from recording by default. Password managers you don't have installed are hidden in Settings.
- New option to leave incognito and private browser windows out of recordings. Turn it on in Settings ▸ Privacy. It needs Accessibility permission and works in major browsers like Chrome, Brave, Firefox and Safari, but detection isn't 100% reliable. 
  - (Sound from private windows is still recorded if system audio is on.)
- Fix: Deleting a time range now also removes it from summaries, including summaries made later. Deleting within the first 3 hours of a day also removes the previous day's summary.

## Shortcuts

- New "Start Capture", "Stop Capture" and "Is TimeScroll Capturing" actions in the Shortcuts app. Use them in your own shortcuts and automations. They can run without opening TimeScroll.
  - For example, you can now set up an automation to stop capturing on battery!

## Menu bar

- Better organized actions in the menu bar.

## Other changes

- Optimized Direct mode to use less memory and CPU in Chrome and Electron apps. They now only keep the accessibility tree on  when being used for capturing.

---

# v2.2.1 - 2026-11-05

Fixed usage stats and the Stats pane time range slider

---

# v2.2.0 - 2026-11-04

This update adds the **summaries** feature, which I'm very excited about, and I'll keep improving it in future versions.

## Summaries

Select any range in your timeline to see where the time went and what you did. Summaries are written by a local Ollama model, so your screen text stays on your Mac.

- Click Select on the timeline, then drag across it, enter dates, or choose Today, Yesterday, This Week or Last Week.
- Summarize opens a panel with your time in each app and a written summary.
- Long ranges work too, including weeks, months and years.
- Finished days can be summarized in the background, which makes week and month summaries more detailed. Choose a default model in Settings ▸ Search to turn this on.
- Setup now includes summaries. If you've already finished setup, you'll see this once when you update.

Every part in the summary process is designed with efficiency in mind.

## Time ranges

- Search within a selected range.
- Delete everything in a selected range.
- Export a selected range as a timelapse.

## New: Timelapse export

- Export any period of your history as a video, with a choice of resolution and where the date and time appear.
- Speed it up as much as 600x (60x by default), or alternatively show 30 snapshots per second regardless of the time between them.
- Time when recording was stopped is skipped.

## Other changes

- Single snapshots can now be saved as PNG or JPEG.
- Recording now resumes after display sleep, even if earlier attempts to restart it failed.

---

# v2.1.0 - 2026-11-01

## Sessions

TimeScroll now groups your timeline intelligently into sessions: stretches of related work, even across app switches.

- Search results are also grouped by session. You can turn this off in Settings ▸ Search.
- The timeline shows each session on top of the snapshots. Click one to zoom in, or hover to see what you were doing.
- Live, Compressed Timeline and Invert Timeline Scroll were moved to a new View menu.

## Timeline

- Jump to any day with the new calendar. Click the date to open it.
- Scrolling is much smoother with a large history.
- New gestures - drag to scrub, and pinch or Option-scroll to zoom.

## Direct mode

Text capture in Direct mode was rewritten. It's faster, more accurate, and now reads only the visible text on each display.

## Capture

- Recording recovers on its own after a display change or a screen recording crash.
- Added an "Active display" option.
- Lower CPU and power use when your screen is idle.

## Search

- Ollama models that understand images can now search your screenshots, not just their text.

## Privacy and data

- Reset All Data no longer touches files that aren't from TimeScroll, even if you chose a shared folder for storage.
- Deleting a single snapshot no longer removes the rest of that minute's recording.
- Leftover recordings from older versions are cleaned up automatically.
- The MCP log no longer records your searches or screen text.

## Other fixes

- Fixed a hang when quitting.
- Fixed several crashes in search and the timeline.
- "Dedup sensitivity" is now called "Duplicate tolerance".

---

# v2.0.0 - 2026-10-08

v1 had a lot of issues, especially on macOS 27. This release fixes most of them and reworks storage, search and the encrypted vault.

## Major fixes

- Fixed the app freezing on launch (#16, #12).
- Fixed the encrypted vault locking people out (#15). If this happened to you, the vault turns itself off on first unlock and your data should still be there.
- Fixed HEVC recordings older than 7 days being deleted regardless of your retention setting.
- Fixed retention only running when the timeline window was open.

## Encrypted vault

The vault has been reworked and fully works on public builds now.

- You set a recovery passphrase when turning it on. Keep it somewhere safe, as it's the only way to get your data back if the keychain is reset.
- Unlock with Touch ID or your Mac password.
- Recording keeps going (and stays encrypted) while the vault is locked.
- Turning the vault off decrypts your data.

## Timeline

- You can scroll back through your whole history now. Before, only the last ~1000 captures (a few hours) were loaded.
- New captures show up without resetting your scroll position.
- The latest capture shows at full resolution instead of a blurry preview.
- Fixed the previous screenshot sometimes showing when a frame failed to load.

## Storage

HEVC is now the default format, and existing installs on HEIC are switched to it automatically. HEVC encoding was also tuned, so recordings are around 4x smaller than before. 

Measured on text-heavy frames:

| Format | KB per frame | Quality (PSNR) |
|---|---|---|
| HEIC (old default) | 155 | 43.5 dB |
| HEVC, old settings | 84 | 34.9 dB |
| HEVC, new settings | 20 | 35.5 dB |

- Text and OCR data now take up a lot less space. Existing data is upgraded in the background.
- Silent audio is no longer saved or transcribed (when audio mode is enabled).

## Search

- Much faster AI search (170k captures in ~10 ms).
- Faster text search.
- Search and the timeline don't wait on recording anymore.
- AI search keeps working while embeddings are being rebuilt.
- Search matches are now highlighted in Direct (Accessibility) mode.

## MCP

- MCP searches now go through the running app, which opens in the background if needed. The helper doesn't touch your database or vault keys anymore, and it's much smaller.
- No more storage migration needed to turn on MCP.
- Images are off by default now. When on, they're smaller JPEGs for the first 10 results.

## New

- New "On app switch" capture setting: take a snapshot shortly after switching apps, either on top of your normal interval or as the only time it captures.

## Other

- Less CPU and battery use: made some processing async, and optimized background processes.
- Settings UI fixes.

---

# v1.0.2 - 2026-09-06

## Performance

- Reduced repeated database writes during capture and OCR processing.
- Improved timeline scrolling by reusing layout calculations and skipping offscreen drawing.
- Reduced HEVC preview generation work and reused video assets and decrypted segments when browsing recordings.
- Coalesced live timeline updates and paused capture-triggered refreshes while the timeline is hidden.
- Reduced repeated embedding provider setup and bounded thumbnail cache memory.
- Bounded OCR processing to prevent capture buffers from accumulating under heavy load.

## Fixes

- Fixed thumbnail caching at different preview sizes.
- Prevented stale media results from being shown after the vault locks.
- Made vault migrations recoverable and preserved source recordings when database updates or video sealing fail.
- Fixed encrypted still-image handling in MCP search results.

---

# v1.0.1 - 2026-03-25

UI Fixes

---

# v1.0.0 - 2026-03-25

## What's Changed
- first v1 release
- visual refresh and many UI fixes
	- fixed many instances of app freezes
- fixes for app builds and packaging
- efficiency and storage optimisations
- new AI search mode powered by Apple's image embedding models
- faster search algorithms and improved result quality

---

# v1.0.0-rc1 - 2026-03-25



---

# v1.0.0-rc1 - 2026-03-25



---

# alpha.17 - 2025-11-30

## Fixed
- Fixed "Show dock icon when no window" option
- Fixed repeated permission popup on startup

## Changed
- Add warning that encrypted vault and MCP are not working on public builds

---

# alpha.16.4 - 2025-11-30

## Fixed
- Fixed thumbnail preview flicking

---

# alpha.16.3 - 2025-11-29

Hopefully fixed app not launching

---

# alpha.15 - 2025-11-29

## Fixed
- Fixed the app freezing when searching
- Fixed some image thumbnails not loading in search
- Fixed some navigation issues

---

# alpha.14 - 2025-11-29

## Improved
- Improved contrast of navigation controls

## Changed
- Made Direct processing mode the default for new users

---

# alpha.13.2 - 2025-11-28

No functional change, fixed release script.

---

# alpha.13.1 - 2025-11-28

Small fix in the release script, no functional change.

---

# alpha.13 - 2025-11-28

## New
- **Accessibility-based text capture mode**. TimeScroll can now read on-screen text directly via macOS Accessibility, significantly reducing energy usage compared to OCR. Enable it under Preferences → General → Text processing.
- **New onboarding experience**. A fresh, redesigned onboarding flow to guide you through the setup process.

## Improved
- **Storage efficiency**. Added text deduplication to optimize database size.

## Fixed
- Fixed menu bar behavior.
- Fixed accuracy of usage statistics.
- General stability improvements.

---

# alpha.12 - 2025-11-26

## Fixed
- Fixed app builds
- Fixed performance for EmbeddingGemma and other embedding models

---

# alpha.11.10 - 2025-11-26

Fix app builds.

---

# alpha.11 - 2025-11-24

This update adds MCP support and QoL improvements.

## New
- **MCP (Model Context Protocol)** support. You can now connect TimeScroll to any MCP client, enabling even more powerful retrieval from your timeline. For example, you can connect to Claude and ask, "Which person's Wikipedia article was I reading earlier?"

## Improved
- AI search mode now supports any Ollama text embedding model.
- Added an onboarding window for granting permissions.

## Fixed
- Fixed broken pagination in search.

---

# alpha.10 - 2025-10-23

## Improved
- Improved window capturing methods
- Blacklisted apps are now handled more intuitively

---

# alpha.9 - 2025-10-07

## New
- **HEVC video format** (experimental) with more advanced video compression. Up to 40-60% reduction in storage size. Try it out in Settings -> Storage!
- Support for better embedding models for improved AI search accuracy (more coming soon). Requires Ollama to be installed and running.
- Added tile view mode in search.

## Improved
- More tamperproof encryption with some fixes/improvements.
- Improved timeline viewing experience


---

# alpha.8 - 2025-10-05

## New
- Storage location is now customizable. Change it easily in **Settings -> Storage**.
- Added backup location setting. Instead of deleting snapshots after some time, you can now choose to move them elsewhere (e.g. an external storage).

## Improved
- Improved default configuration values for new users

## Fixed
- Incorrect usage tracking.

---

# alpha.7 - 2025-10-04

## New
- **AI search mode** uses local NLP to enable smart semantic search. It can find what you're looking for, even if you don't remember the exact words. Try it out in **Settings -> Search**. (Only works for snapshots taken after AI is enabled.)
- **Intelligent accuracy improvement** for (non-AI) search attempts to reduce OCR-related errors for more reliable results.

## Fixed
- Various search fixes.

---

# alpha.6 - 2025-10-04

## Fixed
- Important fix for **encrypted vault** feature: a bug caused the DB to remain unencrypted. Please disable and re-enable encryption to ensure your database is correctly secured.

## New
- More comprehensive stats in Settings -> Stats.

---

# alpha.5 - 2025-10-03

## New
- **Encryption** feature (Beta)! Your timeline snapshots can now be stored in a secure vault. When locked, your snapshots will be encrypted at rest, offering extra protection. Use your device password or Touch ID to unlock. **Try it out in Settings -> Security.**

## Fixed
- Timeline zoom UX
- Added confirmation for dangerous actions

---

# alpha.4 - 2025-10-01

## New
- Support for multiple monitors/displays. Enable "All displays" in Settings -> General -> Capture.

## Fixed
- Timeline zoom UX

---

# alpha.3 - 2025-09-27

## New
- New look and improved search experience: search results now appear in a clean, list-view format for easier browsing and preview.

## Fixed
- Fixed search instabilities.
- Various UI fixes.

---

# alpha.2 - 2025-09-26

## New
- Fixed behavior when waking up from sleep
- Added delete button for snapshots
- Added Blacklist apps feature
- Improved focus when clicking on image view

## Open source
The app is now fully [open source](https://github.com/XInTheDark/TimeScrollApp). This was one of the top feedback given. Please keep the feedback coming!

---

# alpha.1 - 2025-09-22

The first public release of the app!

Website: https://timescroll.muzhen.org/
