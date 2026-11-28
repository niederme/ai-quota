# Splash artwork

The launch screen uses the foreground groups from [Default / Lavender and Dark / Plum in Figma](https://www.figma.com/design/cja43k0cJmCFUnGctkDuJ2/AIQuota?node-id=1045-21214). The purple spark belongs to Default and the pale spark belongs to Dark.

For each appearance, export Track Beds, Quota Arcs, Spark, and Indicators together on their original transparent 1024-pixel canvas. Preserve the layer order and padding. Supply a 1260-pixel transparent PNG for each appearance in `QuotaLaunchMark.imageset`. Copy the light export to `iOS/App/QuotaLaunchMark.png` as the standalone launch fallback. The storyboard fits the artwork within 60% of the viewport dimensions, caps its width at 315 points, and centers it 48% down the viewport.

`scripts/generate-ios-splash.py` maintains the separate full-screen gradient backgrounds.
