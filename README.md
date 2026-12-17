<div align="center">
  <img src="minecraft.svg" width="92" alt="McLanServer grass block">
  <h1>McLanServer</h1>
  <p>Run a Minecraft Java server on your Windows PC. Manage worlds, mods and backups from one local dashboard.</p>

[Windows releases](https://github.com/Aporis3674/McLanServer/releases) · [Builds](https://github.com/Aporis3674/McLanServer/actions/workflows/release.yml) · [Operating guide](README.txt) · [راهنمای فارسی](#فارسی)

</div>

![Right-to-left dashboard in the Berry theme](docs/home-fa.png)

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

## What you can do

- **Create** Vanilla, Fabric, Forge, NeoForge or Paper servers. Review compatible optimization mods before installation.
- **Discover** builds on Modrinth and CurseForge. Choose versions, review declared dependencies and compare client and server content. Some providers require an API key.
- **Manage worlds** with seeds, generator presets, imports, dimension tools and local recovery. Test destructive operations on a copy first.
- **Inspect performance** with recent logs, resource charts and optional sampling. Install LanDesk on compatible Paper servers for live player slots, terrain and per-world controls.
- **Personalize** theme, accent, scale, density, rounded corners and language. Open Appearance to switch between English, Persian, Russian, Simplified Chinese, German, Spanish and Turkish.

![Appearance drawer with Persian controls](docs/appearance-fa.png)

## Protect your server

The dashboard uses loopback. Keep the owner link private. Dashboard roles do not protect Windows files. Leave account verification enabled. Offline names can be impersonated and switching modes can change player UUIDs.

Stop the server and back up the full installation before upgrading. Extract a release into a new folder. Test with a **copy** of your server folder including server.json. Retain the old installation until you verify the world, mods and player data. Never publish API keys, raw logs, world files or personal settings.

If a download asks for a checksum, verify it against a trusted publisher digest. Cancel if uncertain. Declared compatibility checks cannot detect every runtime conflict.

## Release engineering

The [Windows workflow](.github/workflows/release.yml) validates PowerShell syntax, dashboard JavaScript, translation rows and bundled companion hashes. Roslyn compiles Desktop.cs on Windows with grass.ico. A manual run produces an artifact. Pushing a version tag publishes a prerelease with its SHA-256 digest after successful packaging. The Java companions are bundled with source and pinned hashes, not rebuilt by this workflow.

This preview is unsigned. A passing build is not a gameplay test. Some translations are machine-assisted. Report missing or awkward labels with the language, screen and original text. Leave server names, raw game logs, file paths and commands intact.

## فارسی

از بخش Releases فایل ZIP ویندوز را دریافت و کامل استخراج کنید. فایل McLanServer.exe را باز کنید و در Appearance زبان فارسی را انتخاب کنید. قلم وزیر همراه برنامه است. منوی تنظیمات از کنارهٔ صفحه باز می‌شود. برای برگشت به تنظیمات اولیه از «بازنشانی ظاهر» استفاده کنید.

پیش از ارتقا سرور را خاموش کنید و از پوشهٔ کامل آن کپی بگیرید. لینک مدیریت و کلیدهای دسترسی را برای دیگران نفرستید.

## Credits

Vazir is distributed under the [SIL Open Font License](Vazir-LICENSE.txt). See the [WebView2 license](WebView2-LICENSE.txt) and [operating guide](README.txt) for bundled components. Provider marks belong to their owners. Independent community project, not affiliated with Mojang or Microsoft.
