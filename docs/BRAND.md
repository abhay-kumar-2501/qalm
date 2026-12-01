# qalm: Brand and UI System

qalm (said "calm") shows everything a Mac knows about itself, and stays quiet about it. This document defines the name, the voice, the logo, the colours and the visual language of the app and the website. `docs/V2-SPEC.md` section 5 turns the "UI system" section below into SwiftUI tokens (`HUDTheme.current`) and component specs; where the two differ, this document wins on look and the spec wins on behaviour.

Assets are in `assets/brand/` (index in section 12). Previews:

![qalm wordmark, light and dark](../assets/brand/previews/wordmark.png)
![qalm app icon: default, dark, tinted](../assets/brand/previews/icon.png)

## 1. The idea

**A still pond with a single ripple.** A pond is full of detail, but none of it asks for attention. One drop makes one ripple, the ripple travels out, and the water settles again. That is how qalm behaves: the Mac's 200-odd sensor readings are all there, at rest, and one thing moves at a time, for a reason, and then stops.

The product is dense and technical, and the look is calm. The two are reconciled by one rule: **craft, not noise.** The engineering shows in how precisely things are made, never in how much is on screen.

| We do | We don't |
|---|---|
| Show a few values well, and let the rest appear as you look closer | Fill every panel edge to edge to look powerful |
| Move a value toward its target the way a tide moves | Flash, bounce, blink or count up for show |
| Use one accent colour, and save honey and clay for real states | Colour things to decorate them |
| State the source, rate and age of every reading, in small type | Hide how a number was made |
| Go still when nothing is happening | Animate forever |

## 2. Name

