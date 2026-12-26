# Round 7: sparkle in Clear and Tinted

Feedback on TestFlight 163: in the iOS Clear and Tinted home-screen modes the center sparkle reads faint and glassy, almost like an outline, and the knobs look similar. Default light and dark should stay as shipped.

Source: `AIQuota/AppIcon.icon` from origin/main at fb54693 (same icon as d1dd401). Rendered with `ictool` 27.2 (bundle 143) from Xcode's Icon Composer, `--platform iOS --scale 1`, at 1024 and 180. Nothing in the app target was changed; these are renders only.

Files are `<variant>-<rendition>-<size>.png`, each variant's document is `<variant>-icon.json`, and `contact-sheet-1024.png` / `contact-sheet-180.png` put every variant side by side (rows S0 to S4; columns Default, Dark, ClearLight, ClearDark, TintedLight, TintedDark; light columns sit on a pale backdrop and dark columns on a navy one).

## Renditions ictool can render

`ictool --rendition` accepts exactly six names: `Default`, `Dark`, `ClearLight`, `ClearDark`, `TintedLight`, `TintedDark` (anything else prints "Unknown rendition name" and writes nothing). Two caveats for reading the renders:

- ictool's Clear renders sit on a flat grey plate, not a blurred wallpaper, so they are a fair test of contrast but not of how the glass picks up a real background.
- The Tinted renders use ictool's default tint (the purple you see) because no `--tint-color` was passed.

## Which icon.json keys can vary per appearance

The document has only three appearances: light (no `appearance` key), `"dark"`, and `"tinted"`. There is no `"clear"` appearance: **`"tinted"` drives all four Clear and Tinted renditions at once**, so a change for Clear also lands in Tinted, and a change for light-mode Clear also lands in dark-mode Clear. Default and Dark are untouched by `"tinted"` values.

Each key below was checked by adding a specialization and diffing the six 180 px renders against S0.

| Key (level) | Per-appearance? | Notes |
|---|---|---|
| `fill-specializations` (layer) | yes | `{"appearance":"tinted","value":{"solid":"extended-srgb:..."}}` |
| `glass-specializations` (layer) | yes | replace the plain `"glass"` key with `[{"value":true},{"appearance":"tinted","value":false}]` |
| `opacity-specializations` (layer) | yes | |
| `hidden-specializations` (layer) | yes | |
| `specular-specializations` (group) | yes | `[{"value":true},{"appearance":"tinted","value":false}]` |
| `shadow-specializations` (group) | yes, **only if the plain `"shadow"` key is removed** | with `"shadow"` still present the specialization is ignored |
| `translucency-specializations` (group) | yes, **only if the plain `"translucency"` key is removed** | same rule |
| `blend-mode-specializations` (group) | yes | `blend-mode` only does anything at group level; on the Spark layer it was ignored |

The binary also lists `position-`, `lighting-`, `blur-material-`, `image-name-`, `refractivity-`, `specular-highlight-placement-` and `asset-mirroring-specializations`; those were not exercised here.

## Variants

Only the Spark group/layer changes unless noted.

| Variant | What changes | JSON | Default / Dark |
|---|---|---|---|
| **S0** | Shipped icon, baseline | as on main | shipped |
| **S1** | Spark layer is solid, no glass, in every appearance | Spark layer `"glass": false` | changes (sparkle loses its glass edge in Default and Dark too) |
| **S2** | Keeps glass, but in Clear/Tinted the sparkle is pure white at full opacity with specular off | Spark layer `fill-specializations` gains `{"appearance":"tinted","value":{"solid":"extended-srgb:1.00000,1.00000,1.00000,1.00000"}}`; Spark group gains `"specular-specializations":[{"value":true},{"appearance":"tinted","value":false}]` | **pixel-identical to S0** |
| **S3** | S1 plus a heavier Spark shadow | S1 plus Spark group `"shadow": {"kind":"neutral","opacity":0.35}` (was 0.16) | changes, like S1 |
| **S4** | S1 plus the knobs go solid too | S1 plus both Indicators layers `"glass": false` | changes: knobs and sparkle both lose glass |

### Tinted-only versions of S1, S3, S4 (JSON only)

S1, S3 and S4 were rendered as briefed, in every appearance. Because glass and shadow can both be specialized, each has a version that leaves Default and Dark alone: `S1t-icon.json`, `S3t-icon.json`, `S4t-icon.json`. They use `glass-specializations` (and `shadow-specializations` for S3t, with the plain `"shadow"` removed). I rendered all three and checked them byte for byte: their Default and Dark PNGs are identical to S0's, and their four Clear/Tinted PNGs are identical to S1, S3 and S4 respectively, so their PNGs are not duplicated here.

## What the renders show

- **S0:** the glass sparkle reads as a thin bright rim around a see-through middle in all four Clear/Tinted renditions, which matches the TestFlight feedback.
- **S1:** dropping glass removes the outline look, but the sparkle becomes a flat mid grey (the purple fill maps to a middle luminance), so it sits at about the same value as the tracks and still does not pop.
- **S2:** by far the strongest. The sparkle is a solid bright white in ClearLight, ClearDark and TintedLight, and a solid full-strength tint color in TintedDark, clearly the brightest thing on the icon at 180 px. Default and Dark are unchanged.
- **S3:** the 0.35 shadow is barely visible against S1 at either size; it does not fix the flat-grey problem.
- **S4:** the knobs become flat grey discs instead of glass beads; that quiets them a little, but the sparkle is still S1's flat grey, so the hierarchy does not improve much, and it also changes the knobs in Default and Dark.

If a next round is wanted, the obvious follow-ups are S2 with `glass-specializations` also turning glass off for `"tinted"` (white and fully solid), and S2 plus the S4 knob change scoped to `"tinted"` only.
