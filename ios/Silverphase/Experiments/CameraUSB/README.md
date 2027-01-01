# USB camera import / 有线相机导入

Draft reference snapshot. Not compiled or exposed by Silverphase. The receiver and selection fixture are preserved. The shared legacy screen is intentionally not added to the app. Resume with real device recognition and original-file integrity, then connect the proven path to the shared gallery.

[Historical combined UI (read-only reference)](https://github.com/akinal5765-byte/Silverphase/blob/e8021f4c8940e1c34f5d037101abda7e4be0b9a8/ios/Silverphase/Sources/MobileTetherCapture.swift). The following notes describe that historical build, not a menu available in current builds.

## USB: browse the card or receive while shooting

1. On iOS/iPadOS, open Silverphase library → **Camera Import**, and choose
   a film. Use a USB data cable and a compatible camera's photo-transfer
   mode. For the Sony α7R V, choose **Image Transfer (MTP)**. Sony's guide
   specifies card slot 1 for this mode.
2. To import existing photos, tap **Browse Camera Card**, grant external
   camera access, and wait for the camera catalog. Scroll to request the
   camera's own thumbnails, select one or more photos, and tap **Import**.
   Only selected files are downloaded, one unchanged original at a time.
   Devices without thumbnail support still show filenames. Successful
   imports are marked for this session; failed files still on the card
   stay selected for retry. Close the card view to see the latest film
   preview and open it in the editor. The browser does not read ratings
   or protection, delete from the card, or control the shutter.
3. To capture and receive automatically, tap **Start USB Receive** instead.
   Wait for the ready state before shooting on the camera. Earlier card
   contents are enumerated but not imported. Only new image files from a
   camera that reports new shots in this mode are fetched.
4. Keep the app in the foreground; closing the browser, stopping, or
   going to the background ends the USB session. The current app-library
   copy can finish before closure. Card contents remain on the camera.
   Behavior depends on camera firmware, photo-transfer mode, cable and
   power. USB does not provide remote shutter or external live view.

[Sony α7R V USB mode and slot](https://helpguide.sony.net/ilc/2230/v1/en/contents/TP0002887823.html)