- The name is **qalm**, always lowercase, in every context: in a sentence, at the start of a sentence, in a heading, in a menu, in the window title and in the Dock. Never "Qalm", "QALM" or "qALM".
- It is said like "calm". Where the reader may not know, write: qalm (said "calm"), once.
- If a sentence would start with the name and the lowercase letter reads badly, recast the sentence. "qalm reads the battery once a second" is fine; so is "The battery is read once a second".
- No article and no possessive of convenience: "open qalm", not "open the qalm app"; "qalm's Island" is fine.
- Feature names are plain words in sentence case and are not branded: the Island, Telemetry, the scale, Autopilot, Automations, the command bar. Never "qalm Island™" or "qIsland".
- The Claude assistant is "Claude" (Anthropic's name, capitalised as they write it). Autopilot is qalm's feature and is written "Autopilot".
- In UI copy, qalm rarely names itself. A permission explanation says "qalm needs Accessibility access to move windows"; a status message just says what happened ("Copied 41.2 °C"). First person is never used: not "I", not "we".
- macOS shows the bundle display name as written, so `CFBundleName` and `CFBundleDisplayName` are `qalm`. In code, where a type must start with a capital, the prefix is `Qalm` (`QalmCore`, `QalmIsland`); that spelling never appears in anything the user reads.
- History, for the record: MACE (v1) → Avionics (v2 working name) → qalm.

## 3. Voice and tone

qalm talks like a good instrument: exact, short and unbothered.

1. **Plain.** Say what happened in the user's words. "Mic is in use by Zoom", not "Audio input device capture session detected".
2. **Exact.** Every number has a unit. Never "high" where "92 °C" is known. Estimates say they are estimates.
3. **Short.** A label is one to three words. A message is one sentence. A second sentence is allowed only when it tells the user what to do next.
4. **Level.** No exclamation marks, no alarm words ("Warning!", "Critical!", "Oops"), no jokes in error states, no praise ("Great!"). A problem is stated with its size and its fix.
5. **Honest.** If a reading is undocumented, inferred or stale, the interface says so in the same breath.

| Situation | Write | Not |
|---|---|---|
| Battery at 10% | Battery at 10%. About 38 min left at 7.1 W. | ⚠️ LOW BATTERY! Plug in now! |
| Sensor unavailable | This sensor isn't readable on this Mac. | Error: probe failed (-536870212) |
| Permission missing | qalm needs Accessibility access to move windows. Open Settings | Please grant us permissions to continue |
| Task finished | Moved 42 screenshots into 3 folders. Undo | Success! Your files have been organised 🎉 |
| Scale reading settled | 23.4 g, stable | Weight locked ✓ |

Casing: sentence case for titles, buttons and messages. Small labels, state words and chips are lowercase (`battery`, `charging`, `stable`), echoing the wordmark; section 10.2 says how that is done without changing any string. Units keep their correct case (`W`, `°C`, `GB`, `dB`).

## 4. Wordmark

A custom lowercase wordmark, drawn for qalm. It is not set in a typeface, so the brand depends on no font licence.

### 4.1 Construction

One round-capped stroke of constant weight, built from circles and straight lines only. All measurements are in wordmark units; the file is 2176 × 984 units.

| Property | Value | Note |
|---|---|---|
| Stroke | 64, round caps and joins | 1/8 of the x-height: light enough to feel quiet, heavy enough to hold at 1 px |
| x-height | 512 (ink, y 240 to 752) | Tall x-height, short extenders: wide, level, restful |
| Ascender (l) | 240 above the x-height | |
| Descender (q) | 232 below the baseline | |
| Bowl | A true circle, centreline radius 224 | The same circle in `q` and `a`: the rhythm of the word is "ring, ring, line, wave" |
| Joints | Spurless | Stems leave each bowl at 3 o'clock and arches leave their stem without a spur, so nothing pokes above the x-height |
| Terminals | Round, radius 32 | No flat cuts anywhere |
| q tail | The stem falls to y 820, then turns right through a quarter circle of radius 132 and runs on 40 | A flowing stroke, not a stick: the stroke leaves in the reading direction, like water finding its way out |
| l foot | A quarter circle of radius 64 | The tail's smaller echo (about half its radius) |
| m | Two semicircular arches, centreline radius 152 | Two waves |
| The drop | A solid disc, radius 68, in the centre of the q's bowl | Bowl and drop together are the ripple mark (section 5): the smallest circle is solid. The only coloured element |
| Spacing (ink to ink) | q to a 112; a to l 128; l to m 112 | Open, even; the a to l gap is wider because both sides are straight |

### 4.2 Path data

Centreline paths, to be stroked at 64 with round caps and joins; `viewBox="0 0 2176 984"`.

```
q   M480 496a224 224 0 1 0-448 0a224 224 0 1 0 448 0V820a132 132 0 0 0 132 132h40
a   M1104 496a224 224 0 1 0-448 0a224 224 0 1 0 448 0V720
l   M1296 32V656a64 64 0 0 0 64 64
m   M1536 720V424a152 152 0 0 1 304 0V720M1840 424a152 152 0 0 1 304 0V720
drop   circle cx 256 cy 496 r 68 (filled)
```

For print or any tool that cannot stroke, expand the strokes to outlines once and keep the result beside the source. Do not redraw the letters.

### 4.3 Colour

| Version | Letters | Drop | File |
|---|---|---|---|
| On light | ink `#1D2826` | sage `#559286` | `wordmark.svg` |
| On dark | mist `#E6EEEB` | pond `#8CC7BA` | `wordmark-on-dark.svg` |
| One colour | any single colour from section 9 | same as the letters | recolour either file |

### 4.4 Use

- **Clear space:** 256 units (half the x-height, a little more than the bowl's radius) on every side.
- **Minimum size:** 56 px or 15 mm wide. Below that, use the mark alone.
- The drop is always present when the wordmark stands alone. In the lockup (section 6) the mark carries the drop and the q's bowl is open: one ripple per composition.
- Don't retype it in a font, add a capital, slant it, outline it, change the weight, respace it, put the drop in the `a`, or place it on a photo without a mist or deep-pond panel behind it.

## 5. Logo mark: the ripple

Concentric circles around a solid drop.

![lockups and palette](../assets/brand/previews/system.png)

On a 512 grid, centred at (256, 256):

| Element | Radius | Stroke | Opacity |
|---|---|---|---|
| Drop | 44 | filled | 100% |
| Inner ring | 124 (centreline) | 30 | 100% |
| Outer ring | 216 (centreline) | 22 | 50% |

Each ring out is thinner and fainter than the one before, because a ripple loses energy as it travels. That falloff is what separates the mark from a target or a record button; never draw the rings at equal weight and opacity. The app icon adds a third ring (section 7); nothing else does.

- **Colour:** sage `#559286` on light (`mark.svg`), pond `#8CC7BA` on dark (`mark-on-dark.svg`), or a single colour from section 9.
- **Clear space:** the inner ring's radius (about a quarter of the mark's width) on every side.
- **Minimum size:** 24 px with both rings. From 12 to 23 px use the menu bar glyph's geometry (section 8). Under 12 px, use the drop and one ring.
- **In motion:** the mark is the origin of the product's motion language (section 10.5). When animated, rings are born at the drop and travel outward; they never travel inward, rotate or pulse in place.

## 6. Lockup

Mark, then wordmark, on one line (`lockup.svg`, `lockup-on-dark.svg`; 2968 × 984 units).

- The mark is centred on the middle of the x-height (the centre of the q's bowl), 568 units across (1.11 × the x-height).
- The gap between mark and wordmark is 224 units, the bowl's centreline radius.
- In the lockup the q has no drop.
- Clear space 256 units; minimum width 96 px.
- Use the lockup where the brand is introduced (website header, README, About window). Inside the app, the mark alone is enough.

## 7. App icon

![app icon at 512 px](../assets/brand/previews/app-icon-512.png)

The pond, seen from directly above, with the ripple in it. No gloss, no bevel, no drop shadow drawn into the art; the system supplies depth.

**Shape.** The masters are 1024 × 1024 with the icon body as an 824 × 824 rounded rectangle centred on the canvas (100 px margin, the macOS icon grid), corner radius 186. The SVGs use a plain rounded rectangle; when the icon is built with Icon Composer for macOS 26, supply the layers below full-bleed and let the system apply its own continuous-corner mask and glass edge. For the `.icns` fallback (macOS 15), export the masters as drawn.

**Layers**, back to front (each is one Icon Composer layer):

| Layer | Default (light) | Dark | Tinted |
|---|---|---|---|
| Water | vertical gradient `#7BB0A4` → `#417469` | `#22312E` → `#0E1615` | grey `#2E2E2E` → `#141414` |
| Light | radial white, 24% → 0%, centred high (50%, 22%) | radial pond `#8CC7BA`, 14% → 0% | none |
| Far ring | r 336, stroke 14, 22% | same | same |
| Outer ring | r 244, stroke 22, 50% | same | same |
| Inner ring | r 140, stroke 32, 100% | same | same |
| Drop | r 50 | same | same |
| Ripple colour | mist `#F4F8F6` | pond `#8CC7BA` | white (the system applies the user's tint) |

Files: `app-icon.svg`, `app-icon-dark.svg`, `app-icon-tinted.svg`. The clear (glass) appearance in macOS 26 is derived by the system from the tinted layers.

**Small sizes.** At 16 and 32 px the three rings merge, so those slots use `app-icon-small.svg`: the drop (r 84) and one ring (r 232, stroke 72) on the same water. 64 px and up use the full icon. Checked by rendering at 1024, 512, 64, 32 and 16 px.

## 8. Menu bar glyph

`menubar-glyph.svg`: a template image on an 18 × 18 pt canvas, pure black with alpha, so macOS colours it for light and dark menu bars and for the selected state.

| Element | Radius | Stroke | Alpha |
|---|---|---|---|
| Drop | 1.75 | filled | 100% |
| Inner ring | 4.5 | 1.25 | 100% |
| Outer ring | 7.75 | 1.25 | 55% |

- Set `isTemplate = true`. The ripple itself is never coloured.
- The glyph does not animate in the menu bar. The spec's shortcut-conflict badge is a separate 4 pt dot at the upper right in `caution`, drawn over the template; it is the only colour the status item ever shows.
- The same geometry, drawn in code at 14 pt, is the brand mark in panel headers.

![menu bar glyph on light and dark bars](../assets/brand/previews/menubar.png)

## 9. Colour

Four natural neutrals (mist, sage, dusk, stone), **one quiet accent** (pond, the deeper tone of sage), and three state colours that appear only when a state is real. Every token has a light and a dark value. Ratios are WCAG 2.x contrast, computed from sRGB values with the standard relative-luminance formula; the unit test in V2-SPEC 5.9 recomputes them.

### 9.1 Light

Ratios are against, in order: `canvas` / `panel` / `raised` / `inset`.

| Token | Name | Hex | Use | Contrast |
|---|---|---|---|---|
| `canvas` | mist | `#F2F5F3` | window and page background | - |
| `panel` | | `#F8FAF9` | panel tint over the material | - |
| `raised` | | `#FFFFFF` | cards, selected rows | - |
| `inset` | | `#E9EEEB` | wells, chart beds, text fields | - |
| `hairline` | | `#DCE4E0` | dividers, grid | 1.18 / 1.24 / 1.29 / 1.10 (decorative) |
| `lineStrong` | | `#B4C3BD` | card edges, gauge tracks | 1.67 / 1.74 / 1.83 / 1.56 (decorative) |
| `textPrimary` | ink | `#1D2826` | values, titles | 13.83 / 14.48 / 15.18 / 12.93 |
| `textSecondary` | | `#485753` | labels, units | 6.92 / 7.25 / 7.60 / 6.47 |
| `textTertiary` | | `#5E6D68` | captions, ticks, source lines | 4.95 / 5.19 / 5.44 / 4.63 |
| `accent` | pond | `#2C6E63` | live data, selection, links, the one accent | 5.44 / 5.70 / 5.97 / 5.09 |
| `brand` | sage | `#559286` | the logo, large fills, illustration. Not for text | 3.27 / 3.43 / 3.59 / 3.06 |
| `dusk` | dusk | `#5F5B91` | second data series | 5.64 / 5.91 / 6.19 / 5.28 |
| `muted` | stone | `#6B6A5F` | third data series, neutral marks | 4.97 / 5.20 / 5.45 / 4.65 |
| `normal` | moss | `#2F7150` | normal state, used sparingly | 5.32 / 5.57 / 5.84 / 4.97 |
| `caution` | honey | `#855A0B` | caution state | 5.52 / 5.78 / 6.06 / 5.16 |
| `warning` | clay | `#A8443A` | warning state | 5.38 / 5.64 / 5.91 / 5.04 |
| `hcLine` | | `#5E6D68` | lines under Increase Contrast | 4.95 / 5.19 / 5.44 / 4.63 |
| `hcTextSecondary` | | `#33413E` | secondary text under Increase Contrast | 9.73 / 10.19 / 10.68 / 9.10 |

White text on `accent` (filled buttons): 5.97:1.

### 9.2 Dark

Ratios are against: `canvas` / `panel` / `raised` / `inset` / `void`.

| Token | Name | Hex | Use | Contrast |
|---|---|---|---|---|
| `canvas` | deep pond | `#0E1615` | window and page background | - |
| `panel` | | `#141D1C` | panel tint over the material | - |
| `raised` | | `#1B2725` | cards, selected rows | - |
| `inset` | | `#0A100F` | wells, chart beds, text fields | - |
| `void` | | `#000000` | the Island body, which must merge with the notch | - |
| `hairline` | | `#22302D` | dividers, grid | 1.34 / 1.25 / 1.12 / 1.40 / 1.53 (decorative) |
| `lineStrong` | | `#3A4C48` | card edges, gauge tracks | 2.02 / 1.89 / 1.69 / 2.11 / 2.31 (decorative) |
| `textPrimary` | mist | `#E6EEEB` | values, titles | 15.55 / 14.56 / 13.05 / 16.27 / 17.79 |
| `textSecondary` | | `#A8B8B3` | labels, units | 8.89 / 8.32 / 7.46 / 9.30 / 10.17 |
| `textTertiary` | | `#82948E` | captions, ticks, source lines | 5.75 / 5.38 / 4.82 / 6.01 / 6.58 |
| `accent` | pond | `#8CC7BA` | live data, selection, links | 9.61 / 8.99 / 8.06 / 10.05 / 10.99 |
| `brand` | sage | `#7FB5A9` | the logo, large fills | 7.94 / 7.43 / 6.66 / 8.30 / 9.08 |
| `dusk` | dusk | `#ABA7DA` | second data series | 8.10 / 7.59 / 6.80 / 8.48 / 9.27 |
| `muted` | stone | `#BDB5A2` | third data series | 9.00 / 8.42 / 7.55 / 9.41 / 10.30 |
| `normal` | moss | `#86C9A1` | normal state | 9.51 / 8.90 / 7.98 / 9.95 / 10.88 |
| `caution` | honey | `#DDB069` | caution state | 9.17 / 8.58 / 7.69 / 9.59 / 10.49 |
| `warning` | clay | `#E79385` | warning state | 7.79 / 7.29 / 6.53 / 8.14 / 8.91 |
| `hcLine` | | `#82948E` | lines under Increase Contrast | 5.75 / 5.38 / 4.82 / 6.01 / 6.58 |
| `hcTextSecondary` | | `#CBD7D3` | secondary text under Increase Contrast | 12.41 / 11.62 / 10.41 / 12.98 / 14.20 |

`canvas` text on `accent` (filled buttons): 9.61:1.

### 9.3 Rules

- Every text token is at least 4.5:1 on every surface of its appearance (lowest: light tertiary on `inset`, 4.63:1; dark tertiary on `raised`, 4.82:1). Every meaning-carrying graphic is at least 3:1 (lowest: light sage on `inset`, 3.06:1).
- **One accent.** Pond is the only colour used for interaction and live data. Dusk and stone exist so a chart can hold three series; they are never used for buttons, links or selection.
- **State colours are earned.** Moss, honey and clay appear only on a status light, a state word, a threshold mark or the value that crossed it. A screen in a normal state shows almost no colour except pond.
- **State is never colour alone.** It always has a word (`normal`, `caution`, `warning`) and a ripple count (section 10.8).
- A colour never changes meaning between surfaces.
- No pure black on light, no pure white text on dark, no saturated primaries, no gradients inside the UI except the fill under a line chart and the Island's edge fade.
- Privacy indicators keep the meaning macOS gives them: microphone is honey, camera is moss.

## 10. UI system

The visual language of the app. `docs/V2-SPEC.md` section 5 lists the same decisions as one theme value (`HUDTheme.current`, the single file that restyles the app) and as component specs. Colour tokens below use the code's names; the motion tokens `settle`, `tide`, `surface`, `sink` and `stagger` are `snap`, `sweep`, `appear`, `leave` and `bootStagger` in code.

### 10.1 Principles

1. **Still by default.** A surface at rest does not move. Motion begins with a cause (a new reading, a touch, an event), runs once, and settles.
2. **One thing at a time.** One accent, one hero value per card, one ripple on screen.
3. **Progressive disclosure, three depths.** *Glance*: the value and its unit. *Look*: on focus or hover, the trend, the range and the state. *Study*: in the inspector, the source, the sampling rate, the age, the buffer and the thresholds. Nothing at depth three is ever needed to read depth one, and nothing is hidden that the user cannot reach in one step.
4. **Follow the Mac.** Light and dark follow the system appearance. Reduce Motion, Increase Contrast, Reduce Transparency and Differentiate Without Colour are each handled by design (section 10.9), not by degradation.
5. **Numbers are sacred.** Monospaced digits, a unit on every value, fixed widths so nothing jitters, and a stated source. This rule is inherited unchanged from the earlier design.
6. **Soft geometry.** Continuous corners, round caps, no hard-edged boxes, no corner brackets, no scanlines, no glow.
7. **Meaningful instruments.** A gauge, a tape or a tide is used only where its shape matches the data. No decoration that looks like data.
8. **Over-engineered where you cannot see it.** Curves tuned per element, optically corrected spacing, sub-pixel-snapped hairlines, a chart that interpolates without overshoot, sound synthesised to the sample. The user sees calm; the engineer who looks closer sees why.

### 10.2 Typography

System fonts only; qalm ships no font files.

| Role | Font | Size / line | Weight | Tracking | Use |
|---|---|---|---|---|---|
| `display` | SF Pro Rounded | 34 / 40 | light | −0.4 | onboarding and About headlines; one per screen |
| `hero` | SF Pro Rounded, monospaced digits | 30 / 34 | regular | −0.3 | the one large value on a card |
| `title` | SF Pro Rounded | 15 / 20 | semibold | 0 | panel and card titles |
| `value` | SF Mono | 15 / 20 | medium | 0 | readout values |
| `body` | SF Mono | 13 / 18 | regular | 0 | data rows, lists of readings |
| `prose` | SF Pro | 13 / 19 | regular | 0 | Claude's answers, clipboard previews, notices, onboarding text |
| `label` | SF Pro Rounded | 11 / 14 | medium | +0.3 | field labels, state words, chips; rendered lowercase |
| `micro` | SF Mono | 9 / 12 | medium | +0.2 | ticks, captions, source lines; the minimum size |
| `keycap` | SF Pro Rounded | 12 / 14 | semibold | 0 | keys |

- **Large numbers are rounded, small numbers are mono.** A hero value is read as a shape, so it is set in SF Pro Rounded, which is the wordmark's closest relative on the system. Everything smaller is read as data, so it is SF Mono, where digits align in columns. Both use tabular digits.
- **Lowercase labels.** `label` and chip text is drawn with `.textCase(.lowercase)`. The strings in code, in the spec and in VoiceOver stay exactly as written (`MIC LIVE`, `STABLE`, `PFD`); only the drawing changes. Units are never lowercased.
- Values change with `.contentTransition(.numericText())` so a digit rolls rather than snaps.
- Number formatting is unchanged: fixed fraction digits per metric, a thin space before the unit, SI prefixes that keep the mantissa to four digits, an explicit sign on signed quantities, fixed width per metric.
- Long-form text is never monospaced, and never Rounded: paragraphs are SF Pro.
- Dynamic Type sizes are not used in floating panels (they are fixed-size instruments), but Settings and onboarding respect the system text size.

### 10.3 Shape and space

- **Corners** are continuous (`.continuous`), never circular arcs: panel 18, card 12, control 8, chip 999 (capsule), keycap 6, Island tray 24. A nested corner is its parent's radius minus the padding between them, never less than 4.
- **Strokes:** hairline 1 pt (snapped to the pixel grid: 0.5 pt at 2×), data stroke 1.5 pt, gauge and bar stroke 3 pt, all with round caps and joins.
- **Space** is on a 4 pt grid: 4, 8, 12, 16, 24, 32, 48. Card padding is 16; the gap between cards is 12; a panel's outer margin is 16. When in doubt, use the next step up: space is the cheapest way to look calm.
- **Density** is set by depth, not by shrinking: a card shows at most one hero value and four secondary readouts. More than that belongs in the inspector.
- **Edges:** a card is separated by a `hairline` edge or a 1-step change of surface, not both, and never by a shadow inside a panel. Only floating panels and the Island tray cast a shadow: y 8, blur 32, black at 18% (light) or 40% (dark).

### 10.4 Materials

| Surface | Material | Tint | Reduce Transparency / Increase Contrast |
|---|---|---|---|
| Floating panels | `NSVisualEffectView`, material `.popover`, blending behind the window; on macOS 26, the system glass effect | `panel` at 72% (light) or 78% (dark) | opaque `panel`; edge `hcLine` |
| Cards | none (flat) | `raised` | unchanged; edge `hcLine` under Increase Contrast |
| Wells and chart beds | none | `inset` | unchanged |
| Island body and wings | none | `void` (pure black), always, in both appearances | unchanged |
| Island tray | `void` at the top, easing to `panel` (dark) over the first 24 pt | - | solid `void` to dark `panel`, no fade |
| Settings and onboarding | standard window | `canvas` | standard |

The Island always uses the dark token set, because it is an extension of black hardware, not of the desktop. Everything else follows the system appearance.

Frost is there to keep the user's work faintly present behind the panel, so the panel feels like it rests on the desktop instead of covering it. Text never sits directly on a material: there is always the tint layer between, which is what the contrast figures in section 9 are computed against.

### 10.5 Motion

Motion is ambient and directional: things **arrive like water and leave like water**. Nothing flashes, bounces, shakes or loops forever.

| Token | Curve | Duration | Used for |
|---|---|---|---|
| `settle` | spring, response 0.36, damping 0.92 | about 0.4 s | selection, focus, panel resize. No visible overshoot |
| `island` | spring, response 0.50, damping 0.88 | about 0.55 s | the Island's morph. At most 1% overshoot: it swells, it does not bounce |
| `value` | ease-out, cubic-bezier(0.2, 0.8, 0.2, 1) | 0.24 s | digits and small bars |
| `tide` | ease-in-out, cubic-bezier(0.37, 0, 0.23, 1) | 0.9 s | gauge arcs, tapes, levels and the tide at 1 Hz and slower. The duration is just under the sample period, so a value is always easing toward its newest target and never stands still and then jumps |
| `surface` | ease-out, cubic-bezier(0.16, 1, 0.3, 1) | 0.32 s | a panel appearing: opacity 0 → 1, scale 0.985 → 1, blur 6 → 0 |
| `sink` | ease-in, cubic-bezier(0.4, 0, 1, 1) | 0.18 s | a panel leaving: the reverse, faster. Leaving is always quicker than arriving |
| `ripple` | ease-out, cubic-bezier(0.25, 0.6, 0.3, 1) | 0.9 s | one ring: radius 1× → 2.6×, opacity 0.5 → 0, stroke 1.5 → 0.5 pt |
| `breath` | sine ease-in-out | 10 s per cycle (4 s in, 6 s out) | opacity 0.72 ↔ 1.0, or scale 1.0 ↔ 1.03 for the Island's idle glyph |
| `fade` | ease-out | 0.16 s | the Reduce Motion substitute for all of the above |
| `stagger` | - | 24 ms per item, capped at 0.2 s | rows settling into a panel that has just surfaced |

**The ripple** is the confirmation. It replaces the check mark, the flash and the bounce. One ring leaves the point of action: the control that was pressed, the end-point of a chart when a threshold is crossed, the drop on the Island when an activity starts. Two rings, 0.18 s apart, mark something that needs the user (the spec's "two pulses"). Never more than two, and never more than one ripple origin on screen at once.

**Breathing** marks something that is alive but waiting: Autopilot working, a timer running, a recording in progress, the idle Island for a while after an event. The rates are deliberate:

| State | Rate | Cycle |
|---|---|---|
| Resting (idle Island, a paused task) | 6 breaths per minute | 10 s: 4 s in, 6 s out |
| Working (Autopilot running, Claude streaming) | 7.5 per minute | 8 s: 3.2 s in, 4.8 s out |
| Waiting for the user | 10 per minute | 6 s: 2.4 s in, 3.6 s out |

Six a minute is the slow-breathing rate people settle into when they are calm, with the out-breath longer than the in-breath. Nothing in qalm breathes faster than 10 a minute, because faster reads as urgency.

**Breathing settles.** A breath is not a loop. An element takes a bounded group of breaths (at most six, one minute at the resting rate) after the event that woke it, each a little shallower than the last (amplitude × 0.8), and then it is still until something happens again. Like a pond, the idle state of qalm is stillness; breathing is how it gets there. This also keeps the spec's rule that no animation repeats forever and that an idle Mac composites nothing for qalm. An activity that is still in progress when its group ends simply stays lit, and takes a fresh group when its value next changes.

**Water in the data.** Chart lines and levels move with `tide`, so a graph advances like a slow swell rather than stepping. Fast data (4 Hz and up) is drawn as it arrives, unanimated: the data is the motion.

**Reduce Motion:** every spring and curve becomes `fade`; no ripple (the origin shows a ring that fades in place for 0.16 s), no breathing (the element is simply lit), no stagger, no numeric roll, no scale or blur on surface, tapes and the tide jump to their value.

### 10.6 Haptics and sound

**Haptics** use `NSHapticFeedbackManager` on the trackpad, and only when the user's hand is already on it because the action was theirs: a window snap landing (`.alignment`), a scale reading becoming stable (`.alignment`), a slider crossing a detent or a threshold (`.levelChange`), a confirmation in a panel (`.generic`). Never for something that happened in the background. One tap per event. Setting, default on; follows the system's haptic setting.

**Sound** is optional and **off by default**. When on, it is very quiet: peak at −24 dBFS before the system volume, so it sits under any other audio. Three sounds, all synthesised in code (qalm ships no audio files):

| Sound | When | Recipe |
|---|---|---|
| `drop` | a confirmation (the audible ripple) | sine at 660 Hz with a second partial at 1320 Hz (−12 dB); 4 ms attack, 180 ms exponential decay; pitch falls 3% over the decay |
| `surface` | a panel surfacing by a shortcut | band-passed noise (centre 1.2 kHz, Q 0.7), 60 ms swell, 160 ms decay |
| `settle` | something reaching rest: scale stable, task finished | two sines a perfect fifth apart (440 Hz and 660 Hz), 8 ms attack, 320 ms decay |

No sound for errors or warnings: an alarm tone is the opposite of the brand, and the Island already shows the state. No sound repeats, and none plays while audio capture is in use, while a Focus is on, or while the output is muted.

### 10.7 Iconography

- **SF Symbols**, weight regular, rendering mode hierarchical, in `textSecondary` (or `accent` when it is the selected item). Prefer rounded and outline variants; use a filled variant only for the selected state.
- Sizes: 13 pt in rows, 16 pt in toolbars and tiles, 11 pt in the Island's wings.
- Custom glyphs (the ripple mark, Autopilot, the tide, the scale) are drawn on a 16 pt grid with a 1.25 pt stroke, round caps and joins, no fills except a drop, corners of at least 1.5 pt, so they sit beside SF Symbols without looking foreign.
- One glyph per idea, everywhere. No emoji in the interface. No aircraft, cockpit or military imagery; that language was retired with the old name.
- The Autopilot glyph is a drop with an open arc around it (a ripple in progress); when a task runs, the arc is what breathes.

### 10.8 Data visualisation

Data should look like water: continuous, soft-edged, never stepped unless the data is a step.

- **Lines** are 1.5 pt with round joins. Samples are joined with monotone cubic interpolation, which smooths without ever overshooting a real value; a chart never invents a peak. Under the line, a fill of the series colour from 12% at the line to 0% at the bed.
- **The live end** of a line is a 3 pt drop. When a new sample lands it eases to its place with `tide`. When the value crosses a threshold, the drop sends one ripple.
- **Grid:** horizontal hairlines only, at most three, and no vertical grid. Axis captions in `micro`, `textTertiary`. Minimum and maximum are marked by a caption at the point, not by a legend.
- **Series:** first pond (solid), second dusk (dashed 4-3), third stone (solid, 1 pt). The order is fixed everywhere: series 1 is P-cores, download, read, power in; series 2 is upload, write, power out; series 3 is E-cores. Dashing means the series are distinguishable without colour.
- **Levels** (bars) are a single continuous capsule that fills, with small ticks beneath at 0, 25, 50, 75 and 100%. No segmented bars.
- **Arcs** (gauges) are a 3 pt round-capped stroke over a `lineStrong` track. Limits are a faint arc of the state colour outside the track, not a painted zone on it.
- **Status lights** encode state as ripples, so they never depend on colour: a hollow ring is off; a drop is normal or advisory; a drop with one ring is caution; a drop with two rings is warning. The word is always beside or behind it for VoiceOver.
- **The tide** is the overview instrument: a round pond whose water level rises while the Mac is gaining energy and falls while it is spending it (V2-SPEC 5.6).
- **Empty and stale data:** a gap in samples is a gap in the line, never an interpolated bridge. A reading older than three sample periods dims to `textTertiary` and shows its age.
- Every chart is one accessibility element with a spoken summary (label, current value with unit, state, range over the window).

### 10.9 Accessibility

| Setting | What changes |
|---|---|
| Light / dark | Every token has both values; the Island alone is always dark |
| Reduce Motion | Section 10.5: everything becomes `fade`; no ripple, breath, stagger or roll |
| Increase Contrast | Lines use `hcLine` (at least 4.6:1), secondary text uses `hcTextSecondary`, panels are opaque, chart fills are removed, every card gains an edge, focus rings go from 2 pt to 3 pt |
| Reduce Transparency | Panels are opaque `panel`; the Island tray has no fade |
| Differentiate Without Colour | Already met by default: state has a word and a ripple count, series 2 is dashed. With the setting on, status lights also show a state glyph (▲ caution, ✕ warning) before the label |
| VoiceOver | Every instrument is one element reading label, value, unit and state; decorative layers are hidden; labels drawn lowercase carry an explicit accessibility label with the original string |
| Keyboard | Everything is reachable without the pointer; focus is a 2 pt `accent` ring offset 2 pt from the control, with the control's own corner radius plus 2 |

## 11. Website direction

The site should feel like the app: you arrive, and your shoulders drop. Then, if you are the kind of person who scrolls, it turns out to be extremely thorough.

**Mood.** A mist page (`canvas`), a great deal of space, the lockup small in the corner, one sentence, one object. Dark appearance follows the visitor's system, with the dark tokens. Type: the system UI stack with `ui-rounded` for headings and `ui-monospace` for numbers, so the site also ships no fonts. The wordmark and mark are inline SVG. Motion follows section 10.5 and stops entirely under `prefers-reduced-motion`.

**Structure**, top to bottom:

1. **Still water.** The viewport is almost empty: the ripple mark, breathing through one group and then still, and a line under it: "Everything your Mac knows. Quietly." One button: Download. Scrolling sends one ripple out from the mark; that ripple becomes the page's divider motif.
2. **Glance.** One live-looking readout, large, alone: `41.2 °C`, with a line that eases like the app's. A sentence: what qalm is (a menu bar app that surfaces every sensor on a MacBook).
3. **Look closer.** The page performs progressive disclosure on the visitor: as they scroll, the single value gains its trend, then its range, then its source line (`AppleSmartBattery · 1.0 Hz · age 0.4 s`). This is the "over-engineered" moment, and it arrives as a reward for attention, not as a wall of specs.
4. **The Island.** A drawn notch with the Island breathing, then swelling into its tray. Short captions, no feature grid.
5. **Five quiet tools.** Telemetry, the scale ("your trackpad can weigh a letter"), Claude, Autopilot, Automations: each one object, one sentence, one detail that a technical reader will want to check for themselves.
6. **How it's made.** For the techie: the numbers, plainly. Sensors read, sampling rates, CPU cost at idle, no event taps, no network except Claude, public APIs first. Set in SF Mono-style type in a single quiet table. This section is the proof; it is allowed to be dense, because the visitor chose to come this far.
7. **Rest.** The mark, still. Download, the macOS version required, a link to the source. Nothing else.

**Rules.** No carousel, no autoplay video, no testimonial wall, no pop-up, no sticky banner, no stock photography, no gradient mesh, no dark-pattern urgency. Screenshots are shown at 1× of real size on a mist or deep-pond field, never tilted and never inside a device frame. Copy follows section 3. The page should weigh less than 300 kB without images and run no script that is not needed to draw it.

## 12. Assets

All in `assets/brand/`. SVGs are hand-written, minimal, and have no dependencies (no fonts, no embedded images, no scripts).

| File | What | Size (units) |
|---|---|---|
| `wordmark.svg`, `wordmark-on-dark.svg` | the wordmark, with the drop | 2176 × 984 |
| `mark.svg`, `mark-on-dark.svg` | the ripple mark | 512 × 512 |
| `lockup.svg`, `lockup-on-dark.svg` | mark and wordmark | 2968 × 984 |
| `app-icon.svg` | app icon master, default (light) | 1024 × 1024 |
| `app-icon-dark.svg` | app icon master, dark | 1024 × 1024 |
| `app-icon-tinted.svg` | app icon master, tinted (greyscale) | 1024 × 1024 |
| `app-icon-small.svg` | optical variant for the 16 and 32 px slots | 1024 × 1024 |
| `menubar-glyph.svg` | status item template image | 18 × 18 |
| `previews/*.png` | rendered previews for documents and pull requests | - |

The on-dark files are transparent; place them on `canvas` (dark) or darker. To regenerate a preview: `qlmanage -t -s 1024 -o <dir> assets/brand/<file>.svg`.

The app does not load these files at run time (it has no resource bundle): the mark and the menu bar glyph are drawn in code from the geometry in sections 5 and 8, and the icon will be added to the bundle by the build script in a later change.
