# Island design spec

Status: research spec, written 2026-12-09 against `main` at 3902397 (#101). PR 3 (motion and polish) builds against this spec, and PR 4 (release hardening) uses it as its review checklist.

The spec has eight sections that don't overlap. Each section gives:
- **Apple**: what Apple does, with a public source.
- **Alcove**: what Alcove does, where it's relevant.
- **qalm today**: what the code does now, with file references. Paths are relative to `Sources/QalmIsland/Island/`.
- **Gap**: where qalm falls short.
- **Decision**: what qalm will do, with numbers.

Where macOS makes a rule impossible to meet, the section says so. The spec draws only principles and measurements from Apple and Alcove. It copies none of their artwork, branding or exact layouts.

**Requirements from the owner** (2026-12-05) apply throughout:
- Hover opens the bar. Only real pointer movement counts, after a short dwell. The bar closes shortly after the pointer leaves. Hover never opens the drop-down card.
- The whole animation is smooth and live, and it's not overengineered.
- The Island never interferes. It never covers system status items, the macOS privacy indicators, menus in use or full-screen content, and it never steals focus, clicks or keys.
- The tech note applies: choose the technique by its result. The targets are smooth at 120 Hz, interruptible, and near-zero cost at idle. Use Core Animation or Metal where SwiftUI falls short, and say in each PR what was used and why.

**Terms**:

| qalm | Closest Apple equivalent | Code |
|---|---|---|
| closed (exactly the notch) | the idle island | `IslandMode.closed` |
| compact wings (glyph left, value right) | compact leading / trailing | `IslandMode.wings` |
| strip under the notch | none | `IslandMode.below` |
| event bar (an event plays the details along the bezel for 3 s) | the alert's brief expanded presentation | `IslandMode.bezel` via `IslandController` auto-bezel |
| hover/clicked bar (the same bar, held open by the pointer) | touch-and-hold expanded | `IslandPointer.isBezel` |
| card (drop-down, from the bar's chevron) | expanded presentation | `IslandMode.expanded` |
| badges / tray rows | minimal presentation | `IslandArbiter` (`maxBadges` 2, `maxTrayRows` 3) |
| pill (display without a notch) | Lock Screen banner on devices without the island | `IslandGeometry.pill` |

## Sources

Apple:
- HIG, Live Activities: https://developer.apple.com/design/human-interface-guidelines/live-activities. The separate "Dynamic Island" HIG page now returns 404; its guidance lives on this page.
- WWDC23 "Design dynamic Live Activities" (10194): https://developer.apple.com/videos/play/wwdc2023/10194/
- WWDC23 "Meet ActivityKit" (10184): https://developer.apple.com/videos/play/wwdc2023/10184/
- WWDC23 "Animate with springs" (10158): https://developer.apple.com/videos/play/wwdc2023/10158/
- WidgetKit `DynamicIsland`: https://developer.apple.com/documentation/widgetkit/dynamicisland
  - `contentMargins(_:_:for:)`: https://developer.apple.com/documentation/widgetkit/dynamicisland/contentmargins(_:_:for:)
  - `keylineTint(_:)`: https://developer.apple.com/documentation/widgetkit/dynamicisland/keylinetint(_:)
  - `DynamicIslandExpandedRegionPosition`: https://developer.apple.com/documentation/widgetkit/dynamicislandexpandedregionposition
- ActivityKit:
  - Displaying live data: https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities
  - Creating custom views: https://developer.apple.com/documentation/activitykit/creating-custom-views-for-live-activities
  - `ActivityUIDismissalPolicy`: https://developer.apple.com/documentation/activitykit/activityuidismissalpolicy
  - `relevanceScore`: https://developer.apple.com/documentation/activitykit/activitycontent/relevancescore
- Animating data updates: https://developer.apple.com/documentation/widgetkit/animating-data-updates-in-widgets-and-live-activities
- HIG Motion: https://developer.apple.com/design/human-interface-guidelines/motion
- HIG Accessibility: https://developer.apple.com/design/human-interface-guidelines/accessibility
- HIG The menu bar: https://developer.apple.com/design/human-interface-guidelines/the-menu-bar
- Mac User Guide, Control Center and privacy indicators: https://support.apple.com/guide/mac-help/mchl50f94f8f/mac

Alcove:
- Site: https://tryalcove.com (v1.7, macOS 15 or later).
- Public changelog: https://tryalcove.com/changelog. Its data is served from `api.tryalcove.com/changelog`.
- Hands-on review: https://www.ifun.de/alcove-bringt-das-dynamic-island-auf-den-mac-246561/

The Alcove site is a marketing page with no measurements. The facts about Alcove below come from its changelog and from the review, and they describe behavior only. This spec doesn't guess Alcove's spring constants: they aren't published.

---

## 1 Presentations

**Apple.** Every Live Activity must support four presentations: compact, minimal, expanded and Lock Screen (HIG).
- **Compact** is used when one activity is live. Its leading and trailing views sit on either side of the camera and are designed to read as a single piece of information. They should be narrow, balanced and snug against the camera.
- **Minimal** is used when several activities are live. The system shows up to three: one attached to the island and the others detached, as circles or ovals.
- **Expanded** appears on touch and hold, or briefly on an alert. It's an enlarged version of the compact view that keeps the same relative placement of elements. Its regions are leading, trailing, center and bottom (`DynamicIslandExpandedRegionPosition`).
- **Sizes**, in points (HIG Specifications):

  | iPhone screen width | Compact, each side | Minimal | Expanded |
  |---|---|---|---|
  | 430 | 62.33 × 36.67 | 36.67–45 × 36.67 | 408 × 84–160 |
  | 393 | 52.33 × 36.67 | 36.67–45 × 36.67 | 371 × 84–160 |

  The limited-width variant is a 28-pt circle. The macOS section of the page says: "Use the provided iOS dimensions."
- **Expanded height** comes in two kinds: taller views for more content and short, pill-sized views. Apple's advice is to "avoid a height right on the edge between them" (WWDC23 10194).
- **On macOS**, Live Activities from a paired iPhone already appear in the menu bar using the compact, minimal and expanded presentations (HIG, macOS).

**Alcove.** Alcove has:
- a resting "notch" state;
- a "QuickPeek", a short look shown on an event such as a song change;
- an expanded view;
- "Duo mode" for two activities at once (1.7);
- a pill shape for displays without a notch (1.7);
- custom volume and brightness HUDs that replace the macOS ones.

In the changelog, hover is one way to expand ("hover to expand") and click is another ("click expand").

**qalm today.**
- **Closed** is exactly the notch (`Geometry/IslandGeometry.swift` `rect(for:)` `.closed`).
- **Compact wings** are always equal ("the one width rule", `Geometry/MenuBarOccupancy.swift` `IslandPlanner.symmetricSide`):
  - A live activity gets 70–90 pt per side, never under 36 (`liveWingRange`, `liveWingMinimum`).
  - Other faces get 24–100 pt (`IslandConstants.minimumWing`, `maximumWing`).
  - The glyph sits left and the value right; values are at most 8 characters.
- **The strip under the notch** (22 pt) is only for urgent items.
- **The bar** has square top corners, is the notch height + 6 pt tall, and reaches 180 pt each side (200 when the menus have been measured) (`IslandPlanner.bezel`).
- **The card** is 420 pt wide and 130–240 pt tall (`IslandConstants.expanded*`).
- **Secondary activities** show as at most 2 badge dots, plus 3 tray rows in the card (`Arbiter/IslandArbiter.swift`).
- **The pill** on a display without a notch is 220 × 28 pt, and 380 pt wide expanded.

**Gap.**
1. qalm has no true *minimal* state. Secondary activities are dots inside the primary's presentation. That's deliberate: on a Mac, detached bubbles would sit over menu titles or status items.
2. The card can reach 240 pt, past Apple's 160 pt maximum, because it also holds the tray.
3. The wings' sizes match Apple's compact sizes, but the inner padding doesn't (see 2).

**Decision.**
- **Map**:

  | Apple | qalm |
  |---|---|
  | compact | wings |
  | alert's expanded | event bar |
  | touch-and-hold expanded | hover/clicked bar |
  | full expanded | card |
  | minimal | badges |

  qalm never draws detached minimal bubbles. **macOS can't meet** Apple's detached-minimal layout without covering the menu bar.
- **Wings**: keep 36 / 70–90 / 100 pt. 36 pt is about Apple's minimal width of 36.67, and 70–90 pt sits just above iPhone compact widths of 52–62 pt, which suits the wider menu bar.
- **Bar**: notch height + 6 pt. Reach 180 pt, or 200 pt once measured, minus the clearance in section 6.
- **Card**: 420 pt wide (about Apple's 408). Height stays 130–240 pt, but it's allowed to be only one of two classes, short (≤ 160) or tall (≥ 200), never in between, following the WWDC rule. The tray decides which.
- **The bar is the default** detail view. The card is only ever one deliberate click away, on the chevron.

## 2 Geometry

**Apple.**
- **Hug the camera.** Keep compact content "as narrow as possible" and "snug against the TrueDepth camera", and "don't add padding between content and the TrueDepth camera". The expanded view wraps content "tightly around" the camera without a "forehead" (HIG; WWDC23 10194).
- **Concentric shapes.** Rounded elements nest with "even margins all the way around". Use `ContainerRelativeShape` rather than hard-coded radii. To place non-round content, blur it and check that the result sits concentric with the outline. Don't draw content to the island's edge; use an inset container or a separator line instead (HIG; 10194).
- **Balance.** Leading and trailing views are similar in size. Shorten units or reduce precision to keep them balanced (HIG).
- **Margins.** The system sets default content margins, which `contentMargins(_:_:for:)` overrides per mode. Apple's example uses 8 pt. Lock Screen margins are 14 pt.
- **Nothing under the camera.** StandBy scales layouts "while avoiding drawing any of the content … under the device's sensor region" (10194).

**Alcove.** The changelog adds:
- notch width and height fine-tuning (1.0.2, 1.3);
- "Increased safe padding around notch area" (1.0.2);
- fixes for "notch radius inset" and "corner radius frame skip";
- "Improved notch shape" (1.7);
- a "simulated notch" on displays without a real one.

So Alcove, too, matches the hardware partly by tuning rather than by measurement.

**qalm today.**
- **Measuring the notch.** The notch rectangle comes from `safeAreaInsets.top` and `auxiliaryTopLeftArea`/`auxiliaryTopRightArea` (`QalmCore/System/ScreenGeometry.swift` `notch(of:)`). Every shape is centered on it in whole points (`IslandGeometry.rect(for:)`).
- **One outline.** There's one outline, `Views/IslandShape.swift`, with concave top "ears" and convex bottom corners. Its radii (`IslandConstants`) are:

  | Mode | Top ear | Bottom |
  |---|---|---|
  | closed | 6 | 10 |
  | wings and strip | 7 | 12 |
  | bar | 0 | 10 |
  | card | 0 | 22 |

- **Wing padding** is 6 pt on each side of the content, 3 pt when tight.
- **Content is clipped to the outline only** (`Views/IslandView.swift` `.clipShape(outline)`), not to the wing regions.

**Gap.**
1. **The closed shape is narrower than the notch.** Its body is inset by its 6-pt ears, so at the bottom it's 12 pt narrower than the measured notch. Its bottom radius (10) is a guess: macOS has no API for the hardware's corner radius. This matches user report 1 ("not aligned with the hardware notch").
2. **The bottom radius steps** between modes: 10 closed, 12 wings, 10 bar. Every morph re-shapes the corners.
3. **Padding on the notch side.** Wings pad 6 pt on the notch side, where Apple says to add none.
4. **Content can slide under the notch** during expand and retract, because only the outline clips it (user report 2).
5. **No concentric rule** governs inner elements in the card. For example, the 32-pt symbol circle sits 14 pt from a 22-pt corner.

**Decision.**
- **Closed = the measured notch, pixel-exact.**
  - The closed outline's body spans the full notch width: its bottom corners sit at the notch's edges, not inset by the ear.
  - Height = `safeAreaInsets.top`, center x = the notch's midX.
  - Bottom radius `R_notch`: macOS gives no value, so PR 2 sets it from a closed-state pixel capture (separate bundle id). The value is kept per notch size, with 10 pt as the fallback.
  - It must have no seam, step or offset at Default, More Space and Larger Text.
- **One bottom radius for everything along the bezel.** Closed, wings, strip and bar all use `R_notch`, so a morph never re-shapes a corner. The card uses 22.
- **Ears**: 7 pt for wings and strip; 0 for the bar and card, whose top edge runs flush along the screen top; closed has none beyond the hardware.
- **Snug to the notch.** Content padding is 2 pt on the notch side and 6 pt on the outer side. The outer padding covers the ear plus a margin, since 6 ≥ 0.3 × `R_notch`. The tight wing stays at 3 pt outer (`minimumTightPadding`).
- **Concentric inside the card**: corner-adjacent elements use radius = 22 − 14 (padding) = 8 pt. Separators go inset by 14 pt and never reach the edge.
- **Nothing under the notch, in any frame.**
  - Wing content is masked to two regions, left and right of the notch rect. Each mask follows the animated outline.
  - Content fades out (0.10 s) before the shape shrinks past it.
  - A timeline test samples frames across expand and retract and asserts that no glyph rect intersects the notch rect.
- **Symmetry**: keep the one width rule (it's already right).

## 3 Motion

**Apple.**
- **Elasticity.** The Dynamic Island is "inspired by biological form and motion", with "a deliberate elasticity" (10194).
- **Springs.** They are the only animation that keeps position *and* velocity continuous, including when retargeted mid-flight, so interruptions "feel smooth and natural". A spring has two parameters, a perceptual duration and a bounce. Bounce 0 is "smooth". About 15% bounce "doesn't feel very bouncy yet, but the long tail feels a little more brisk" (WWDC23 10158).
- **Limits.** Live Activity animations have "a maximum duration of two seconds". The system performs no animations on an Always-On display with reduced luminance (Animating data updates; HIG).
- **Layout changes.** Animate existing elements to their new positions rather than removing and re-adding them. Avoid overlapping elements, and cross-fade the rest (HIG).
- **Text.** Text updates use a blurred content transition by default (Animating data updates).
- **Reduce Motion.** Cut automatic and repetitive animation, including zooming, scaling and peripheral motion (HIG Accessibility).
- **Restraint.** Motion should be brief and precise. Avoid adding motion to UI interactions that happen often (HIG Motion).

**Alcove.** The motion is marketed as "Fluid transitions". The changelog records:
- a blurred swipe-to-expand ("Improved swipe to expand animation to blur");
- progressive blur on the expanded view;
- "HUD overshoot";
- speed options for HUDs ("smooth/fast/instant").

It also records many fixes for stutter, "frame skip", "notch jump" and "left bounce when expanding". The lesson for qalm is that most of the perceived quality comes from removing glitches, not from the curve itself.

**qalm today.** `Views/IslandMotion.swift`:
- **One SwiftUI spring**, response 0.45 s with damping fraction 1 (no bounce).
- **Content swaps** fade in after the shape is 90% of the way, which is 0.279 s. They then fade in over 0.20 s while scaling 0.96 → 1, and fade out in 0.10 s.
- **Contractions** wait 0.05 s.
- **Panel resizing.** The panel grows to the union of the old and new frames before the morph. It shrinks only after the spring settles at 99.9% (0.66 s + 0.05 s = 0.71 s) (`Windows/IslandPanels.swift`, `place`). So no window resize happens per frame.
- **Charging, a timeline**: count-up 0.7 s, shimmer 0.9 s, total 2.5 s for connect and 1.6 s for disconnect.
- **Music bars** use Core Animation layers with `CASpringAnimation(perceptualDuration: 0.45, bounce: 0)` (`Views/IslandTransitions.swift`).
- **Reduce Motion**: a 0.2 s cross-fade, with no scale, spring or marquee.

**Gap.**
1. **It feels late and stiff.** Content waits 0.28 s, and the shape takes about 0.45 s with no brisk tail. The result reads as "slide, then text", not as one live morph.
2. **No blur in the hand-off.** Apple's text and Alcove's expand both use blur; qalm only scales and fades.
3. **Interruption is untested.** Retargeting mid-flight keeps velocity in SwiftUI, but no test samples a reversed hover, and the panel shrink timer could cut the shape off.
4. **120 Hz is unmeasured.** No one has checked that the morph reaches 120 Hz on ProMotion displays.

**Decision.** PR 3 implements these.

| Motion | Value |
|---|---|
| Expand (closed/wings → bar, bar → card, wing growth) | spring, perceptual duration **0.40 s**, bounce **0.15** (SwiftUI `.spring(duration: 0.40, bounce: 0.15)`, which is response 0.40, dampingFraction 0.85; `CASpringAnimation(perceptualDuration: 0.40, bounce: 0.15)`). Peak overshoot is 0.63%, at most 1.3 pt on a 200-pt side, which the 12-pt clearance in section 6 absorbs. |
| Contract (any shrink) | spring, **0.32 s**, bounce **0**. Never bounce on a shrink. 99% at 0.34 s, 99.9% at 0.47 s. |
| Content in | Starts when the shape has gone **50%** (≈0.10 s, derived from the spring, not hard-coded). Lasts **0.18 s** ease-out: opacity 0 → 1, scale 0.96 → 1, blur **4 pt → 0**. |
| Content out | **0.10 s** ease-in: opacity 1 → 0, blur 0 → 4 pt. The shape starts contracting 0.05 s after the fade begins. |
| Swap inside a fixed shape (new primary) | Old content out (0.10 s) and new content in (0.18 s), overlapping by 0.05 s. Elements present in both keep their identity and move, not re-enter (HIG). |
| Numbers (percent, volume, timer) | `.contentTransition(.numericText())`, within the shared spring. |
| Hover affordance | Keep the 1.03 content scale (`hoverContentScale`) during the dwell only. No shape change before the bar opens. |
| Panel resize | Keep: grow to the union first, then shrink once at 99.9% of the contract spring (now ≈0.52 s). A new target cancels a pending shrink. |
| Interruptible | Every new target retargets from the current presented value with its velocity, never from the model value. Timeline test: hover in, out at 0.15 s, in again at 0.25 s. The shape must be continuous (no jump of more than 1 pt between 8.3 ms samples) and the panel must never clip it. |
| Longest animation | ≤ 2 s for any one transition (Apple's cap). Only charging (2.5 s total, made of holds) and the marquee are longer, and they are timelines, not single animations. |
| Reduce Motion | 0.20 s ease-in-out cross-fade for the shape and content. No spring, scale, blur, count-up or marquee. Level values jump. |

How to implement it, following the tech note:
- **Shape**: keep the SwiftUI `IslandShape` with its fixed segment count (it's path-interpolable). Measure the morph on a ProMotion display with Instruments (Animation Hitches).
  - If it holds 120 Hz with zero hitches, keep it.
  - If it doesn't, move the outline to a `CAShapeLayer` animating `path` with the same `CASpringAnimation`. The render server then runs it off the main thread.
- **Blur**: SwiftUI `.blur`, active only during the 0.10–0.18 s fades. Metal isn't needed: no custom effect is planned.
- **PR 3 states what was used and why.**

## 4 Content rules

**Apple.**
- **Glanceable.** Show only the information that matters most. Don't use the island for ads.
- **Text.** Use large, heavier text, medium weight or more, and keep small text rare.
- **Abbreviate** rather than truncate.
- **Logos.** Show a logo mark without a container, never the whole app icon.
- **Color.** The background is opaque black with white text, and bold color carries identity. In Dark Mode a keyline surrounds the island; tint it to match the content with `keylineTint` (HIG; Creating custom views).
- **Privacy.** Avoid sensitive information, or show an innocuous summary (HIG).
- **Updates.** Update only when the content changes (HIG).

**Alcove.** The changelog records:
- a live waveform in the player's colors;
- marquee titles;
- colored and "contrast" outlines (1.7: "Added contrast outline (macOS 26+)", "colored outline support");
- options to hide labels or show percentages on HUDs.

**qalm today.**
- **Fill.** Pure black, white text, no stroke or shadow (`Views/IslandGlyphs.swift` `IslandStyle`; `IslandShapeSpec` doc).
- **Wings.** 13 pt medium with monospaced digits; 11 pt is the minimum; at most 8 characters.
- **Card.** Title 13 pt semibold, messages 12 pt (up to 3 lines), lines 11 pt.
- **Tones.** Orange for caution, red for warning, green for camera. Music bars take the player's tint.
- **Marquee.** Only in the card: 30 pt/s with a 1.5 s pause.
- **Labels.** The ambient bars are labelled "not live", so they never pass for real levels.

**Gap.**
1. **No keyline on the card.** On macOS 26 the menu bar is translucent and wallpapers vary, so a black card can blend into a dark wallpaper with no edge.
2. **Numbers swap without a transition.**
3. **Notice text shows during screen sharing** unless `island.hideWhileSharing` (default off) is set.

**Decision.**
- **Type sizes.** Keep 13 pt medium in the wings and the bar, with monospaced digits. 11 pt stays the floor. Never use a weight lighter than regular, and use medium or heavier for the primary value.
- **Short values.** At most 8 characters per wing. Use short units ("62%", "1:04", "312 nits" only in the bar). Reduce precision before truncating.
- **Logos.** App icons in the wings appear without a container. SF Symbols are preferred for system activities.
- **Keyline: on the card only.**
  - 1 px (0.5 pt on 2×) stroke on the part below the menu bar band.
  - Color: the primary's tint at 35% opacity, or white at 12% when the activity has no tint. With Increase Contrast, white at 40%.
  - Never on the closed shape, the wings or the bar: a line there would outline the hardware notch and show as a seam.
- **Live values** update when the value changes, never on a timer. Numbers use the numeric text transition (section 3).
- **Privacy.** While a screen share or recording is detected (the screen-recording source already exists), a notice's body is redacted to its app name and kind ("Messages: new message"). Titles of music and timers stay.

## 5 Behavior

**Apple.**
- **Start and update.** Start an activity at the expected moment. Update it only when there's new content.
- **Alerts** light the screen and briefly show the expanded presentation, then the island returns to compact. Use them only for essential updates (HIG; Displaying live data).
- **End and dismiss.** End an activity "immediately" when its task ends: the system "immediately removes it from the Dynamic Island". It can stay on the Lock Screen for up to 4 hours (`ActivityUIDismissalPolicy`). A summary is worth 15–30 minutes. Activities last at most 8 hours.
- **Tap** opens the app at the right place. **Touch and hold** shows the expanded view (HIG). On Mac, clicking an iPhone activity opens iPhone Mirroring.
- **Priority.** The highest `relevanceScore` gets the island; on a tie, the activity that "started first" wins. Others become minimal.
- **Several events** in one activity rotate in a single activity (HIG).

**Alcove.**
- Hover expands and a click expands fully. The ifun.de review describes hover enlarging it, with a tap enlarging it further.
- A sideways trackpad swipe cycles activities or skips tracks. A middle click cycles.
- QuickPeek shows briefly on events.
- An option ("disable expand while inactive") turns off expanding while nothing is live.
- The changelog fixes hover bugs: "inverted expand issue on hover to expand", "expand state being stuck after hover", "race condition hover freeze".

**qalm today.**
- **Pointer** (`Windows/IslandPointer.swift`):
  - A click toggles the bar. The chevron opens the card.
  - "Open details on hover" (`island.expandOn`, **default `click`**, `IslandSettings.swift`) opens the bar after a 0.25 s dwell. Only real movement counts: `entered(intent: false)` is ignored.
  - A hover-opened bar closes 0.35 s after the pointer leaves. A pinned (clicked) bar or card closes 3 s after it leaves.
  - Whatever is open also closes on another app's activation, a Space change, Esc (only when the panel receives it) or an action.
- **Events** (`IslandController.swift`) play the bar for 3 s. One run lasts at most 6 s, each kind plays at most once per 30 s, and nothing plays in Focus.
- **Ranking** (`Arbiter/IslandRanking.swift`, `IslandArbiter.swift`):
  - Classes go urgent, then transient, then ongoing, with a rank inside each class.
  - Ties among ongoing activities go to the most recently started.
  - There's one primary, at most 2 badges (privacy always holds one) and 3 tray rows.
  - Minimum dwell is 0.8 s, and the queue holds 3 for at most 5 s.
- **Durations**:

  | Event | Shown for |
  |---|---|
  | volume / brightness | 1.5 s |
  | plug | 2.5 s |
  | unplug | 1.6 s |
  | alert | 8 s |
  | notice | 8 s |

**Gap.**
1. **Hover doesn't open the bar by default.** The owner wants it to; it's off because the default is `click`. The dwell (0.25 s) and close delay (0.35 s) are slightly slower than the owner's targets (0.15–0.2 s and about 0.3 s).
2. **A pinned bar ignores clicks** elsewhere in the same app or on the desktop: it waits 3 s (#100 known limit).
3. **Ties** go to the newest activity, not the first started as Apple does. This is kept on purpose: on a Mac the newest is usually what the user just started, and the 3-s event bar already shows it.

**Decision.**
- **Hover** is the default, with the stored choice kept (PR 1c):
  - It opens **the bar only, never the card**.
  - The dwell is **0.18 s** after real pointer movement inside the shape. A wing growing under a resting pointer never counts.
  - The bar closes **0.30 s** after the pointer leaves. The pointer must stay outside for all 0.30 s, so grazing the edge doesn't cause a twitch.
  - After the user closes it while the pointer is inside, there's no reopen until the pointer leaves (keep `suppressDwellUntilExit`).
- **Click** on the wings or bar pins the bar. A second click closes it. A pinned bar closes 3 s after the pointer leaves, or at once on a click anywhere else (see section 6). The **chevron** opens the card.
- **Event bar** = Apple's alert expanded: keep 3 s, a 6-s run cap and 30 s per kind. Nothing plays in Focus or in full screen. An event bar that's showing hands over to the hover bar without re-animating if the pointer arrives.
- **Ending.** When an activity ends, its wings go immediately; the next primary takes over with the swap motion. No summary lingers in the Island. The card's tray may show the last state for 15 min, no longer.
- **Priority**: keep the classes and ranks, with one primary and 2 badges. Ties go to the newest (a deliberate deviation, see Gap 3).

## 6 Non-interference

**Apple.**
- **Above apps.** The island "floats on a layer above apps". Apps must not draw UI that points at it or interacts with it (10194).
- **The menu bar.** On macOS, when space is short "the system prioritizes the display of menus and essential menu bar extras" (HIG Menu bar).
- **Full screen.** The menu bar hides until it's revealed (HIG Menu bar).
- **Privacy indicators** are dots or arrows "to the right of Control Center" in the menu bar (Mac User Guide).

**Alcove.** Alcove offers:
- "Hide in fullscreen", which replaced an earlier "disable in fullscreen";
- "Hide in Mission Control";
- "Prevented expanded from overlapping with notifications" (1.7);
- "Prevented notch from overlapping menubar on non notch displays".

Readers of the ifun.de review report that it sometimes covers app menus and, on a second display in full screen, a toolbar. That's the failure qalm must not repeat.

**qalm today.**
- **The panel never takes focus.** It's one borderless, non-activating panel per display at level `.statusBar + 1`, with `canBecomeKey == false` and `[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]` (`Windows/IslandPanels.swift`).
- **No global monitors.** The panel's frame equals the shape's bounding box, so clicks beside it go through, and nothing is tracked outside its own tracking area.
- **Occupancy.** Status items are read from `CGWindowListCopyWindowInfo` (layer 25). The left menu span comes from Accessibility. There's a 12-pt clearance (`occupancyMargin`).
  - Idle faces treat an unknown span as no room.
  - **Live wings may cover status items on the right**, and the bar defaults to 180 pt when nothing is measured (`IslandPlanner.liveWings`, `bezel`).
- **Full screen** (`MenuBarPresence`): live activities only, never auto-open. A window covering the display counts as full screen.
- **Privacy indicators aren't located.**

**Gap.**
1. **Privacy indicators** could be covered by any state.
2. **System status items** (Control Center, clock) could be covered by live wings.
3. **Without Accessibility**, the 180-pt bar may briefly cover a menu title.
4. **A pinned bar** doesn't close on a click elsewhere in the same app.
5. **Full-screen apps that draw under the band** (games with "fill" scaling) can still get urgent wings over their content.

**Decision.** The hard rules, which PR 4 checks:
- **Privacy indicators and Control Center** (PR 1b):
  - **Locate** them without Accessibility: windows from `CGWindowListCopyWindowInfo` at the status layer owned by Control Center or SystemUIServer, or by the indicator's owner. Check this on macOS 26, including when the indicator sits right beside the notch.
  - **Shrink.** If an indicator is within reach of a wing, both wings shrink equally to stop 12 pt short (the clearance covers the expand overshoot of ≤ 1.3 pt).
  - **Fall back.** With under 36 pt left, the Island stays closed: content appears on click, in the card, below the indicator row.
  - **Re-measure** when an indicator appears or disappears. When the mic starts, the wings give way within one frame, with no flash over the indicator.
  - **Test**: a property test asserts that no Island rect ever intersects a privacy-indicator rect.
- **Status items.** System-owned status items are never covered in any state. Third-party items may be covered only by the 3-s event bar (PR 1b).
- **Without Accessibility** (left span unknown), *events* play the bar at the live wing width (≤ 90 pt). The 180-pt bar opens only on the user's own hover or click (PR 4).
- **Menus in use.** This is met by the window level: menus (`kCGPopUpMenuWindowLevel`, 101) draw above the Island (26), and menu tracking takes the mouse. The Island never grows over a menu *title* (section 2 occupancy). Hover dwell and event bars still don't start while a pop-up menu window is on this display. That's checked with one `CGWindowList` read when the dwell or event fires, never by polling.
- **Full screen.**
  - In a full-screen Space the Island stays within the black band beside the notch. Live wings are allowed there; event bars and hover aren't.
  - When the frontmost window covers the whole display, band included, the Island stays **closed**. Urgent items wait for the card or for the exit from full screen.
  - **macOS can't meet** "show urgent items without covering content" here: there's no free pixel to use. qalm chooses not to cover.
- **Focus, clicks and keys.**
  - The panel never becomes key or main and never activates qalm.
  - A pinned bar or card closes on a click anywhere else. A global *mouse-down* monitor, which needs no permission, is installed only while something is pinned and removed when it closes (PR 4).
  - **macOS can't meet** "Esc closes it" for a panel that is never key without a global key monitor, which needs Input Monitoring or Accessibility. qalm keeps no key monitor. Esc works only when the panel happens to receive it, and moving the pointer away or clicking elsewhere closes everything.
- **System HUDs and notifications.** The card (420 pt, centered) doesn't overlap the top-right banner and HUD area on any built-in display. If a NotificationCenter window ever intersects an Island rect, the Island yields: the event bar ends early and the card stays only if pinned.
- **Screen sharing.** `island.hideWhileSharing` stays an option, plus the redaction in section 4.

## 7 Accessibility

**Apple.**
- **VoiceOver.** Describe the interface for VoiceOver.
- **Reduce Motion.** Respect it by reducing automatic and repetitive motion, scaling and zooming. Never make motion the only carrier of information.
- **Increase Contrast.** Meet 4.5:1 contrast for text up to 17 pt, or provide a higher-contrast scheme under Increase Contrast.
- **Assistive input.** Support Full Keyboard Access and Switch Control (HIG Accessibility; HIG Motion).

**Alcove.** The changelog lists a "contrast outline (macOS 26+)". Nothing else public is relevant.

**qalm today.**
- **Reduce Motion** is honored everywhere through `hudRendering.accessibility.reduceMotion`: a cross-fade, no marquee, no breathing; live levels still update.
- **VoiceOver.** The Island has a label and a hint (`Views/IslandView.swift`). The music bars never claim to be "live" unless they are.
- **Contrast.** `increaseContrast` and `differentiateWithoutColor` exist in `HUDAccessibility` (QalmCore) but the Island never reads them. Secondary text is white at 60% on black, about 7.5:1. The track is white at 22%.
- **No announcements.** Nothing is announced when an urgent item or notice becomes primary (audit d).

**Gap.**
1. No VoiceOver announcements.
2. No Increase Contrast or Differentiate Without Color variants.
3. The never-key panel can't be reached from the keyboard.

**Decision** (PR 4):
- **Announcements.** When an urgent item or notice becomes primary, post `NSAccessibility` `.announcementRequested`: high priority for urgent items, medium for notices. At most one per 2 s. Never for volume, brightness or music ticks.
- **Increase Contrast**:

  | Element | Normal | Increase Contrast |
  |---|---|---|
  | secondary text | white 60% | white 80% |
  | track | white 22% | white 40% |
  | card keyline | as in section 4 | white 40% |
  | wings and bar | no stroke | no stroke (they sit on the black band beside the notch) |

- **Differentiate Without Color.** Caution and warning tones add an exclamation glyph, and the camera and mic glyphs stay different shapes. The bars' tint is never the only signal.
- **Reduce Motion**: as in section 3. Hover still opens the bar, with a cross-fade.
- **Keyboard and VoiceOver users** reach the Island's content through the menu bar item. While VoiceOver runs, actionable notices are also routed to the keyable toast (audit d). **macOS can't meet** keyboard focus on the Island itself without making it key, which would steal focus. qalm chooses not to.

## 8 Performance and energy

**Apple.**
- **Updates.** Update only on new content. ActivityKit data is capped at 4 KB.
- **Animations** last at most 2 s, and none run on a reduced-luminance Always-On display. The system budgets updates (Displaying live data; Animating data updates).
- **Springs.** Don't wait for a spring's *settling* duration for user-facing changes: it's unpredictable (10158).

**Alcove.** Its live waveform is quoted at "0-1% Total CPU" (1.7). Its changelog also fixes "loop causing high CPU usage", a "calendar filtering CPU hog" and artwork memory use. That's evidence that idle cost is where Island apps regress.

**qalm today.**
- **Event-driven.** No polling; delays are one-shots from an injected scheduler (`IslandPointer`, `IslandController`).
- **Music bars** run on Core Animation with no SwiftUI body per frame:

  | Bars | Rate |
  |---|---|
  | live | display link capped at 30 fps |
  | ambient | layer animations at 8–20 fps |

  They stop when hidden, occluded or detached, and in Low Power Mode. PR 1 (#102) fixes an occlusion false-positive.
- **Charging** redraws up to 30 Hz, and only until its reveal ends.
- **The panel** is resized only at the start and at settle.

**Gap.**
1. **No budgets are stated or tested** for idle wakeups or transition frame rate.
2. **Shrink timing.** The panel shrink waits for 99.9% settle (0.71 s). That's fine, but it must be derived from the new contract spring.

**Decision.** These budgets go into PR 4's checklist, and PR 3 must not regress them:

| State | Budget |
|---|---|
| Idle (nothing live, closed) | **0** timers, display links or wakeups per second from the Island; **0%** CPU. Test: no display link or repeating animation exists at rest. |
| Wings static (charging, timer) | 0 display links. A timer's text updates once per second through the system clock text, not a repeating timer of our own. |
| Music live | ≤ 30 fps, ≤ **1%** of one core on Apple silicon. Ambient ≤ 20 fps. All stop when occluded, hidden or in Low Power Mode, and when not playing. |
| Transition | 120 Hz on ProMotion with 0 hitches in Instruments. No window resize per frame. Each one-shot lasts ≤ 0.52 s (the contract settle). |
| Memory | No artwork cached beyond the current primary and one tray row. |

Further rules:
- **Low Power Mode**: shape springs stay because they're cheap and brief. Blur hand-offs are dropped (cross-fade only), and bars rest.
- **Shrink timing.** Never wait for settling for anything the user sees: content-in starts at 50% progress. Only the invisible panel shrink waits for 99.9%.

---

## Prioritized gaps

Ranked by user impact. "PR" is where each gap closes.

| # | Gap | Section | PR |
|---|---|---|---|
| 1 | Island may cover macOS privacy indicators or Control Center in some state | 6 | **PR 1b** |
| 2 | Hover doesn't open the bar by default; dwell 0.25 → 0.18 s, close 0.35 → 0.30 s; never the card on hover | 5 | **PR 1c** (queued before PR 2) |
| 3 | Text slides under the notch during expand and retract: mask to the wing regions, fade before the shrink | 2 | **PR 2** |
| 4 | Closed shape isn't pixel-aligned with the hardware notch (ear inset, guessed radius) | 2 | **PR 2** |
| 5 | Bottom radius steps between modes (10/12/10): one `R_notch` for closed, wings and bar | 2 | **PR 2** |
| 6 | Morph feels late and stiff: expand 0.40 s / bounce 0.15, contract 0.32 s / bounce 0, content in at 50% | 3 | **PR 3** |
| 7 | Content hand-off: blur 4 pt + scale + fade, numeric text transitions, keep shared elements | 3, 4 | **PR 3** |
| 8 | Interruption and 120 Hz unverified: timeline test plus Instruments; move to `CAShapeLayer` only if needed | 3 | **PR 3** |
| 9 | Live volume and brightness in the Island (event-driven, every key press) | 1, 5 | **PR 1b** |
| 10 | Status items: system-owned never covered; third-party only by the 3-s event bar | 6 | **PR 1b** |
| 11 | Content padding on the notch side 6 → 2 pt (snug to the notch); concentric inner radius 8 in the card | 2 | **PR 3** |
| 12 | Card keyline (tinted, 1 px, card only); card height in short (≤ 160) or tall (≥ 200) class only | 1, 4 | **PR 3** |
| 13 | Pinned bar or card closes on any click elsewhere (mouse-down monitor only while pinned) | 6 | **PR 4** |
| 14 | Without Accessibility, events play the bar at live wing width; 180 pt only on hover or click | 6 | **PR 4** |
| 15 | VoiceOver announcements; Increase Contrast and Differentiate Without Color variants | 7 | **PR 4** |
| 16 | Full screen: stay closed when an app covers the band; no event or hover bars in full-screen Spaces | 6 | **PR 4** |
| 17 | Redact notice bodies while the screen is shared or recorded | 4 | **PR 4** |
| 18 | Performance budgets as tests (0 idle wakeups, ≤ 1% bars, 0 hitches) | 8 | **PR 4** (PR 3 must not regress) |

**PR 3 closes** 6, 7, 8, 11 and 12. It depends on PR 2's single `R_notch` and wing masks (3–5), and its spring overshoot depends on PR 1b's 12-pt clearance (1, 10). **Waiting:** 1, 9 and 10 for PR 1b; 2 for PR 1c; 3–5 for PR 2; 13–18 for PR 4.
