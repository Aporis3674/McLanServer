McLanServer 2.4.0 RC17 | Windows

Keep locales.json and the launcher files together when extracting the ZIP.
Open the palette in Chrome or Desktop to adjust theme, accent, scale,
corners, density, landscape and motion. The system reduced-motion setting
takes precedence. The dashboard uses no sound effects. Use Chrome.bat for
the live browser interface. A raw HTML file gives a design preview only.
In Console.bat choose option 7 for theme, density, motion and language.
The owner saves preferences to appearance.json in the launcher data folder.
Available languages include English, Persian (RTL), Russian, Simplified
Chinese, German, Spanish and Turkish. Some technical messages use English.
Main tasks run in the background. Open Settings > Task log for details.
The Windows title bar follows the theme where supported by DWM. The
Chrome title bar follows Chrome settings. WebView2 Runtime is required.

Project icons use provider CDNs when available. External image requests
reveal your IP to the host. Missing artwork falls back to local icons.
Local JAR/ZIP paths and raw file URLs may have no project metadata.
Manrope is bundled under the SIL OFL in Manrope-LICENSE.txt.
Vazir Variable 30.1.0 is bundled under the SIL OFL in Vazir-LICENSE.txt.
Provider glyphs from Simple Icons v13 (CC0), trademarks of their owners.
Keep the entire installation folder together. Try a copy before upgrading.
RC10 tests used Chromium and PowerShell 7 on Linux. Windows title bar
and WebView2 operation still need native Windows testing.


WORLD MANAGER
PowerShell: select the server > World Manager. Chrome and Desktop:
My servers > World Manager. Stop the server first, including any external
process using these worlds. Keep an independent backup of the entire server.
Test on copies before changing authentication, worlds or inventories.

Offline accounts (cracked) is opt-in. No means authenticated accounts only.
Yes disables online-mode and enforce-secure-profile. Use only on an isolated
trusted LAN. Names including operators can be spoofed. A whitelist cannot
authenticate offline players. Switching modes can change UUIDs, inventory,
OP and access records. No accounts or inventories are migrated. Choosing No
also enables secure profiles. Proxy servers may require different settings.

Create terrain: use a new name. Blank seed means random. Modern Java preset
support depends on version and installed packs. Void has no spawn platform.
Prepare a safe start before joining. SkyBlock needs an island map or generator.
Profiles change server properties on restart. Undo restores settings, not
terrain. Export creates a separate world ZIP including standard dimensions.

