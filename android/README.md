# Novrin Remote for Android

**Not finished.** The app pairs with computers and wakers (address and code, link, or QR code), lists, renames, forgets
and wakes them. Seeing and controlling a computer is not there yet: `ui/SessionPage.kt` only says so. What the app will
do is in `../docs/design.md`.

- `core` has no Android in it: messages, codes, addresses. `net`: the line. `data`: what is kept. `model`: waking, the
  session, and `RemoteModel`, which holds what the screens show and works on without them.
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
