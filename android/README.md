# Novrin Remote for Android

**Not finished.** The app opens and shows only its name. So far there is the project, the look (`ui/look`) and the codes,
proofs, addresses and links of pairing (`core/Pairing.kt`). What the app will do is in `../docs/design.md`.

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
