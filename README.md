<p align="center"><img src=".github/media/whk-ai-linestudio-banner.gif" alt="WHK AI LineStudio, AI line editor for Assetto Corsa" width="100%"></p>

# WHK AI LineStudio · Beta 1.0.0

Edit AI racing lines inside Assetto Corsa. Find where a car runs wide, redraw just that section and save a separate layout for comparison.

**For Windows PC · Offline sessions · English included · French available separately**

📖 **Interactive guide: [vincentchevalier44.github.io/WHK_AILineStudio](https://vincentchevalier44.github.io/WHK_AILineStudio/)** ([French version](https://vincentchevalier44.github.io/WHK_AILineStudio/?lang=fr))

## Install

1. Close Assetto Corsa. Download **WHK_AILineStudio-1.0.0-beta.zip** from the release assets. The automatically generated source archives are for developers.
2. Extract the ZIP into the `assettocorsa` game folder. Check that `apps/lua/WHK_AILineStudio/manifest.ini` is directly inside it, with no second app folder.
3. Enable Lua apps in [Custom Shaders Patch](https://acstuff.club/patch/). Start a single-player session and open **WHK AI LineStudio** in the app bar.
4. Open **Settings → Guide and support**. The build label should read **Beta 1.0.0**.

Assetto Corsa for PC and CSP with working Lua apps are required. [Content Manager](https://acstuff.club/app/) can launch the session. The ZIP can be extracted manually. The editor works without a GitHub login or an AdvancedIA installation.

<p align="center"><a href="https://www.patreon.com/cw/WHKRacing" target="_blank" rel="noopener noreferrer"><img src=".github/media/whk-ai-linestudio-patreon.gif" alt="Support WHK AI LineStudio on Patreon" width="70%"></a></p>

## First edit

1. In **Import**, pick the layout currently loaded in the game. Allow the initial analysis to finish. Review the backup status and keep your own backup of the track.
2. In **Diagnostic**, select a warning to locate it on the map. Review a proposed fix before applying it. You can undo the change.
3. In **Edit → Race**, select point-by-point drawing. Click the existing line to start, place points through the corner and finish on the line. Drag a point to adjust it. Scroll to zoom, hold Shift and scroll to rotate.
4. Enable **Road and kerbs** to inspect the physical surface. **Real view** photographs the active layout in tiles. Wait for the counter to finish. Use **Retry** if a tile is missing. In the 3D elevation view, drag with the middle mouse button to inspect bridges and slopes.
5. In **Save**, review the checks and choose **New layout** or **New circuit** with an unused name. A full track copy may require significant disk space. Load the copy in a new session and compare it with the original.

**File changes** — The initial write check uses an app-specific subfolder. Import may create reference files under `ai/WHK_AILineStudio/`. The advanced save modes **Overwrite the file** and **Version in this layout** can change the active layout. Check the destination before confirming.

## Pit lane and Safety Car

Use **Edit → Pits** to review pit entry, exit and limiter zones. Two clicks set a manual limiter interval. Drag the endpoints to refine it.

The optional AdvancedIA v2 bridge reports the Safety Car in an offline race. Add a dedicated AI to the grid and identify it in AdvancedIA. In **Edit → Grid → Pit capacity → Safety Car**, check the car number, model and phase before reserving a bay. A pit number and a car index can differ. The app proposes a bay only when the position matches a single pit. You can also select a bay manually.

AdvancedIA controls deployment. A saved bay marker alone cannot identify a live car. If the bridge is unavailable, run line tests with a grid that has no Safety Car.

## Languages

For French, put both `WHK_AILineStudio-fr-1.0.0.json` and `WHK_AILineStudio-fr-1.0.0.json.sha256` in `apps/lua/WHK_AILineStudio/languages/`. Create the folder if needed. Open **Settings → Languages → Rescan folder**, select **Install** and then **Use by default**. Older development builds may show **Update to v1.0.0**.

This build reads language packs locally. It makes no automatic update requests.

## Beta limitations

- The photographic map needs the active layout and compatible CSP capture functions. Terrain coverage and loading time vary by track and hardware. The 3D view shows line geometry and available track widths.
- Full-lap recording and the three-lap AI test need a closed course. Live spline tests also require eligible AI cars and permission from CSP.
- The CSP 0.2.11 SDK requires an original racing line for restoration. Live AI hints use the additional spline argument documented from CSP 0.3.0. See the [CSP Lua SDK](https://github.com/ac-custom-shaders-patch/acc-lua-sdk). Compatibility across all builds remains under evaluation.
- Some tracks have incomplete, encrypted or unusual data. If a check blocks saving, keep the original and report the track and layout.

## Report a problem

Include the app and CSP versions, track, layout, session type, number of AI cars and the steps to reproduce the issue. For a map problem, specify the layer and zoom level. **Settings → Guide and support → Copy performance report** copies a short report locally. It includes the last available editor FPS sample and separate Lua timings. These figures cannot isolate the app’s effect on game FPS.

Remove personal information from screenshots or logs before sharing. Keep original track, car and game files private.

## Credits

WHK Racing · Barlow, Barlow Condensed and JetBrains Mono are bundled with their SIL Open Font License notices in `assets/fonts/`. The release contains the editor and its runtime assets. It includes no game, circuit, vehicle or AdvancedIA files. The app already had its own ideal line: studying the open-source code of Track Line Editor by Rhino67 (MIT License) helped us improve its calculation (see `THIRD_PARTY_NOTICES.txt`). Thanks to him!
