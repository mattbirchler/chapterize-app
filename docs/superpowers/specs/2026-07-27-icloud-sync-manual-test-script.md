# iCloud Sync Manual Test Script (Mac + iPhone)

Prereqs: both devices signed into the same iCloud account, app installed via
TestFlight or Xcode on both, iCloud sync toggle ON (default) on both.

## 1. Handoff (the headline flow)
1. Mac: import an MP3, add two chapters, start playback, pause at ~2:00.
2. iPhone: open the app. Expect the episode to appear in the sidebar within
   ~30s (silent push) with a download indicator, then become playable.
3. iPhone: confirm both chapters, artwork, and title match. Confirm playback
   resumes near 2:00.
4. iPhone: add a chapter at the playhead while playing.
5. Mac: confirm the new chapter appears without relaunching.
6. Mac: export the MP3. Confirm all three chapters are in the exported file.

## 2. Offline edits on both sides (merge)
1. Put BOTH devices in airplane mode / drop network.
2. Mac: add chapter "Mac offline". iPhone: add chapter "iPhone offline";
   also edit an existing chapter's title on iPhone only.
3. Restore network on both. Wait ~1 min.
4. Expect BOTH devices to show the union: "Mac offline", "iPhone offline",
   and the iPhone's title edit. Nothing lost.

## 3. Delete vs edit race
1. iPhone in airplane mode: edit a chapter title on episode X.
2. Mac (online): close/delete episode X (confirm the dialog).
3. iPhone back online. Expect episode X to disappear from the iPhone
   (delete wins), no crash, no resurrected episode on the Mac.

## 4. Subtitles and transcript
1. Mac: generate or import an SRT for an episode.
2. iPhone: confirm the transcript view appears for that episode.

## 5. Transcript vs concurrent edit
1. Mac: generate a transcript on an episode. iPhone (roughly at the same
   time, before either sync settles): edit that same episode's title.
2. Let both devices sync.
3. Expect the transcript to exist on both devices, and the title edit to
   have applied on both. Neither change should knock out the other.

## 6. Position conflict
1. Put both devices in airplane mode.
2. Play the same episode on both. Pause on device A, then a few seconds
   later pause on device B, at a different position.
3. Reconnect both devices to the network.
4. Expect the LATER pause's position to win on both devices (the earlier
   one is discarded, not merged or averaged).

## 7. Show list
1. Mac: add a show from Apple Podcasts; set a Spotify URL manually.
2. iPhone: expect the show with artwork and the Spotify URL. Reorder shows
   on iPhone; expect the order on Mac to follow.
3. Delete the show on iPhone; expect it gone on Mac. Episode documents
   associated with it must survive (association is soft).

## 8. Pre-sync duplicate shows (first-sync dedupe)
1. With sync OFF on both devices (Settings toggle), add the same show on
   both.
2. Turn sync ON on the Mac first, wait for upload, then ON on iPhone.
3. Expect exactly one copy of the show on both devices afterward, with any
   manual URLs from either device preserved.

## 8b. Simultaneous first sync (ongoing dedupe)
1. With sync OFF on both devices, add the same show on both.
2. Turn sync ON on BOTH devices at roughly the same moment, so each uploads
   its own copy before either has fetched the other's.
3. Expect exactly one copy of the show on both devices once they settle, with
   manual URLs from either device preserved. Both devices must keep the same
   copy: the one whose record name sorts first.
4. Relaunch both. Still one copy, no flip-flopping.

## 9. Quota exhaustion
1. On a test account with a nearly full 5GB plan (or fill it), import a
   large episode.
2. Expect: episode fully usable locally, Settings shows the storage-full
   notice, no error dialogs, no blocked editing/export.
3. Free space; expect the upload to complete eventually without user action.

## 10. No-account behavior
1. Sign out of iCloud on one device.
2. Expect: app works exactly as before sync existed; Settings shows the
   not-signed-in note; no prompts, no errors.

## 11. Fresh device restore
1. Delete the app from the iPhone, reinstall, launch.
2. Expect the full library (shows + episodes with chapters, artwork,
   transcripts, positions) to arrive without any user action.
