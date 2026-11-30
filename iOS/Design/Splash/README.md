# Splash artwork

LaunchArtwork is the app icon's foreground only (arcs, knobs, sparkle), on a transparent background, in the same 1024 framing as the icon. Light and dark appearances use their matching Icon Composer renditions.

## Current: icon-2 (2026-11-30)

`icon-2-light.png` and `icon-2-dark.png` are the 1024 masters, rendered from `AIQuota/AppIcon.icon` so the splash matches the icon exactly (0.28 tracks, solid sparkle). ictool has no transparent-background option, so the foreground comes from difference matting:

1. Copy the icon bundle twice and set every background fill specialization to solid black in one and solid white in the other.
2. Render both with `ictool --platform iOS --rendition Default|Dark --design-generation 26 --scale 1`, at 1024 for the masters and 2520 for the asset sizes.
3. alpha = 1 - mean(white - black) / 255, colour = black / alpha. Zero the alpha outside a circle of radius 391 (1024 units) centred on the arcs at (512, 532), which removes the squircle rim. Alpha is already about 0 between radius 380 and 470.
4. Downsample the 2520 render (premultiplied Lanczos) to 420, 840 and 1260 for LaunchArtwork 1x/2x/3x.

Glyph alpha bounds match icon-1, (149,169)-(875,802) in the 1024 frame, so the storyboard layout is unchanged. Re-run these steps whenever the icon's foreground changes.

## Previous: icon-1 (approved September 22, 2026)

`icon-1-approved.png` was exported from Figma: https://www.figma.com/design/cja43k0cJmCFUnGctkDuJ2/AIQuota?node-id=502-17 (icon-1 on Page 1). Kept for reference.

## Layout

The splash background is separate: generate-ios-splash.py only regenerates LaunchBackground and must not replace the foreground.

The centered square frame uses 80% of viewport width, capped at 420pt and 80% of viewport height. Transparent source padding makes the visible mark about 57% of phone viewport width. The artwork center is 48% down the viewport, an optical offset 2% above the geometric center.
