# Live Earth Desktop

Set your Mac wallpaper to a live view of Earth from GOES or a close-up of San Francisco or Monterey from Sentinel-2. All 12 presets support 5K displays. The updater runs on a schedule, applies the wallpaper across desktop Spaces, then exits.

[Quick start](#quick-start) · [GOES gallery](#goes-gallery) · [San Francisco auto-switching](#san-francisco-auto-switching) · [Sentinel-2](#sentinel-2) · [Install](#install) · [Uninstall](#uninstall)

## Quick start

Build with Swift 6 on macOS 13 or later. Run these commands from the repository in your normal macOS login session. No third-party packages or API keys are required.

Try a preview first. This saves an image without changing your wallpaper.

```sh
swift run -c release live-earth preview --source goes-west-truecolor --output pacific.jpg
```

Use `update` to change your wallpaper once, or `install` to keep it refreshed automatically. Replace the name after `--source` with any preset below. Omitting `--source` selects `goes-east`.

```sh
swift run -c release live-earth update --source goes-west-truecolor
swift run -c release live-earth install --source goes-west-truecolor
```

## GOES gallery

Choose **GeoColor** to see cloud cover around the clock. At night it combines current infrared observations with a static layer of city lights. Choose **True Color** for reflected sunlight only, without map lines, city lights, or a nighttime infrared layer. **The California and West Coast True Color views can go completely black after sunset.**

All eight views show the same scan time, **December 21, 2026 at 4:30 p.m. PST** (December 22 at 00:30 UTC). Each pair uses identical framing.

| GeoColor | True Color |
| --- | --- |
| ![City lights and infrared clouds over the Americas](goes-east-preview.jpg)<br>`goes-east` | ![A crescent of daylight west of the Americas](goes-east-truecolor-preview.jpg)<br>`goes-east-truecolor` |
| ![Pacific Ocean with city lights along the West Coast](goes-west-preview.jpg)<br>`goes-west` | ![Sunlit Pacific with night falling over North America](goes-west-truecolor-preview.jpg)<br>`goes-west-truecolor` |
| ![West Coast with nighttime infrared clouds](goes-west-coast-preview.jpg)<br>`goes-west-coast` | ![Sunset along the West Coast](goes-west-coast-truecolor-preview.jpg)<br>`goes-west-coast-truecolor` |
| ![California and the eastern Pacific in GeoColor](goes-west-california-preview.jpg)<br>`goes-west-california` | ![Sunset over California and the eastern Pacific](goes-west-california-truecolor-preview.jpg)<br>`goes-west-california-truecolor` |

GeoColor imagery by CIRA/NOAA from [GOES-East](https://www.star.nesdis.noaa.gov/GOES/fulldisk.php?sat=G19) and [GOES-West](https://www.star.nesdis.noaa.gov/GOES/fulldisk.php?sat=G18). True Color examples use NOAA imagery from [CIRA SLIDER](https://slider.cira.colostate.edu/).

### Framing and file formats

| View | Preview | Framing |
| --- | --- | --- |
| GOES-East and GOES-West globes | JPEG | The whole disk fits below the menu bar on a black background. |
| West Coast | 6804 × 4419 PNG | Centered slightly southwest of San Francisco to keep Earth in all four corners. |
| California | 5120 × 2880 PNG | Centered on San Francisco, with one image pixel per display pixel on a 5K screen. |

Globe previews use the main display’s proportions and a minimum long edge of 5120 pixels. Use `--size 5120x2880` for a specific size without the menu bar inset. Each regional preset shares one fixed-size PNG across displays. macOS scales it to fill each screen and may clip the edges. Omit `--size` for those presets. On a 3024 × 1964 laptop, the California crop gives roughly the same view as zooming out 1.5× from native resolution.

```sh
swift run -c release live-earth preview --source goes-east-truecolor --size 5120x2880 --output americas.jpg
swift run -c release live-earth preview --source goes-west-coast-truecolor --output coast.png
swift run -c release live-earth preview --source goes-west-california-truecolor --output california.png
```

Without `--output`, previews write or replace `live-earth-preview.jpg` or `live-earth-preview.png` in the current directory.

## San Francisco auto-switching

Both presets check every ten minutes. They show the latest complete San Francisco Sentinel-2 scene for 24 hours after the satellite captured it, regardless of cloud cover. Downloading the scene again doesn’t reset the clock. If the catalog is unavailable, a cached scene can still be used until it expires.

| Preset | When no Sentinel scene is fresh enough | At night during fallback |
| --- | --- | --- |
| `sf-best` | `goes-west-california` | Infrared clouds and city lights |
| `sf-best-truecolor` | `goes-west-california-truecolor` | Dark until daylight returns |

A Sentinel scene stays visible after sunset until the 24-hour window ends. To use the daylight-only fallback between passes, choose the command you need.

```sh
swift run -c release live-earth preview --source sf-best-truecolor --output sf-best-truecolor.png
swift run -c release live-earth update --source sf-best-truecolor
swift run -c release live-earth install --source sf-best-truecolor
```

The preview prints the selected source and saves a 5120 × 2880 PNG. Desktop updates use the selected source’s usual framing. To switch back to GeoColor between Sentinel passes, run

```sh
swift run -c release live-earth install --source sf-best
```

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

All four presets that show Sentinel imagery use the 16-bit Level-2A surface reflectance bands for red (B04), green (B03), and blue (B02). The renderer follows [Copernicus Browser’s optimized True Color algorithm](https://custom-scripts.sentinel-hub.com/sentinel-2/l2a_optimized/). It compresses bright highlights before converting to 8-bit sRGB, preserving detail in clouds that can appear solid white in the pre-rendered true-color image.

Only the required sections of each band and the classification mask are downloaded. Fetching three bands uses more bandwidth for each new scene. Unchanged scenes reuse the existing wallpaper.

### How the views update

For `sentinel` and `sentinel-monterey`, `preview` saves a JPEG and prints the capture time in UTC.

Each view starts with a 51.2 km square at 10 meters per pixel, providing 5120 × 5120 native pixels. A landscape Studio Display XDR shows 51.2 × 28.8 km. The two dedicated Sentinel presets check Earth Search every six hours. Actual passes are typically several days apart.

The tool checks the latest catalog results, newest first, requesting 12 scenes for San Francisco (tile `10SEG`) or 24 for Monterey (two tiles per pass). It uses the newest complete scene, even if clouds cover the entire view. The [Sentinel-2 classification mask](https://sentiwiki.copernicus.eu/web/s2-processing) is used only to reject scenes with missing, saturated, or defective pixels in the 51.2 km square. If no newer complete scene is available, the previous wallpaper stays in place.

## Install

To start automatic updates with the Americas view, run

```sh
swift run -c release live-earth install
```

The installed copy runs independently of this checkout. Run `install` again to switch presets or pick up code changes. It replaces the existing job and installed copy. For example, to switch to the Pacific with nighttime cloud cover, run

```sh
swift run -c release live-earth install --source goes-west
```

Installation registers a per-user LaunchAgent with macOS. It runs the updater immediately, at login, and every ten minutes for all GOES and auto-switching presets. The two dedicated Sentinel presets run immediately, at login, and at midnight, 6 am, noon and 6 pm local time. If the Mac sleeps through a scheduled check, macOS runs it once on wake.

Each run updates every regular desktop Space on each connected display, including inactive desktops, then exits. Live Earth also updates the leftmost Space if it contains a full-screen app. This lets macOS refresh the display and system wallpaper defaults, which can affect the Lock Screen. Other full-screen apps are skipped. You don’t need to enable **Show on all Spaces**.

Live Earth loads two private macOS frameworks, SkyLight and WallpaperServices, at runtime. If macOS changes these interfaces or a display’s Spaces can’t be updated, Live Earth falls back to the public AppKit API for the visible desktop on that display. No process watches for Space changes or restarts WallpaperAgent. New desktops and newly connected displays pick up the wallpaper on the next successful update, even when the satellite image is unchanged.

To change the wallpaper just once without changing the schedule, run

```sh
swift run -c release live-earth update --source goes-east
```

An installed agent will return to its configured source at the next scheduled update.

## Uninstall

```sh
swift run -c release live-earth uninstall
```

This stops the agent and removes its plist and installed executable. The last wallpaper and local images remain available. To restore an earlier wallpaper, choose it in System Settings.

## How it works

- For True Color, Live Earth finds the newest scan shared by GOES bands 1 (blue), 2 (red), and 3 (near-infrared). GOES has no green sensor, so the renderer estimates green using [Unidata’s True Color weights](https://unidata.github.io/python-gallery/examples/mapping_GOES16_TrueColor.html) on CIRA’s display-ready imagery. The globe uses a 5424 × 5424 grid. Regional views align the coarser blue and near-infrared bands to the native 21,696 × 21,696 red grid. Each new scan can use tens of megabytes. Unchanged scans reuse the saved wallpaper.
- Both regional views use the same crop coordinates in either color mode. Measured from the upper left, California starts at pixel (10,709, 1,990) and West Coast at (9,580, 1,694). GeoColor crops come directly from [NOAA’s full-resolution JPEG](https://cdn.star.nesdis.noaa.gov/GOES18/ABI/FD/GEOCOLOR/21696x21696.jpg) without resizing, padding, or JPEG recompression. Downloads can exceed 50 MB per frame.
- The two GeoColor full-globe presets downsample NOAA's 10,848 × 10,848 GeoColor JPEG for the display. This version places a small timestamp in the black margin and leaves the entire globe visible. Conditional requests avoid downloading the same frame twice. New frames can be 10–20 MB each, so continuous use can consume several GB per day.
- ImageIO and Core Graphics fit the globe into a black canvas for each distinct screen layout, accounting for the top menu bar and display cutout. A failed download or invalid image leaves the desktop unchanged.
- Settings and images live in `~/Library/Application Support/LiveEarth/`. The tool retains the current and previous renders after a successful refresh. Look in `errors.log` there if the wallpaper stops updating.
- The agent is `~/Library/LaunchAgents/com.live-earth-desktop.update.plist`. Check its status with `launchctl print "gui/$(id -u)/com.live-earth-desktop.update"`.

## Development

```sh
swift test
LIVE_EARTH_NETWORK_TESTS=1 swift test
```

The second command downloads live imagery from NOAA, CIRA, and Earth Search. It checks the True Color composite, compares both GOES-West GeoColor crops with source pixels, and verifies that unchanged images are reused. Tests use temporary directories and stand-ins for launchctl and wallpaper changes.

## Earlier versions

The [legacy folder](legacy/) preserves the original Python scripts, screenshots, and setup notes for reference. The old scripts contain machine-specific paths and can delete files from the configured image folder. Disable any old GOES or Himawari LaunchAgent before switching. The Swift tool does not modify old jobs or require a wallpaper slideshow. Himawari and time-lapse downloads remain outside the Swift version.
