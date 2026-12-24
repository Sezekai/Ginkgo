# Ginkgo

A viewer for a large picture, GIF and video collection (C# WPF, Windows), with a phone app (Flutter, Android) that browses it
over the home WiFi.

## Install and update

- **Update:** press **Update** inside Ginkgo: the status bar's button or Settings › Version on the PC, More › Version on the
  phone. Tether can update it too. The PC version downloads, checks, swaps in and reopens; the phone opens Android's installer.
- **By hand (PC):** download `Ginkgo-vX.Y.Z-windows.zip` from [Releases](https://github.com/Sezekai/Ginkgo/releases/latest) and
  put its `Ginkgo\App` folder in place of the old `App` folder. Settings, the index and logs are in `%LOCALAPPDATA%\Ginkgo`, so
  nothing else changes.
- **By hand (phone):** open `Ginkgo-vX.Y.Z-android.apk` on the phone.

Updates follow the shared kit in `Sezekai/app-standards` (`updates/UPDATES.md`): `tools/updates/apply-update.ps1`,
`tools/updates/test-update.ps1`, `src/Ginkgo.Updates/AppUpdater.cs` and `phone/lib/core/app_updater.dart` are the kit's files,
unchanged.

`Ginkgo.exe --quit` closes a running Ginkgo the normal way (everything saved) and never opens a window.
