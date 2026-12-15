- The Android APK runs its engines on nfcxx's mrbbc instead of the mruby VM (`./gradlew :app:assembleDebug
  -PrpgmakerMrbbc=true`, which CI builds). The XP / VX engine compiles a game's scripts on the device with arm64 builds
  of mrbc_rb and the mrbbc lowerer, packaged in the APK as native libraries.
