# FreeFrame (beta 0.2)

An iPhone camera app that shoots open gate (the full 4:3 sensor) video and photos with 16:9 and 9:16 guides,
keeps takes inside the app, and lets you reframe, pick a look and export horizontal or vertical later.
The Xcode project and target are still called OpenGate; the app shows as FreeFrame on the phone.

## What's in this beta

- **Camera:** video and photo modes, back camera (1× wide, 0.5× ultra wide) and selfie camera, the largest 4:3 format
  the encoder can handle, 16:9 and 9:16 guides always on (the one matching how you hold the phone is drawn stronger),
  tap to focus, focus/exposure lock, torch (video) or flash (photo), self-timer, level, volume buttons as shutter.
- **Manual controls:** one row of chips (AUTO, ISO, SHUTTER, WB, FOCUS, EV). Tap one for its slider. Yellow means set by hand.
  Shutter has a 180° button (1/48 at 24 fps, 1/60 at 30). White balance has presets.
- **Screen tools (Settings):** histogram, zebras (90/95/100%), focus peaking, grid, dim outside guides.
- **Looks:** Rec.709 Standard plus our own film looks (Rangefinder Colour, Rangefinder Mono, Disposable, Soft Print,
  Tungsten Night, Cine Teal, Faded 70s), shown live while shooting, and import of your own .cube LUTs.
  Takes stay clean; the look is saved with each take and added when you export, so you can change it in the library.
- **Orientation:** each take records whether the phone was sideways or upright (motion sensors). The reframe screen
  opens on the matching shape, and a setting can save that shape straight to Photos.
- **Library:** every video and photo stays in the app (also visible in the Files app). Nothing goes to Photos until you export.
- **Reframe:** pick 16:9 or 9:16, drag and pinch the frame, change the look, export one or both, or save the full 4:3.

Later: multi-camera, lock screen camera button, subject tracking, keyframes, audio meters.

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
