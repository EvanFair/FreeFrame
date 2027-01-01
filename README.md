# FreeFrame (beta 0.3)

An iPhone camera app that shoots open gate (the full 4:3 sensor) video and photos with 16:9 and 9:16 guides,
keeps takes inside the app, and lets you reframe, pick a look and export horizontal or vertical later.
The Xcode project and target are still called OpenGate; the app shows as FreeFrame on the phone.

## What's in this beta

- **Camera, iPhone style:** tap to focus and expose, then drag up or down to brighten or darken (the yellow sun).
  Touch and hold for AE/AF LOCK. Pinch to zoom, or tap .5, 1 and 2. Swipe sideways to switch between video and photo.
  Last take thumbnail bottom left, selfie camera bottom right. Volume buttons work as the shutter.
- **Cinema top bar (like Blackmagic Camera):** frame rate, shutter, ISO and white balance always showing. Tap one to change it.
  Shutter has a 180° button. Timecode runs while recording. Under it: the next clip name (A001C007), format and recording time left.
- **Controls row:** the chevron at the top left opens one row with torch or flash, look, exposure, focus, stabilisation or timer,
  screen tools (grid, level, histogram, zebras, focus peaking, sound meters) and an extra guide (1:1, 4:5 or 2.39:1).
- **Always on:** 16:9 and 9:16 guides (the one matching how you hold the phone is drawn stronger) and a level.
- **Looks:** our own looks modelled on well-known paid film and cinema finishes: Rec.709 Standard, Cinema Print, Daylight Cine,
  Tungsten Night, Portrait Colour, Muted Chrome, Rangefinder Colour, Classic Mono, Disposable and Instant Print.
  Shown live while shooting, plus import of your own .cube LUTs. Takes stay clean; the look is saved with each take
  and added when you export, so you can change it in the library.
- **Orientation:** each take records whether the phone was sideways or upright (motion sensors). The reframe screen
  opens on the matching shape, and a setting can save that shape straight to Photos.
- **Library:** every video and photo stays in the app (also visible in the Files app) with its clip name. Nothing goes to Photos until you export.
- **Reframe (like the Insta360 app):** the screen shows the finished 16:9 or 9:16 picture. Drag the picture to move the frame
  up, down, left or right and pinch to zoom. Add keyframes along the timeline and the frame glides between them on export.
  The Full 4:3 view shows the whole shot with the frame box on it. Export one shape or both, or save the full 4:3.

Later: multi-camera, lock screen camera button, subject tracking.

## Install on your iPhone from a Mac (free Apple ID)

1. On the Mac, install **Xcode** from the App Store. It's a big download, so start it early.
2. Open Xcode once and let it install its extra parts. Sign in: **Xcode > Settings > Accounts > +**, then your Apple ID.
3. Double-click `OpenGate.xcodeproj`.
4. Click **OpenGate** at the top of the left sidebar, then **Signing & Capabilities**. Set **Team** to your name (Personal Team).
   If it complains about the bundle identifier, change `com.evanfair.opengatecam` to something unique, like `com.evanfair.opengatecam2`.
5. Plug in the iPhone with a cable, unlock it, and tap **Trust** on the phone.
6. On the iPhone: **Settings > Privacy & Security > Developer Mode**, turn it on, restart, and confirm.
7. In Xcode, pick the iPhone in the device menu at the top, then press **Run** (the play button).
8. First launch only: on the iPhone go to **Settings > General > VPN & Device Management**, tap your Apple ID, tap **Trust**.
   Then open FreeFrame.

With a free Apple ID the app stops opening after 7 days. Plug in and press Run again to renew it.

## Cloud build

Every push builds the app on a GitHub macOS runner (`.github/workflows/build.yml`) with signing off,
and uploads an unsigned `OpenGate-unsigned.ipa` as a build artifact.