PAPER FEATURES (experimental, target Paper 1.20.4, Java 17)
Install/update LanDesk from World Manager. Choose Paper overrides per world,
one at a time. Restart. New extra worlds use wm_ names. Use simple ASCII
names. Do not mix with other world/inventory managers. Policies live in
world-manager/*.json. Undo reverts a policy file, not already saved world
data. Removing an override stops applying it. Reset persisted game rules
in game (including doDaylightCycle after fixed time). Check console errors.
Limits apply to new spawns in loaded areas. Counts can cost CPU. spawnPercent
is 0-100 and affects creature events including spawners. growth sets random
tick speed. time is in ticks. Border uses diameter. UUID lists restrict
extra world travel, not the primary world. They do not authenticate users.
Separate inventory switches player inventory slots on world change, not XP
or Ender Chest. Save plugins/LanDesk/items separately. World ZIPs exclude it.
Return players to the primary world before changing inventory separation.
Live map in Chrome/Desktop samples loaded surfaces. Red tiles indicate 20+
entities. Red X marks a reported last death within view. Yellow marks border.
Check hazards before teleporting. Surface clicks can land on the Nether roof.
Chunk generation pause lasts for this run. An in-flight chunk may finish.
Console examples (replace Alex and world name):
  landesk warp wm_survival Alex
  landesk map world_nether
  landesk pregen Alex 8
  landesk hold
  landesk continue
  landesk cancel

REGION RECOVERY
Coordinates are chunk indices, not blocks. Removing a chunk clears location
and timestamp entries in terrain, entity and POI files for regeneration on
next load. Builds in that chunk can be lost. Region restore replaces existing
matching region files from a server backup (32 x 32 chunks). External .mcc
and missing counterparts need manual recovery. Header checks cannot detect
all corruption. World backups do not cover every server or plugin file.

Validation: PowerShell 7, Chromium, simulated panel and synthetic region
files on Linux. Windows EXE and Paper plugin compiled. No gameplay or
native Windows validation. Use copies for testing.

RC8 CHANGES
- Match Forge and NeoForge startup arguments to the configured version.
- Lower initial heap allocation and avoid rereading unchanged dashboard logs.
- Stage backup archives and player restores before committing changes.
- Preserve unmanaged backup ZIPs during automatic cleanup.
- Report abnormal exits even after a stop request.

Additional checks used generated player data, malformed stats, simulated
memory failure and role restrictions. Vanilla 1.20.1 ran with --help only.
Test a copy of your world first. Keep an independent backup.

THREE START MODES
Extract the entire ZIP into a writable Windows folder. Keep the DLL files
and scripts next to the executable. Start start-MinecraftServer.bat to choose:
1  Console.bat       Interactive PowerShell menus. Supports file arguments.
2  Chrome.bat        Local dashboard in Google Chrome. Keep the terminal open.
3  McLanServer.exe   Dedicated Windows x64 window using the WebView2 Runtime.
Each launcher can also be opened directly. All three use the same servers,
config and backups in this installation. Exit one before opening another.
The lock is released on process exit. Do not remove the lock while running.

The unsigned Desktop app uses .NET Framework 4.8, Microsoft Edge WebView2
Evergreen Runtime x64 and PowerShell 7 or Windows PowerShell 5.1. Chrome
is not required for Desktop. Microsoft WebView2 SDK 1.0.2903.40 libraries
are bundled with the license. The full WebView2 Runtime is not bundled.
Official runtime: https://developer.microsoft.com/microsoft-edge/webview2/
Desktop uses the same local-only PowerShell service as Chrome. Stop the
server and use Exit when finished. Local dashboard preferences may differ
across browser profiles. The console uses text menus and does not display
charts, skins or live dashboard widgets.

SERVER CARE
Chrome/Desktop: My servers > Server care.
PowerShell: choose a server > Server tools > Server care.
- Health and preflight: RAM, free disk, port, Java version, launcher JAR
  or Forge arguments, EULA status and recognized mod conflicts. Check the
  report before launch. The runner checks again after Java selection.
- Auto Repair: confirm first. Stages the same Minecraft version, checks
  the new core files, then swaps them. Prior files remain in old-server.
  Paper can change build. Fabric/Forge/NeoForge reuse the recorded loader
  version. Third-party installers may require a checksum or trust decision.
  Restore missing server.properties from settings history when available.
  This does not rebuild damaged world data or replace arbitrary mods.
- Smart RAM: heuristic based on max players, JAR counts and memory available
  when read. Does not benchmark the workload or change the heap at runtime.
- Performance / Balanced / Quality set view and supported simulation
  distances. Undo restores RAM and server.properties from a selected
  snapshot, not world changes or mods. Keep settings-history private.
- Dependency map shows declared metadata. Unrecognized or embedded
  dependencies can be missing. Console mode uses a text table.
- Safe Mode launches a fresh, separate Safe-* copy on 127.0.0.1:25597
  with no mods or plugins, using your installed loader. It does not isolate
  malicious code. No original world or player data is copied.

VALIDATION
Tests on Linux with PowerShell 7 and Chromium used a simulated game process,
fixture JARs and worlds. A damaged test Vanilla 1.20.1 JAR was replaced by
the official download and verified by SHA-1. The Windows GUI compiled as
an x64 Windows executable. Windows, actual gameplay, the WebView2 window,
Chrome invocation and PowerShell 5.1 still require testing. Desktop source
is provided in source/Desktop.cs. Build as .NET Framework 4.8 x64 WinExe
with Microsoft.Web.WebView2.Core, Microsoft.Web.WebView2.WinForms,
System.Drawing, System and System.Windows.Forms references.

QUICK GUIDE
Keep the launcher in its own folder. Put stopped copies of servers under
servers/<name>/ with their original server.json. Back up originals first.
Use the dashboard for the new features. Avoid a second launcher on the
same server. Close the browser tab only after saving edits.

MY SERVERS
Worlds: select, generate, export or import a ZIP. A selected new name is
generated on next boot. Each server runs one primary world at a time.
Set a generation seed before generation. /seed reads an existing world.
Export writes to exports/. Use trusted ZIPs only. Exported worlds include
player data. Dimension reset moves DIM-1 or DIM1 (or Paper's separate
world folders) into retired-dimensions/. Custom layouts need manual care.
Files: browse local folders, copy to exports or archive nested configs.
Edit UTF-8 configs up to 42,000 characters with highlighted preview.
Previous versions go to file-history. JSON is parsed before saving.
Offline players: entries depend on usercache.json. Playtime uses vanilla
stats. Join timestamps are recorded by LanDesk after installation.
Whitelist changes take effect after starting the server.

PAPER BRIDGE AND PERFORMANCE
My servers > Performance > Install LanDesk puts LanDesk.jar in plugins/
after confirmation. Use Paper 1.20.4 or compatible, then start the server.
Select a live player under Players & permissions. Inspect changes the
shared focus. The plugin exports a local snapshot every two seconds.
It adds ping, playtime, exact food, HP and level controls, 41 inventory
and 27 Ender Chest slots, temporary restrictions with expiry and reason,
a sampled 128 x 128 terrain view and nearby chunk generation. Slot writes
replace whole items including metadata. Blank item ID clears the slot.
Set HP accepts positive integers up to the player's maximum. Setting food
resets saturation. To lift a timed restriction early use landesk resume UUID.
World controls use server commands. Game rule names depend on version.
The map and counts refresh about every ten seconds. Dark tiles are unloaded.
The map centers on the focused player or world spawn. TPS is a one-minute
average. Profiler: enable under Performance before starting any supported
JVM (Java 8+). This optional agent samples the server thread 10x/sec and
reports the first matched mod or plugin per runnable sample. Idle samples,
obscured class sources, remapped code and asynchronous work may not match.
Samples are leads, not proof of lag. Check performance with profiling off.
Session history is limited to 3,600 samples while the live panel is open.
Export it as CSV. CPU over 90%, low free space, high memory relative to the
heap budget or low tick performance produce alerts. RSS includes native RAM.
LanDesk is a Bukkit plugin built for the Paper API, not a Fabric/Forge mod.
Other loaders keep console commands and log parsing. They do not gain
LanDesk-only metrics or precise slot and attribute controls.

LOCAL ROLES AND CONSOLE
Owner is the startup link. Access roles issues one temporary link per
role for this computer. Reissuing rotates the selected token. Revoke both
or exit to invalidate them. Use separate browser profiles on a trusted PC.
Roles restrict dashboard requests, not Windows file access or game OPs.
Moderator: list, basic English say messages, weather, time. Admin also has
whitelist add/remove/list, player-to-player teleport, mode and bridge
view/HP/food/level. Owner has full console, files and server actions.
Do not give other people access to the owner terminal. Only trust plugins
that preserve normal commands. Browser favorites are stored locally.
Up/Down recalls commands. Tab completes a known command. Set one pending
command per running process with a delay of 1 to 86,400 seconds. A new
timer replaces it. Closing the server discards it. Keep commands private.
The console keeps up to 2,000 observed lines and displays the latest 350.
Bursts between log polls may be missed. Save log exports the local buffer.
Opt-in player portraits send names to mc-heads.net. Catalog artwork loads
from provider CDNs. No player skin requests are made by default.

ADD-ONS
Workshop covers mods in custom servers and ready-made packs. Scan flags
embedded scripts, native files, agent manifests, unsafe paths and oversized
content. False positives and missed threats are possible. Use trusted JARs.
The Modrinth hash lookup supports bulk updates, candidate builds and player
pack exports. Compare reads a local client mods folder. Differences include
legitimate side-only files. Export writes an .mrpack with known download
references, not private server data or configuration. Check skipped files.
Pack release checks need tracked provider IDs. Older and local packs can
use Browse other modpack releases. Install releases side by side, then
start a previous instance to roll back. Disabled packs cannot launch.
Per-file rollback restores the old bytes using the selected current name.
Crash isolation creates a test instance on localhost port 25596 with fresh
world and selected subset. Test manually, repeat on the failing half and
check dependencies. Never test untrusted JARs. This is not a security sandbox.
Search cards show provider metadata and ratings only if supplied.

BACKUPS
Backups > Schedule / verify / recover controls interval (default off),
verification and player recovery. Live backup requests save-off and
save-all flush, waits for standard English save feedback, copies worlds,
then requests save-on in a finally block. Leave automatic saving on.
Avoid forced shutdown. If interrupted, check save-on and save-all flush.
Nonstandard output can skip backups. Player/plugin writes can continue
during a copy. Keep stopped-server backups before major changes.
Checks read entries, inspect level.dat headers and compare SHA-256 when
available. Missing digests on older ZIPs limit verification. A digest
cannot guarantee playable regions. Recovery by UUID replaces available
playerdata, stats and advancements. Keep a separate copy before recovery.
Dashboard world changes, selected edits and mod switches make safety copies.
Raw commands, live slot changes and external file changes are not covered.

BUILD AND TEST NOTES
LanDesk.java compiled with Eclipse ECJ 3.37 for Java 17 using Purpur's
Paper-compatible 1.20.4 API and dependencies. plugin.yml is at the plugin
JAR root. Sample.java targets Java 8 with Premain-Class sample.Sample.
Companion checksums are embedded in the PowerShell scripts. Rebuilding
requires updating the corresponding SHA-256 values.
Tested on Linux with PowerShell 7, Chromium, simulated console and plugin
snapshots, test JARs and generated worlds. Real Windows and Minecraft
sessions, third-party plugin compatibility, catalog installations and
full modpack updates have not been verified for this release.

DASHBOARD
Choose Chrome or Desktop to use the graphical dashboard.
Keep the Chrome launcher terminal open. The dashboard runs only on this computer.
In Chrome, if the tab closes, reopen the full address shown in the PowerShell window.
Keep that address private. Do not open dashboard.html directly.
Only one task runs at a time. Click Active task or Server running to return
to a minimized task. Stop server requests a graceful shutdown. Wait for the
process to finish before using Exit. Closing the terminal can interrupt work.
The launcher times out after five minutes without a connected tab while idle.
Only servers launched from this dashboard have live status and controls.
The live console displays recent lines from logs/latest.log when available.
Use Console.bat for the original interactive console and Java commands.
Avoid running both interfaces on the same server at the same time.
Use My servers to access settings and tools. Add-ons includes conflict checks.
Lists with more than six entries have a filter for the currently visible list.
The Task log below a list shows recent messages. Close returns from a menu.
Closing a form cancels the current task. Changes already made may remain.

LIVE ADMIN / Java Edition
Start a server and open Live console. Use Players > List, select or type a
username and click Inspect. Refresh after changes. Inventory is read-only without LanDesk.
Owner commands use the server console with full privileges. Never share
the launcher URL. OP grants persistent operator rights. De-op removes them.
Only run trusted commands. Player data and inventory may appear in server
logs and operator feedback. Keep logs private. No RCON port is needed.
Player cards parse standard English Java log output. Custom log formats,
plugins and newer data schemas may change results. Check the console for
errors. "Sent" confirms queuing only. Use Java 1.19.4+ for /damage.
Healing, saturation and hunger use vanilla effects. Actual changes vary
with game mode, saturation, difficulty, health limits and server rules.
Hunger can replace an existing Hunger effect. Damage can kill.
Tested with a simulated console, not a live Minecraft world.

CREATE A SERVER
Choose a loader and Minecraft version. Answer yes or y to the optimization
question. Choose No to leave this feature off. A modpack supplies its own
Minecraft version. The Fabric API question is separate.
For Fabric, Forge and NeoForge, the launcher checks Lithium, FerriteCore and
ModernFix on Modrinth. It installs stable JARs matching the game and loader,
checks SHA1, skips unknown server support and client-required builds, and
processes required dependencies. Automatic installs skip optional dependencies.
If a project fails or has no match, read the skip message. Other projects may
still install. This checks published metadata, not every possible interaction.
Vanilla, Paper and Vanilla data pack servers do not load these mods. With yes,
view distance is capped at 8 and simulation distance at 6 where supported.
For best results compare performance with a copy of your own world.

MOD MANAGEMENT
Search filters persist. Show all enables manual override for unknown metadata
only. Known mismatches remain blocked. Queue removal and install are at the
end of the results. Lists are sorted per page. Modrinth and CurseForge version
lists use a short cache. The first large list may still take time.
Verified single downloads with SHA1 can resume on the next request if the
server supports byte ranges and the partial file remains in cache.
Use Pause in the dashboard during a single-file transfer.
Console only: P pauses, Esc cancels. Parallel packs differ.
Server tools can rescan JARs, check dependencies, select Java and set an
optional Windows CPU cap. CPU/RAM can be shown in the server console title.
The separate error viewer is optional. Restricted Windows jobs or policies
may prevent CPU caps. Check the console for warnings.
Some legacy mods lack recognized descriptors. Check warnings for bundled
libraries. The launcher cannot resolve every cross-provider conflict.
Use the full verification tool after manually replacing mods.
Backup restore requires matching current world folders and readable compressed
level.dat headers. This cannot guarantee that every region file is intact.
Do not share launcher settings, API keys, raw logs or world data.

Tested with PowerShell 7 and Chromium on Linux using test data and a
simulated server process. Windows console, Windows CPU enforcement,
live CurseForge and actual Minecraft server gameplay were not verified.

RESOLVE CONFLICTS
Stop your server and keep a separate world backup. Select your server, then
Server tools > Resolve conflicts. Check the filenames and required range.
You can disable one chosen JAR, replace it with a compatible release or
restore it from mods-disabled after rechecking. Disabling content mods may
remove blocks and items when the world next loads. Check dependencies again.
The launcher checks common numeric version ranges, Fabric breaks/depends
and Forge/NeoForge mod dependencies. Recommendations, unknown ranges,
unrecognized requirements and possible bundled dependencies are warnings.
Runtime mixins and undeclared interactions still require testing.

Desktop recovery (RC16)
If WebView2 exits, wait a few seconds or run McLanServer.exe again from the same directory and Windows account. Keep the PowerShell dashboard and Java running. Recovery requires the RC17 dashboard and EXE together.
\nWebView2 stays closed after End Task until you click the recovery message or reopen the EXE. Minimize for four seconds to request suspension. Chromium uses multiple helper processes even for one window.\n
RC17 interface
New server and server management use full-window pages. The server picker is followed by the Minecraft version. Use Import server folder to copy an existing server into the library. Download progress has Cancel download. The splash uses app-icon.png; keep this file beside McLanServer.exe.
