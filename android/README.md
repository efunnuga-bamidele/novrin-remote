# Novrin Remote for Android

**Early version, never tried on a device.** The app pairs with computers and wakers (address and code, link, or QR code), lists them with their state,
renames, forgets and wakes them, and changes their address. It shows the screen of a computer and controls it: fingers (directly or as a touchpad), a mouse, a
hardware touchpad, a real keyboard, the on-screen keyboard, and a row of special keys. "More" has the choice of the
screen, the clipboard in both directions, Lock and Sleep. The design is in `../docs/design.md`.

Tried only in tests on a Mac (Robolectric, a host played by the test), never on a device: everything about seeing and
controlling, above all real on-screen keyboards, how much room they leave, Back while one is open, whether the bars of the
system stay hidden under a menu or a question, and very long texts in the clipboard.

- `ui/Typing.kt` sends keys and text no faster than a host takes them, and says so when text did not get there.
  `Session` does the same for what a dying line may have swallowed: nothing more is typed until people say OK.
- `ui/More.kt` is the only place that touches the phone's clipboard, only as plain text. Text that the computer sends
  without being asked waits in `SessionHolder` for a yes; the question shows only its length. It is never logged or saved.
- `core` has no Android in it: messages, codes, addresses. `net`: the line. `data`: what is kept. `model`: waking, the
  session, and `RemoteModel`, which holds what the screens show and works on without them.
- The state of a computer ("Ready", "Asleep or off", "Not reached") comes from `RemoteModel.watch`: every 10 seconds, only
  while the list is on the screen, a connection that checks the certificate and closes without a word.
- Android keeps no picture of the app for the list of recent apps. On Android 10 to 12 that also blocks your own screenshots.
- A link never pairs by itself: `RemoteModel.ask` only remembers it, and `LinkQuestion` asks.
- The tests draw every page and question into `app/build/outputs/roborazzi` (phone, large letters, tablet).

## Build it

You need Java 17 and the Android SDK with `platforms/android-35` and `build-tools/34.0.0`.

    export JAVA_HOME=<your Java 17>
    export ANDROID_HOME=<your Android SDK>
    ./gradlew testDebugUnitTest
    ./gradlew assembleDebug assembleRelease lintDebug

The version number comes from `../VERSION`. Gradle never downloads parts of the Android SDK here
(`android.builder.sdkDownload=false`): it stops and names what is missing.

## Signing

Without these variables `assembleRelease` makes an unsigned APK, which Android does not install:
`ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
Never put a key or a password in this folder.
