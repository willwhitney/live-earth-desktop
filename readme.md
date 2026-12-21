# Live Earth Desktop

A small Swift command-line tool that sets your Mac wallpaper to satellite imagery. Choose **GOES-East** for the Americas, **GOES-West** for the Pacific, **GOES West Coast** or **GOES California** for regional weather, or **Sentinel-2** for a closer view of San Francisco Bay or the Monterey Peninsula. All presets have enough source detail for a 5120 × 2880 Studio Display XDR.

![GOES-East wallpaper rendered by Live Earth Desktop](goes-east-preview.jpg)

GeoColor imagery by CIRA/NOAA. [GOES-East](https://www.star.nesdis.noaa.gov/GOES/fulldisk.php?sat=G19) and [GOES-West](https://www.star.nesdis.noaa.gov/GOES/fulldisk.php?sat=G18) combine daylight imagery with infrared observations at night. City lights come from a static reference layer. Publication can lag capture by several minutes.

## Try it

Requires macOS 13 or later and a Swift 6 toolchain to build. Run these commands from the repository in your normal macOS login session. No third-party packages are required.

Preview the Pacific view without changing your wallpaper or installing anything.

```sh
swift run -c release live-earth preview --source goes-west
```

This writes or replaces `live-earth-preview.jpg` using the main display's proportions and a minimum long edge of 5120 pixels. To preview at a specific size without the menu bar inset, use `--size 5120x2880 --output pacific.jpg`. The West Coast and California crops have fixed dimensions.

## GOES True Color

Add `-truecolor` to any GOES preset to see the sunlit Earth without borders, city lights, or nighttime infrared imagery. The night side is dark. A regional view can turn almost entirely black overnight.

![GOES-East daylight composite over the Americas](goes-east-truecolor-preview.jpg)

![GOES-West daylight composite as the sun sets over California](goes-west-california-truecolor-preview.jpg)

GOES imagery from NOAA via [CIRA SLIDER](https://slider.cira.colostate.edu/). Both examples show December 20, 2026, Pacific time.

```sh
swift run -c release live-earth preview --source goes-east-truecolor --output americas.jpg
swift run -c release live-earth preview --source goes-west-truecolor --output pacific.jpg
swift run -c release live-earth preview --source goes-west-coast-truecolor --output coast.png
swift run -c release live-earth preview --source goes-west-california-truecolor --output california.png
```

Live Earth finds the newest scan shared by the blue, red, and near-infrared bands. GOES has no green sensor, so the renderer estimates green using [Unidata’s True Color weights](https://unidata.github.io/python-gallery/examples/mapping_GOES16_TrueColor.html) on CIRA’s display-ready imagery.

The globe uses a 5424 × 5424 grid. The two regional views keep the same framing as the GeoColor crops and use the red band at its native 21,696 × 21,696 resolution. The renderer aligns the coarser blue and near-infrared bands to that grid. Each new scan requires multiple tile downloads and can use tens of megabytes. Unchanged scans reuse the saved wallpaper.

## San Francisco with automatic switching

Use `sf-best` for a close view of San Francisco after a recent Sentinel-2 pass and a live regional view between passes.

```sh
swift run -c release live-earth preview --source sf-best --output sf-best.png
swift run -c release live-earth update --source sf-best
swift run -c release live-earth install --source sf-best
```

The installed preset checks every ten minutes. It uses `sentinel` when a complete San Francisco scene was captured within the past 24 hours, regardless of cloud cover. The window starts at satellite capture time. Downloading or reusing an image doesn’t reset it. If Sentinel is unavailable, a cached qualifying image can still be used until it expires. Otherwise the preset uses `goes-west-california`.

For the same 24-hour rule with a daylight-only California fallback, use `sf-best-truecolor`. The Sentinel rendering stays the same.

```sh
swift run -c release live-earth install --source sf-best-truecolor
```

The preview prints which source it selected and always writes a 5120 × 2880 PNG. Desktop updates use the selected preset’s usual framing on each display.

## GOES-West at native resolution

### California

![California and the eastern Pacific from GOES-West](goes-west-california-preview.jpg)

GeoColor imagery by CIRA/NOAA. This **5120 × 2880** crop is centered on San Francisco. It maps one source pixel to one display pixel on a 5K screen. On a 3024 × 1964 laptop, Fill Screen clips the sides for approximately the same view as a 1.5× zoom out from native resolution.

```sh
swift run -c release live-earth preview --source goes-west-california
swift run -c release live-earth update --source goes-west-california
swift run -c release live-earth install --source goes-west-california
```

### West Coast

```sh
swift run -c release live-earth preview --source goes-west-coast
swift run -c release live-earth update --source goes-west-coast
swift run -c release live-earth install --source goes-west-coast
```

This wider **6804 × 4419** crop is centered slightly southwest of San Francisco to keep Earth in all four corners.

### How the crops work

Both presets use NOAA's [21,696 × 21,696 GOES-West GeoColor JPEG](https://cdn.star.nesdis.noaa.gov/GOES18/ABI/FD/GEOCOLOR/21696x21696.jpg). Measured from the upper left, California starts at pixel (10,709, 1,990) and West Coast at (9,580, 1,694). Downloads can exceed 50 MB per frame.

The preview writes `live-earth-preview.png`. Use `update` for a one-time wallpaper change or `install` to refresh every ten minutes.

The tool saves the decoded pixels directly as a lossless PNG without resizing, padding, or JPEG recompression. All screens share that file. macOS scales it to fill each screen and may clip the edges on displays with a different aspect ratio. Omit `--size` and use a `.png` filename for custom output.

## Sentinel-2

### San Francisco

![San Francisco, the Golden Gate and Oakland on December 14, 2026](sentinel-preview.jpg)

Contains modified Copernicus Sentinel data 2026. The example uses the December 14 Sentinel-2B acquisition from [Element 84's public archive on AWS](https://registry.opendata.aws/sentinel-2-l2a-cogs/).

```sh
swift run -c release live-earth preview --source sentinel --output sf.jpg
swift run -c release live-earth update --source sentinel
swift run -c release live-earth install --source sentinel
```

### Pacific Grove and Monterey

![Pacific Grove, Monterey and Carmel Bay on December 14, 2026](sentinel-monterey-preview.jpg)

Contains modified Copernicus Sentinel data 2026. This view joins tiles `10SEF` and `10SFF` from the same satellite pass, with the Monterey Peninsula near the center.

```sh
swift run -c release live-earth preview --source sentinel-monterey --size 5120x2880 --output monterey.jpg
swift run -c release live-earth update --source sentinel-monterey
swift run -c release live-earth install --source sentinel-monterey
```

### How the views are rendered

Both Sentinel presets and the Sentinel view in `sf-best` use the 16-bit Level-2A surface reflectance bands for red (B04), green (B03), and blue (B02). The renderer follows [Copernicus Browser’s optimized True Color algorithm](https://custom-scripts.sentinel-hub.com/sentinel-2/l2a_optimized/). It compresses bright highlights before converting to 8-bit sRGB, preserving detail in clouds that can appear solid white in the pre-rendered true-color image.

Only the required sections of each band and the classification mask are downloaded. Fetching three bands uses more bandwidth for each new scene. Unchanged scenes reuse the existing wallpaper.

### How the views update

For either preset, `preview` saves an image and prints the capture time in UTC, `update` changes the wallpaper once, and `install` enables automatic updates. No account or API key is needed.

Each view starts with a 51.2 km square at 10 meters per pixel, providing 5120 × 5120 native pixels. A landscape Studio Display XDR shows 51.2 × 28.8 km. The tool checks Earth Search every six hours. Actual passes are typically several days apart.

The tool checks the latest catalog results, newest first, requesting 12 scenes for San Francisco (tile `10SEG`) or 24 for Monterey (two tiles per pass). It uses the newest complete scene, even if clouds cover the entire view. The [Sentinel-2 classification mask](https://sentiwiki.copernicus.eu/web/s2-processing) is used only to reject scenes with missing, saturated, or defective pixels in the 51.2 km square. If no newer complete scene is available, the previous wallpaper stays in place.

## Install

To start automatic updates with the Americas view, run

```sh
swift run -c release live-earth install
```

To switch to the Pacific or update the installed binary after changing the code, repeat the install command with your desired source.

```sh
swift run -c release live-earth install --source goes-west
```

Installation registers a per-user LaunchAgent with macOS. It runs the updater immediately, at login, and every ten minutes for GOES and `sf-best`, or at midnight, 6 am, noon and 6 pm local time for Sentinel-2. If the Mac sleeps through a scheduled check, macOS runs it once on wake.

Each run updates every regular desktop Space on each connected display, including inactive desktops, then exits. Live Earth also updates the leftmost Space if it contains a full-screen app. This lets macOS refresh the display and system wallpaper defaults, which can affect the Lock Screen. Other full-screen apps are skipped. You don’t need to enable **Show on all Spaces**.

Live Earth loads two private macOS frameworks, SkyLight and WallpaperServices, at runtime. If macOS changes these interfaces or a display’s Spaces can’t be updated, Live Earth falls back to the public AppKit API for the visible desktop on that display. No process watches for Space changes or restarts WallpaperAgent. New desktops and newly connected displays pick up the wallpaper on the next successful update, even when the satellite image is unchanged.

The installed copy runs independently of this checkout. Run `install` again with your chosen source to pick up changes to the code.

To change the wallpaper just once without changing the schedule, run

```sh
swift run -c release live-earth update --source goes-east
```

The default for each command is `goes-east`. An installed agent will return to its configured source at the next scheduled update.

## Uninstall

```sh
swift run -c release live-earth uninstall
```

This stops the agent and removes its plist and installed executable. The last wallpaper and local images remain available. To restore an earlier wallpaper, choose it in System Settings.

## How it works

- The two GeoColor full-globe presets downsample NOAA's 10,848 × 10,848 GeoColor JPEG for the display. This version places a small timestamp in the black margin and leaves the entire globe visible. Conditional requests avoid downloading the same frame twice. New frames can be 10–20 MB each, so continuous use can consume several GB per day.
- ImageIO and Core Graphics fit the globe into a black canvas for each distinct screen layout, accounting for the top menu bar and display cutout. A failed download or invalid image leaves the desktop unchanged.
- Each automatic render preserves the display aspect ratio and menu bar proportions. The West Coast preset always uses its native crop.
- Settings and images live in `~/Library/Application Support/LiveEarth/`. The tool retains the current and previous renders after a successful refresh. Look in `errors.log` there if the wallpaper stops updating.
- The agent is `~/Library/LaunchAgents/com.live-earth-desktop.update.plist`. Check its status with `launchctl print "gui/$(id -u)/com.live-earth-desktop.update"`.

## Development

```sh
swift test
LIVE_EARTH_NETWORK_TESTS=1 swift test
```

The second command also downloads live NOAA and Sentinel-2 imagery, compares both GOES-West crops with source pixels, and checks that unchanged images are reused. Tests use temporary directories and stand-ins for launchctl and wallpaper changes.

## Earlier versions

The [legacy folder](legacy/) preserves the original Python scripts, screenshots, and setup notes for reference. The old scripts contain machine-specific paths and can delete files from the configured image folder. Disable any old GOES or Himawari LaunchAgent before switching. The Swift tool does not modify old jobs or require a wallpaper slideshow. Himawari and time-lapse downloads remain outside the Swift version.
