# Round 5 splash foreground

Rendered from `AIQuota/AppIcon.icon` on `claude/project-thread-k8m0ew` (ef06701).

ictool has no transparent-background option: deleting the background fill, setting `"fill": "none"`, or using a clear solid all still render an opaque tile. So the foreground comes from difference matting:

1. Copy the bundle twice, set every background fill specialization to solid black and solid white.
2. Render each with `ictool --platform iOS --rendition {Default,Dark} --design-generation 26 --scale 1` at 1024 (masters) and 2520 (downsampled to 1260/840/420 for 3x/2x/1x).
3. `matte.py`: alpha = 1 - mean(white - black)/255, colour = black / alpha, then zero alpha outside a circle of radius 391 (1024 units) centred at (512, 532), the arcs' centre, so no squircle rim or tile edge remains. Measured alpha is already ~0 from radius 380 to 470; the rim highlight starts near 470.

Default rendition gives `light-*`, Dark rendition gives `dark-*`. Previews composite the new light, new dark and the old `icon-1-approved.png` over #E9DDF5 and #1A1020.

Glyph alpha bbox (alpha > 0), 1024 frame: new light (149,169)-(875,802), new dark (149,169)-(875,802), old (149,169)-(875,802).
