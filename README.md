<div align="center">
  <img src="minecraft.svg" width="92" alt="McLanServer grass block">
  <h1>McLanServer</h1>
  <p>Run a Minecraft Java server on your Windows PC. Manage worlds, mods and backups from one local dashboard.</p>

[Windows releases](https://github.com/Aporis3674/McLanServer/releases) · [Builds](https://github.com/Aporis3674/McLanServer/actions/workflows/release.yml) · [Operating guide](README.txt) · [راهنمای فارسی](#فارسی)

</div>

![McLanServer dashboard showing the sunset landscape and quick start](docs/home.png)

## Start playing

1. Download **McLanServer-windows-x64.zip** and **SHA256SUMS.txt** from the same release. The GitHub source archive does not include the desktop executable.
2. Run `Get-FileHash .\McLanServer-windows-x64.zip -Algorithm SHA256` in PowerShell. Compare the result with SHA256SUMS.txt.
3. Extract the entire ZIP into a writable folder. Keep the scripts, WebView2 libraries and locales.json together.
4. Open **start-MinecraftServer.bat**, pick an interface and choose **New server**. Select a loader and Minecraft version. Review the Minecraft EULA before accepting.
5. Start the server from **My servers**. Join from Minecraft Java on the same network using the address and port displayed by the launcher.

| Entry point | Best for | Requirements |
| --- | --- | --- |
| McLanServer.exe | Dedicated desktop window | Windows x64, .NET Framework 4.8 and [WebView2](https://developer.microsoft.com/microsoft-edge/webview2/) |
| Chrome.bat | Browser dashboard | Google Chrome and the launcher terminal left open |
| Console.bat | Keyboard-driven menus | PowerShell 7 recommended |

All three use PowerShell and the same installation data. Run one at a time. Use a Java runtime compatible with your Minecraft version. Java 21 is typical for 1.21.1. Use **Stop server** and wait for shutdown before exiting.

## 2.4.1

- Every Minecraft release in the picker has a grass block. The dashboard bundles offline icons for headings, menus, management cards and live console groups. See [icon credits](ICONS.txt) for the artwork sources and licenses.
- Search with Latin, Persian or Arabic digits. Exact versions appear first. Press Down then Enter to select the first match. The counter shows matching and total versions.
- Fixed full-window pages at different interface scales. **Manage** now opens while the selected server is running. Stop and restart check the server instance again before acting.
- **Import files or a folder** opens the existing content importer. **More server options** restores access to upgrade, automatic restart and other advanced tools.
- The download log now includes Cancel. Cancelling prevents retrying the same transfer.

## RC17 changes

- Server creation and management now use pages across the desktop window. The new flow highlights the server platform and Minecraft version, while management has illustrated actions for play, stop, restart, worlds, add-ons, files, performance, backups and care.
- Existing server folders can be imported as copies. The source is left intact and an existing destination is never overwritten. Review imported versions and JARs before starting.
- Active downloads have a cancel button. Stopping or restarting a running server uses a button confirmation; server deletion no longer requires typing its name.
- The splash and taskbar icons share a new pixel grass block. The desktop title is Mc lan server. Several Persian labels have been shortened, including وانیلا for Vanilla.

## What you can do

- **Create** Vanilla, Fabric, Forge, NeoForge or Paper servers. Review compatible optimization mods before installation.
- **Discover** builds on Modrinth and CurseForge. Choose versions, review declared dependencies and compare client and server content. Some providers require an API key.
- **Manage worlds** with seeds, generator presets, imports, dimension tools and local recovery. Test destructive operations on a copy first.
- **Inspect performance** with recent logs, resource charts and optional sampling. Install LanDesk on compatible Paper servers for live player slots, terrain and per-world controls.

## Make it yours

The desktop and Chrome share the same interface. Use the **palette** at the top to open **Appearance**. Pick one of eight themes, choose a custom accent and adjust scale, corner radius and compact mode. The landscape controls switch between sunset, daylight and night. Full motion animates the water, chimney smoke and lights. Reduced motion keeps short fades. Off disables transitions. The dashboard respects the system reduced-motion preference. The new interface has no sound effects.

- **Settings** opens the menu for launcher preferences, access roles, cache, refresh and exit. During a download you can use the inline pause or cancel button or open **Task log**. Questions and errors still open when they need input.
- **My servers**, **Add-ons** and **Backups** share a filter when you have multiple servers. Search by name, loader, version or port. The filtered actions still target the original server.
- **Console.bat** uses a numbered menu with arrow keys, Home, End, Page Up, Page Down, Enter and Esc. Choose **7 · Appearance** to change the theme, compact mode, motion or language. Text terminals use the closest console colors. Narrow or redirected terminals use a simple numbered list.
- **Language** supports English, Persian, Russian, Simplified Chinese, German, Spanish and Turkish. Opening the dashboard via **Chrome.bat** loads the translation catalog and connects to the local launcher. Opening the raw HTML gives an English design preview only.

The owner's settings are stored in `appearance.json` in the launcher data folder. Switch interfaces by exiting the current launcher first. You can copy this file when upgrading to another folder. **Reset appearance** restores the default English interface, Grove colors and sunset landscape.

![Appearance drawer with Persian controls](docs/appearance-fa.png)

## Protect your server

The dashboard uses loopback. Keep the owner link private. Dashboard roles do not protect Windows files. Leave account verification enabled. Offline names can be impersonated and switching modes can change player UUIDs.

Stop the server and back up the full installation before upgrading. Extract a release into a new folder. Test with a **copy** of your server folder including server.json. Retain the old installation until you verify the world, mods and player data. Never publish API keys, raw logs, world files or personal settings.

If a download asks for a checksum, verify it against a trusted publisher digest. Cancel if uncertain. Declared compatibility checks cannot detect every runtime conflict.

## Release engineering

The [Windows workflow](.github/workflows/release.yml) validates PowerShell syntax, dashboard JavaScript, translation rows and bundled companion hashes. Roslyn compiles Desktop.cs on Windows with grass.ico. A manual run produces an artifact. Pushing a version tag publishes a prerelease with its SHA-256 digest after successful packaging. The Java companions are bundled with source and pinned hashes, not rebuilt by this workflow.

This preview is unsigned. Test a copy of your world before using the release for regular play. Some translations are machine-assisted. Report missing or awkward labels with the language, screen and original text. Leave server names, raw game logs, file paths and commands intact.

## فارسی

فایل ZIP ویندوز را از بخش Releases بگیرید و همهٔ فایل‌ها را در یک پوشه استخراج کنید. برای برنامهٔ ویندوز از `McLanServer.exe`، برای مرورگر از `Chrome.bat` و برای پاورشل از `Console.bat` استفاده کنید.

در برنامه و مرورگر روی آیکون پالت در نوار بالا بزنید و در بخش **Appearance** زبان فارسی را انتخاب کنید. در همین پنل، رنگ، اندازه، گوشه‌ها، منظره و میزان حرکت را تنظیم کنید. در پاورشل، گزینهٔ ۷ منوی اصلی زبان، پوسته، حرکت و چیدمان فشرده را تغییر می‌دهد. برنامه تنظیمات را در `appearance.json` ذخیره می‌کند.

![صفحهٔ اصلی راست‌به‌چپ با قلم وزیر](docs/home-fa.png)

پیش از ارتقا سرور را خاموش کنید و از پوشهٔ کامل آن کپی بگیرید. لینک مدیریت و کلیدهای دسترسی را برای دیگران نفرستید.

## Credits

The dashboard embeds [Vazir](Vazir-LICENSE.txt) and [Manrope](Manrope-LICENSE.txt) under the SIL Open Font License. See the [WebView2 license](WebView2-LICENSE.txt) and [operating guide](README.txt) for bundled components. Provider marks belong to their owners. Independent community project, not affiliated with Mojang or Microsoft.

### Server icons in Desktop and Chrome

With the launcher idle, select the picture beside the server name. Pick a preset or upload a PNG, JPEG or WebP up to 5 MB. The dashboard crops the center to 64 × 64 and stores it in server.json. Automatic restores the pack artwork, local server-icon.png or loader logo in that order. This changes launcher artwork only. Older tracked packs can fetch artwork from Modrinth or CurseForge (saved API key required for CurseForge). Requests to image hosts disclose your IP.

Loader artwork comes from [Fabric](https://fabricmc.net/assets/logo.png), [NeoForged](https://neoforged.net/img/authors/neoforged.png) and [MinecraftForge](https://github.com/MinecraftForge). Marks belong to their owners.
