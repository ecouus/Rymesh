# Rymesh for Android

From the repository root, run `make android` to build `dist/Rymesh-Android.apk`.
The build bundles the Go console and Linux node executables. For development,
run `flutter analyze` and `flutter test` from this directory.

Use an isolated console for real HTTP and emulator integration tests. Pass a
fresh ticket for each emulator run. See the repository’s working notes for
build, install and emulator setup.
