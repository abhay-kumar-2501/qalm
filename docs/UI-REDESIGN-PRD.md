# qalm UI/UX redesign: product requirements

Status: draft for implementation on branch `claude/feat-ui-redesign`. Date: 2026-12-02.

Scope: every user-facing surface of the qalm macOS menu bar app, one unified design system ("Stillwater", token schema v1) that replaces both systems in the code today (`HUDTheme` and the `Native*` tokens), a shared component kit, a new opt-in desktop element, and a shared render kit that produces PNGs of every surface.

How to read this with the other docs:

- `docs/BRAND.md` still owns the name, voice, wordmark, logo and app icon (sections 1 to 8, 11, 12). This PRD supersedes BRAND.md sections 9 and 10 and `docs/V2-SPEC.md` section 5 wherever they differ on look. Behaviour, shortcuts, budgets and coexistence rules in `docs/MVP-SPEC.md` and `docs/V2-SPEC.md` are unchanged.
- `docs/PRD.md` and `docs/specs/00-architecture.md` describe an unrelated operating system and are ignored.
- Section numbers here are stable; implementation PRs cite them (for example "UI-PRD 4.9").

Contents: 1 Goals, non-goals, principles. 2 Users and jobs. 3 Visual language. 4 Component kit. 5 Surface specs. 6 Desktop element. 7 Accessibility and localisation. 8 Performance budgets. 9 Coexistence compliance. 10 Render kit. 11 Implementation plan. 12 Risks and open questions. 13 Acknowledgements and licences.

---

## 1. Goals, non-goals, principles

### 1.1 The problem

The owner dislikes the current UI. Looking at `docs/screenshots/`, the reasons are concrete:

1. **Two looks in one app.** Most panels use system greys with the default blue accent; the Island, the menu bar readout tints, parts of Telemetry, Autopilot and Automations still use the older sage `HUDTheme`. Nothing looks like it belongs to the same product.
2. **No identity.** The native panels are indistinguishable from any stock SwiftUI utility: flat `.quaternary` cards, stock segmented controls, stock sliders. The documented brand (still pond, one ripple) is almost invisible.
3. **Glass is used as a background, not a design.** Every panel is one sheet of `NSGlassEffectView` with flat grey boxes on top. There is no layering, so text contrast depends on the wallpaper and the glass adds nothing.
4. **Data is not typeset.** Numbers, units and labels share one size and weight in many places (Control panel percentages, Claude telemetry tiles), so nothing reads at a glance.
5. **Inconsistent parts.** Each feature has its own row, chip, footer, toast and progress treatment.

### 1.2 Goals

| # | Goal | Measured by |
|---|---|---|
| G1 | One design system. Every surface draws only from Stillwater tokens and kit components | No `HUDColor`/`HUDFont`/`NativeMetrics`/`NativeType` use outside the legacy shim files after the in-scope phases (grep test, section 8.3) |
| G2 | A distinctive, calm identity that looks at home on macOS 26 | Owner review of `docs/screenshots/redesign/` for every in-scope surface in light and dark |
| G3 | Every element serves an everyday job | Each surface section states its job; anything without one is listed under "cut" |
| G4 | Legible on any wallpaper, in light and dark, with every accessibility setting | Contrast unit tests (3.2.4) and the render matrix (10.4) |
| G5 | No footprint regression; idle cost stays near zero | Section 8 budgets, each with a test |
| G6 | Future-proof seams | Versioned theme schema, kit API manifest test, desktop face protocol |
| G7 | qalm is visible on the desktop itself, without branding | Section 6, opt-in, tested click-through and idle cost |
| G8 | Designers and reviewers can see every surface without running the app | One command renders all surfaces to PNG (section 10) |

### 1.3 Non-goals

- No change to behaviour contracts: hotkey ids and defaults, verb ids, metric and activity ids, existing `settings.json` keys, `FeatureModule`/`CommandProvider`/`AppContext` shapes, isolation rules. New settings keys are additive only.
- No new features except the desktop element and an Appearance setting. No new data collection, no network use.
- No new dependencies, fonts, images, audio or resource bundles. All UI stays code; icons stay SF Symbols plus glyphs drawn in code.
- No sound design (sound stays off; the synthesised sounds in BRAND.md 10.6 are not part of this work).
- No Xcode-only technology: no WidgetKit, no app extensions, no asset catalogs, no Icon Composer.
- No redesign of the wordmark, logo or app icon.
- No pixel-golden test suite (glass cannot be captured offscreen; see 10.5).

### 1.4 Principles

These decide every argument later in the document. In order of priority:

1. **Coexist.** qalm adds to macOS and never competes with it: no focus stealing, no intercepted input, no blocked menu bar click, no system setting written by the UI layer (section 9).
2. **Useful before beautiful.** An element earns its place by doing a job a person has on an ordinary day. Decoration that looks like function is cut.
3. **Still by default.** Nothing moves without a cause; every animation is one-shot, runs only while its surface is visible, and has a Reduce Motion form. Nothing repeats forever.
4. **Glass frames, paper holds.** Liquid Glass is the control and navigation layer. Content sits on a near-opaque sheet inside it. Text contrast never depends on the wallpaper.
5. **Numbers are typeset.** Tabular digits, a unit on every value, a clear size step between value, unit and label, fixed widths so nothing jitters.
6. **One accent, earned state colour.** Pond is the only interaction colour. Moss, honey and clay appear only when a state is real, and never without a word or glyph.
7. **Follow the Mac.** System appearance, accessibility settings, standard controls where they exist, standard keys.
8. **One part, one job, everywhere.** A row, chip, toast or progress line looks and behaves the same in every feature because it is the same kit component.

---

## 2. Users and jobs to be done

### 2.1 Who

One person at a MacBook (the reference machine is a notched MacBook Air on macOS 26, sometimes with one external display), who works mainly from the keyboard, keeps many windows open, uses Claude daily and does not want another app asking for attention.

### 2.2 Jobs, and the surface that serves each

Every surface in section 5 names one of these jobs. A surface with no job is not built.

| Job id | "When I ..., I want to ..., so that ..." | Primary surface | Frequency |
|---|---|---|---|
| J1 Launch and find | need an app, file, window, command or quick answer; get it in a few keystrokes without leaving the keyboard | Command bar | Many times an hour |
| J2 Arrange | have windows in the wrong place; put them right by key | Snap keys, ghost, picker, switcher | Many times an hour |
| J3 Paste again | copied something earlier; find and paste it | Clipboard timeline | Several times an hour |
| J4 Ask | have a question or text to improve; ask Claude in place without switching apps | Claude chat, selection popover | Several times a day |
| J5 Glance | wonder about battery, heat, volume, a timer; know without opening anything | Island, menu bar readout, desktop element | Constant, passive |
| J6 Adjust | need a different output device, volume, dimming or to keep the Mac awake; change it in one step | Quick controls | A few times a day |
| J7 Keep time | am timing tea, a focus block or a meeting; start it fast and be told when it ends | Plan & time, Island timer, desktop element | A few times a day |
| J8 Understand | feel the Mac is hot, slow or draining; see why, with sources | Telemetry | Weekly |
| J9 Delegate | have a multi-step chore; hand it over, watch it, approve what matters, stop it at once | Autopilot panels | Weekly |
| J10 Capture | see text or a colour on screen; get it onto the clipboard | Capture tools | Weekly |
| J11 Automate | repeat a routine; make a rule once | Automations (in Settings) | Monthly |
| J12 Weigh | want a rough weight; use the trackpad | Scale | Rarely |
| J13 Set up and trust | install, grant permissions, change shortcuts, check what leaves the Mac | Onboarding, Settings, cheat sheet, notices | Once, then rarely |

### 2.3 What the jobs imply for design

- J1 to J3 are speed jobs: the surface must appear within one frame budget of the hotkey, never animate in a way that delays typing, and be fully operable by keyboard.
- J5 is a peripheral job: the surface must be readable in under a second, must not move unless something changed, and must cost nothing while idle.
- J4 and J9 are trust jobs: the surface must always show what is happening, what it will do next, what it cost, and how to stop it.
- J8 is a study job: density is welcome, but every number needs its unit, source and age within one step.

---

## 3. Visual language: Stillwater v1

One system, one set of tokens, one theme value. It replaces `HUDTheme` (`Sources/QalmCore/UI/HUD/`) and the `Native*` tokens (`Sources/QalmCore/UI/Native/`).

### 3.1 Identity in one paragraph

**A sheet of paper held in a frame of glass, with one ripple.** Each panel is a Liquid Glass frame that carries the controls (search field, tabs, key hints) and picks up the wallpaper; inside it, content sits on a near-opaque, faintly green-grey sheet where text is always legible. Numbers are set large in SF Pro Rounded with tabular digits; labels are small and lowercase. There is one accent, pond (a quiet teal). State is shown by a drop and its rings, not by coloured dots. Progress is always a thin line at an edge, the waterline, never a spinner. Confirmation is one ring leaving the point of action. Everything else is still.

The five signatures, each with a job:

| Signature | What it is | Job |
|---|---|---|
| Frame and sheet | Glass chrome around an inset paper sheet (3.5) | Wallpaper-aware beauty without wallpaper-dependent contrast |
| Typeset numerals | Rounded tabular numerals, small lowercase unit and label (3.3) | Values readable at a glance (J5, J8) |
| Ripple state glyph | Drop, drop plus one ring, drop plus two rings (4.19) | State without relying on colour |
| Waterline | 2 pt progress line on the top or bottom edge of a container (4.27) | One progress idiom; no spinners, no shimmer |
| One-ring confirmation | A single 0.9 s ring from the control that acted (3.7) | Confirms an action without a banner |

What was deliberately rejected: gradient text, animated mesh or aurora backgrounds, infinite shimmer, pulsing status dots, animated borders, dock-style magnification, cursor-following spotlight glows, glass on glass, drop shadows inside panels, breathing loops (retired, see 3.7.4).

### 3.2 Colour

#### 3.2.1 Palette (theme `pond`, the default)

The hex values of the core tokens are carried over from BRAND.md section 9 unchanged, because they are already contrast-tested and are the brand. What changes is that every surface now uses them, and five tokens are added for the frame-and-sheet model.

| Token | Light | Dark | Use |
|---|---|---|---|
| `canvas` | `#F2F5F3` | `#0E1615` | Normal windows (Settings, onboarding) |
| `panel` | `#F8FAF9` | `#141D1C` | Colour of the sheet and of opaque panels |
| `raised` | `#FFFFFF` | `#1B2725` | Cards on a sheet, hovered rows |
| `inset` | `#E9EEEB` | `#0A100F` | Wells, chart beds, text fields, code blocks |
| `void` | `#000000` | `#000000` | Island body only |
| `hairline` | `#DCE4E0` | `#22302D` | Dividers |
| `lineStrong` | `#B4C3BD` | `#3A4C48` | Card edges, gauge tracks |
| `textPrimary` | `#1D2826` | `#E6EEEB` | Values, titles, body |
| `textSecondary` | `#485753` | `#A8B8B3` | Labels, units, secondary lines |
| `textTertiary` | `#5E6D68` | `#82948E` | Captions, ticks, key hints |
| `accent` | `#2C6E63` | `#8CC7BA` | Selection, links, live data, primary button fill |
| `onAccent` (new) | `#FFFFFF` | `#0E1615` | Text and glyphs on an accent fill (5.97:1 light, 9.61:1 dark) |
| `brand` | `#559286` | `#7FB5A9` | Large fills and the mark only; never text |
| `series2` (was `dusk`) | `#5F5B91` | `#ABA7DA` | Second data series (dashed) |
| `series3` (was `muted`) | `#6B6A5F` | `#BDB5A2` | Third data series |
| `normal` | `#2F7150` | `#86C9A1` | Normal state, sparingly |
| `caution` | `#855A0B` | `#DDB069` | Caution state |
| `warning` | `#A8443A` | `#E79385` | Warning state, destructive actions |
| `hcLine` | `#5E6D68` | `#82948E` | Lines under Increase Contrast |
| `hcTextSecondary` | `#33413E` | `#CBD7D3` | Secondary text under Increase Contrast |

Derived tokens (computed from the above, never authored separately):

| Token | Definition | Use |
|---|---|---|
| `sheet` (new) | `panel` at 94% opacity (both appearances) | The content sheet inside a glass frame |
| `selection` (new) | `accent` at 14% (light) or 20% (dark) over the surface beneath | Selected row, selected tile, user chat bubble |
| `hover` (new) | `textPrimary` at 5% (light) or 7% (dark) | Hovered row or control |
| `frameTint` (new) | `panel` at 30% (light) or 36% (dark) | Tint handed to the glass (`NSGlassEffectView.tintColor`, `Glass.regular.tint`) |
| `lensScrim` (new) | `panel` (light) or `canvas` (dark) at 62% | Desktop element disc under its content (6.5) |
| `accentWash` | `accent` at 10% | Chip fills, filled sparkline bed start |
| `stateWash(s)` | state colour at 12% | Background of a caution or warning status line |

#### 3.2.2 Theme `system`

A second built-in theme for people who want qalm to follow their macOS accent: `accent` is `NSColor.controlAccentColor` and `onAccent` is white or black by luminance, with every other token unchanged (so text contrast guarantees still hold; the accent contrast guarantee becomes 3:1 for graphics only, and accent-coloured text falls back to `textPrimary` with an underline for links). Setting: `appearance.theme` = `pond` (default) | `system`, in Settings > General > Appearance. This is an additive key; `AppearanceSettingsMigration` is untouched.

#### 3.2.3 Rules

- One accent. `series2` and `series3` are for charts only.
- State colour appears only on a status glyph, a state word, a threshold mark, the value that crossed it, or a status line's wash. A panel in a normal state shows no colour except pond.
- State is never colour alone: always the ripple glyph (4.19) and a word available to VoiceOver.
- Token text colours are for `sheet`, `raised`, `inset`, `panel` and `canvas`. On the glass frame, text and glyphs use the system vibrant hierarchy instead (`.primary` and `.secondary` foreground styles, which adapt to what is behind the glass), at 11 pt medium or heavier; never `.tertiary`, never long text. Dense or small regular-weight text always sits on a sheet, card or well.
- In a selected row, tertiary text is promoted to `textSecondary` (tertiary on `selection` is below 4.5:1).
- Gradients are allowed in exactly three places: the fill under a chart line (12% to 0%), the Island's existing edge fade, and the render kit's sample wallpapers. Nowhere else.
- Privacy indicators keep macOS meanings: microphone honey (`caution`), camera moss (`normal`).
- The Island always uses the dark token set on `void`.

#### 3.2.4 Contrast guarantees (unit-tested)

Ratios are WCAG 2.x. `sheet` is tested in the worst case, composited over pure black (light appearance) and pure white (dark appearance), which is harsher than any glass can be:

| Text on worst-case `sheet` | Light (`#E9EBEA`) | Dark (`#222B2A`) |
|---|---|---|
| `textPrimary` | 12.68 | 12.35 |
| `textSecondary` | 6.35 | 7.06 |
| `textTertiary` | 4.54 | 4.57 |
| `accent` | 4.99 | 7.63 |
| `caution` / `warning` / `normal` | 5.06 / 4.94 / 4.87 | 7.28 / 6.19 / 7.56 |

On opaque `panel`, `raised` and `inset` the BRAND.md 9 ratios apply (all text at least 4.63:1). On `selection` over `panel`: primary 11.93 / 9.45, secondary 5.97 / 5.40 (light / dark). The 94% sheet opacity is the lowest value at which tertiary text passes in the worst case; do not lower it.

Test `ThemeContrastTests` (replaces the contrast part of `HUDTokenTests`) recomputes every figure above for every built-in theme and fails below 4.5:1 for text and 3:1 for meaning-carrying graphics.

### 3.3 Typography

System fonts only. Three families with fixed roles: **SF Pro Rounded** for numerals, titles, labels and keycaps (the wordmark's nearest relative; this is the identity); **SF Pro** for anything read as language; **SF Mono** for dense data and code. All numerals use tabular digits (`.monospacedDigit()`).

| Token | Family | Size / line (pt) | Weight | Tracking | Use |
|---|---|---|---|---|---|
| `display` | Rounded | 34 / 40 | light | -0.4 | Onboarding and About headline, one per screen |
| `numeralXL` | Rounded, tabular | 48 / 52 | light | -0.6 | The single giant value: timer dial, scale grams |
| `numeralL` | Rounded, tabular | 30 / 34 | regular | -0.3 | Hero value on a card, command bar answer, desktop element |
| `numeralM` | Rounded, tabular | 20 / 24 | medium | -0.1 | Stat tile value, Island value |
| `field` | SF Pro | 22 / 28 | regular | 0 | Command bar input |
| `title` | Rounded | 15 / 20 | semibold | 0 | Panel and card titles |
| `rowTitle` | SF Pro | 14 / 20 | medium | 0 | List row titles |
| `body` | SF Pro | 13 / 18 | regular | 0 | Prose, row subtitles, settings text (prose line height 19) |
| `headline` | SF Pro | 13 / 18 | semibold | 0 | Emphasis within body, table headers |
| `value` | SF Mono | 15 / 20 | medium | 0 | Readout values in dense instruments |
| `data` | SF Mono | 12 / 16 | regular | 0 | Data rows, tables, step logs |
| `code` | SF Mono | 12 / 17 | regular | 0 | Code blocks |
| `label` | Rounded | 11 / 14 | medium | +0.3 | Field labels, units beside numerals, state words, chips, section headers; drawn lowercase |
| `caption` | SF Pro | 11 / 14 | regular | 0 | Meta, footers, timestamps |
| `keycap` | Rounded | 11 / 14 | semibold | 0 | Key hints |
| `micro` | SF Mono | 10 / 12 | medium | +0.2 | Chart ticks and source lines; the minimum size anywhere (raised from 9) |
| `menuBar` | SF Mono | 11 | medium | 0 | Menu bar readout (AppKit attributed title) |

Rules:

- **Value, unit, label.** A value is a numeral token; its unit is `label` in `textSecondary`, separated by a thin space, baseline-aligned; its label is `label` above or below. Example: `82` (numeralL) `%` (label) over `battery` (label). Units keep their case (`W`, `°C`, `GB`); only labels are lowercased, by `.textCase(.lowercase)`, never by changing strings.
- Fixed widths per metric (existing `HUDFormat` rules, moved to `QFormat`) so values never shift neighbours.
- Values change with `.contentTransition(.numericText(value:))`; countdowns with `.numericText(countsDown: true)`.
- Paragraphs are never Rounded or Mono.
- Floating panels use fixed sizes (they are instruments); Settings, onboarding and the Claude transcript scale with the system text size setting through `@ScaledMetric` on `body`, `rowTitle` and `code` (cap 1.5x).

### 3.4 Space, shape, radius

- **Grid:** 4 pt. Tokens `s1` 2, `s2` 4, `s3` 8, `s4` 12, `s5` 16, `s6` 24, `s7` 32, `s8` 48.
- **Standard insets:** frame gutter 8 (glass visible between frame edge and sheet); sheet padding 12 (lists 6); card padding 16 (compact 12); gap between cards 12 (compact 8); row height 40 (compact 32, tall two-line 52); control height 28 (large 36, small 22).
- **Corners** are `.continuous` and concentric: inner radius = outer radius minus the gap, never under 4.

| Token | Value | Use |
|---|---|---|
| `frame` | 24 | Every floating panel's glass frame |
| `frameCompact` | 18 | Panels 360 pt wide or narrower: notices, quick controls, quiet Autopilot panels, selection popover |
| `sheet` | 16 (10 in a compact frame) | The content sheet (frame minus gutter) |
| `card` | 12 | Cards and wells on a sheet |
| `control` | 8 | Buttons, fields, rows, tiles |
| `chip` | capsule | Chips, pills, toggles, status pills |
| `keycap` | 5 | Key hints |
| Island | existing `IslandConstants` (6/10, 7/12, 12/22) | Hardware-matched; unchanged |

- **Strokes:** hairline 1 pt snapped to the pixel grid (0.5 pt at 2x), data line 1.5, gauge and ring 3 (6 on the timer dial), waterline 2; round caps and joins.
- **Separation:** a hairline or a one-step surface change, never both, never an inner shadow.

### 3.5 Materials and layers

The layer model, bottom to top. A surface uses each layer at most once; glass is never placed on glass.

| Layer | What | Material | Carries |
|---|---|---|---|
| L0 Frame | The panel window body | macOS 26: `NSGlassEffectView` style `.regular`, `tintColor = frameTint`, corner radius `frame`. macOS 15 fallback: `NSVisualEffectView` `.popover`, behind-window blending, plus `panel` at 60% | Field, tab bar, toolbar, action bar, gutters |
| L1 Sheet | Inset rounded rect inside the frame, 8 pt gutter | Flat `sheet` (94% `panel`) | Lists, transcripts, pages, forms |
| L2 Card / well | On the sheet | Flat `raised` (card) or `inset` (well) | Grouped content, charts, code |
| L3 Popover | Above the panel content (action panel, menus, tooltips) | Glass in its own `GlassEffectContainer`, with shadow `e2`; it floats over the sheet, not over frame glass | Transient choices |

Small panels made of modules (quick controls, notices, quiet Autopilot panels) skip the single sheet and place several `sheet`-coloured cards directly on the frame, Control Centre style, with 8 pt glass gutters between them.

SwiftUI glass use is limited to controls that float on the frame or over content: `QButton` glass styles (`.buttonStyle(.glass)` / `.glassProminent`), the segmented control's selected pill and the prompt bar (`glassEffect(.regular.interactive(), in: .capsule)`), grouped in one `GlassEffectContainer` per bar so shapes can merge and morph with `glassEffectID`. Budget: at most 6 glass layers per surface including the frame (tested, 8.2).

Wallpaper awareness comes from the frame: gutters, field strip and action bar tint with whatever is behind the window. The sheet guarantees contrast. This is the whole trick, and it is why the look is both lively and safe.

Accessibility substitutions (single switch `QRendering.opaque`):

| Setting | Frame | Sheet | Other |
|---|---|---|---|
| Reduce Transparency | Opaque `inset` | Opaque `panel` | Glass controls become flat `raised` with a hairline |
| Increase Contrast | Opaque `inset`, 1 pt `hcLine` edge | Opaque `panel`, 1 pt `hcLine` edge | Every card gains an `hcLine` edge; `textSecondary` becomes `hcTextSecondary`; chart fills removed; focus ring 3 pt |

Material by surface kind:

| Surface kind | Material |
|---|---|
| Floating panels | L0 to L3 as above |
| Island | `void`, no glass, dark tokens, existing edge fade into the tray |
| Normal windows (Settings, onboarding, what's new, diagnostics) | Standard window; content background `canvas`; sidebar is the system sidebar material |
| Desktop element | One glass disc plus `lensScrim` (6.5) |
| Snap ghost, OCR selection rectangle | `accent` at 16% fill, 1.5 pt `accent` stroke, no glass (they overlay other apps' content and must stay cheap) |

### 3.6 Elevation

| Token | Shadow | Use |
|---|---|---|
| `e0` | none | Everything inside a panel |
| `e1` | The system window shadow (`hasShadow = true`) | Floating panels |
| `e2` | y 6, blur 24, black 16% (light) / 36% (dark) | L3 popovers, toasts over content |
| Island | existing radius 8, 35% | Unchanged |
| Desktop element | none | The glass edge is its own separation |

### 3.7 Motion

#### 3.7.1 Tokens

All are one-shot. Springs are SwiftUI `.spring(response:dampingFraction:)`.

| Token | Curve | Used for |
|---|---|---|
| `glide` | spring 0.18 / 0.90 | Hover highlight moving between rows or nav items |
| `select` | spring 0.22 / 0.86 | Selection highlight, segmented pill, toggle thumb |
| `settle` | spring 0.32 / 0.86 | Detail pane swap, card expand and collapse, layout change |
| `press` | spring 0.20 / 0.70, scale 0.97 | Press feedback on buttons and tiles |
| `morph` | spring 0.38 / 0.78 open, 0.28 / 0.90 close | Island (existing values), glass shapes merging |
| `value` | `.snappy(duration: 0.24)` | Numerals, small bars |
| `tide` | ease-in-out 0.9 s | Gauges, rings and levels fed at 1 Hz or slower |
| `surfaceIn` | ease-out 0.12 s, opacity 0 to 1, scale 0.985 to 1 | Panel appears (kept fast: J1 must not wait) |
| `surfaceOut` | ease-in 0.08 s | Panel leaves |
| `resize` | 0.16 s ease-in-out (AppKit frame animation, top edge fixed) | Panel height change |
| `ripple` | ease-out 0.9 s: one ring, radius 1x to 2.6x, opacity 0.5 to 0, stroke 1.5 to 0.5 | Confirmation |
| `sweep` | linear 1.1 s, once | Waterline indeterminate start |
| `stagger` | 20 ms per item, capped at 0.16 s | Rows settling into a panel that just appeared (first 8 rows only) |
| `fade` | ease-out 0.12 s | Reduce Motion substitute for all of the above |

#### 3.7.2 Rules

1. **Value-triggered only.** Animations are attached with `.animation(token, value:)` or `withAnimation` inside an event handler. `phaseAnimator` and `keyframeAnimator` are allowed only with a `trigger:` (one pass). `repeatForever`, `TimelineView(.animation)` and `CABasicAnimation.repeatCount = .infinity` are forbidden in `Sources/` (tests, 8.3).
2. **Visible only.** Every surface provides `\.qSurfaceVisible` (true only while its window is on screen, not occluded, and the display is awake; generalised from `QalmTime`'s `WindowActivity`). Kit components skip animation and periodic work when it is false.
3. **Clocks.** The only periodic view driver is `TimelineView(.periodic(from:by:))` at 1 Hz or slower, only while `qSurfaceVisible` and only where a running clock is shown (timers, elapsed time). One timeline per surface; child views take the date from the environment.
4. **Leaving is faster than arriving.** Typing is never blocked by an animation: the field is first responder before `surfaceIn` starts.
5. **Reduce Motion:** every token resolves to `fade`; no ripple (a ring fades in place for 0.12 s), no stagger, no numeric roll, no scale on surfaces, gauges jump. Resolved in one place (`QMotion.resolved(_:)`, replacing `NativeMotion.resolved` and `HUDMotion`).
6. **Low Power Mode:** `tide` and `stagger` are skipped (values jump), matching Telemetry's existing `InstrumentMotion.allowed`.

#### 3.7.3 Micro-interactions that exist, each with its job

| Interaction | Where | Job |
|---|---|---|
| Gliding highlight | Lists, sidebar, segmented control | Shows where the keyboard or pointer is without a jump |
| Numeric roll | Any changing value | Shows the direction of change |
| One ring | Copy, paste, snap landed, timer started, step approved | Confirms without a banner |
| Waterline | Search, streaming, task progress, undo countdown | Shows work or time remaining at an edge |
| Press scale | Buttons, tiles | Acknowledges the press before the panel leaves |
| SF Symbol `.replace` / `.bounce` (value-triggered) | Play to pause, mute, pin, check | Shows the new state of a control |

#### 3.7.4 Retired

`breath` and `BreathGroup` (up to a minute of animation after an event) are retired. "Alive but waiting" is shown by the status pill (4.23) with an elapsed-time numeral on the shared 1 Hz clock, which says more and costs less. The two-ring "needs you" ripple remains (two rings, 0.18 s apart, once).

### 3.8 Iconography

- SF Symbols, weight regular, `.symbolRenderingMode(.hierarchical)`, `textSecondary` by default, `accent` when selected, state colour only with a state. Outline variants at rest, filled when selected. Sizes: 13 pt in rows, 16 pt in toolbars and tiles, 11 pt in the Island wings, 20 pt in empty states.
- Custom glyphs drawn in code on a 16 pt grid, 1.25 pt stroke, round caps: the ripple state glyph (4.19), the ripple mark for the menu bar (5.1), the Autopilot drop-and-arc.
- App and file icons come from `IconCache` at 28 pt in rows and 20 pt in compact rows.
- No emoji in chrome (the emoji picker's content is the exception). No aircraft or cockpit imagery.

### 3.9 Sound and haptics

Sound: none. Haptics unchanged (`appearance.haptics`, `NSHapticFeedbackManager`, only for the user's own direct action).

### 3.10 The token seam (versioned)

```
Sources/QalmCore/UI/Kit/Tokens/
  QalmTheme.swift        // the data: Codable, Sendable, schemaVersion
  ThemeRegistry.swift    // built-ins, lookup by id, setting key appearance.theme
  ResolvedTheme.swift    // theme + colour scheme + accessibility -> concrete values
  QColor.swift QFont.swift QSpace.swift QRadius.swift QMotion.swift QElevation.swift QFormat.swift
  QRendering.swift       // accessibility flags, opaque switch, surface visibility
```

- `QalmTheme` is plain data: `schemaVersion: Int` (1), `id`, `name`, `light` and `dark` palettes (hex `UInt32`), type table (family, size, weight, tracking per token), shape table, motion table. It is `Codable` so a later version can load `~/Library/Application Support/qalm/themes/*.json`; loading user themes is out of scope, but the schema, the version field and a decode-or-fall-back-to-`pond` path are in scope and tested.
- Compatibility rule: within schema v1, tokens may be added with defaults; a token is never removed or renamed. A breaking change is v2 with a migration function `QalmTheme.migrate(from:)`.
- Views never read a global. `ResolvedTheme` is injected with `.environment(\.qTheme, ...)` at each surface root by the panel host (4.1), built from the registry's current theme, `colorScheme` and `QRendering`. This lets the render kit force any combination and lets the Island force dark.
- `QColor.textPrimary` and friends are `ShapeStyle`s that resolve from the environment (`ShapeStyle.resolve(in:)`), so call sites read `.foregroundStyle(QColor.textPrimary)`. AppKit call sites (menu bar readout, status item) use `ResolvedTheme.nsColor(_:)`.
- Legacy bridge: `HUDColor`, `HUDFont`, `HUDMetrics`, `HUDMotion`, `NativeMetrics`, `NativeType`, `NativeMotion` become thin deprecated forwards to Stillwater tokens in phase 1, so every surface changes colour, type and radius at once before its layout is touched. They are deleted in the final clean-up phase (11, P10).

---

## 4. Component kit

### 4.0 Kit contract

- **Where:** `Sources/QalmCore/UI/Kit/` (`Tokens/`, `Containers/`, `Controls/`, `Lists/`, `Data/`, `Agent/`, `Feedback/`). Features depend only on `QalmCore`, as today. The kit imports nothing but SwiftUI and AppKit.
- **Naming:** public types are prefixed `Q` (`QCard`, `QChip`). The prefix is code only and never appears in UI text.
- **Stable API:** the kit is `public` and versioned as `QKit.version = 1`. A manifest `Tests/QalmCoreTests/KitSurface.json` (same idea as `Tests/VerbSignatures.json`) lists every public kit type and initialiser label; `KitSurfaceTests` fails when a listed symbol disappears or changes labels. Additions are free; removals need a deprecation in one release first.
- **Rules every component obeys:** reads only `\.qTheme` and `\.qRendering`; no feature knowledge; no timers; no animation without a value trigger; honours `\.qSurfaceVisible`; one accessibility element with label, value and traits unless it is a container; keyboard reachable where interactive; renders offscreen in the render kit without flags (replaces `commandBarOffscreen`, `scaleInertRendering` and similar).
- **Standard controls first:** where AppKit or SwiftUI has the control (Toggle, Slider, Picker, TextField, Menu, Table), the kit provides a style for it, not a re-implementation.
- **Inspiration policy:** ideas only, re-implemented natively; no code copied from any source. Each component names its inspiration and that source's licence; the list is collected in section 13.

Each component below is specified as: purpose (the job), anatomy, states, sizes, motion, accessibility, inspiration.

### Containers

#### 4.1 QPanelFrame (and QPanelHost)
- **Purpose:** the one chrome for every floating panel: glass frame, optional header, sheet, optional action bar. Replaces `NativePanel`, `GlassBackground` call sites and per-feature panel roots.
- **Anatomy:** frame (L0, radius `frame` or `frameCompact`) > header slot (on glass, height 44; the command bar uses 60) > sheet (L1, 8 pt gutter left, right and bottom; flush under the header) > footer slot (`QActionBar`, on glass, 36). Variants: `.sheet` (one sheet), `.modules` (cards on glass, no sheet), `.bare` (frame only, for the ghost-like minimal panels).
- **Host:** `QPanelHost` wraps `FloatingPanel.setContent` and injects `qTheme`, `qRendering`, `qSurfaceVisible` (from `NSWindow.occlusionState` plus screen sleep and lock notifications) and the shared 1 Hz clock. `FloatingPanel` window behaviour (non-activating, `.floating`, Esc closes, placement) is unchanged.
- **States:** normal; opaque (Reduce Transparency or Increase Contrast); key or not key (when not key, the selection highlight drops to `hover` strength).
- **Motion:** `surfaceIn`, `surfaceOut`, `resize`.
- **Accessibility:** the frame is an AX group titled with the surface name; Esc always closes.
- **Inspiration:** Apple HIG Materials (glass as the control layer above content); Apple's terms.

#### 4.2 QSheet, QCard, QWell
- **Purpose:** the three content surfaces: the sheet (reading area), a card (a grouped unit), a well (a recessed bed for charts, code, fields).
- **Anatomy:** rounded rect with padding; `QCard` takes an optional header (title in `title`, trailing accessory) and footer.
- **States:** rest; hover (interactive cards only: `hover` overlay); selected (`selection` fill plus 1.5 pt `accent` edge); disabled (40% opacity).
- **Sizes:** padding regular 16, compact 12; radius `card`.
- **Motion:** `settle` on expand or collapse.
- **Accessibility:** a card with a title is an AX group with that label.
- **Inspiration:** HyperUI stat and card blocks for density (MIT); beautifului.dev card proportions (MIT).

#### 4.3 QActionBar
- **Purpose:** tells the user what the keys do right now, and carries transient confirmations. Replaces `ActionBar`, `PanelFooter`.
- **Anatomy:** on glass, 36 high: leading context text or `QToast`; trailing up to 4 hints, each a verb (`body`, vibrant secondary) plus `QKeycap`s; the primary hint's verb is vibrant primary.
- **States:** hints; toast showing (replaces the leading text for its lifetime); overflow (hints beyond 4 fold into "Actions").
- **Motion:** toast cross-fade `fade`.
- **Accessibility:** each hint is a button (clicking performs the action); VoiceOver reads "Open, Return".
- **Inspiration:** shadcn/ui and cmdk footers (MIT).

#### 4.4 QActionPanel
- **Purpose:** every other thing you can do with the selected item, filterable by typing (Command-K). Replaces `ActionPanel`.
- **Anatomy:** L3 popover, 280 wide, glass in its own container, shadow `e2`: filter field, sectioned `QRow`s (compact), keycaps trailing.
- **States:** list; filtered; empty ("No actions match").
- **Motion:** `surfaceIn` anchored bottom-trailing; `glide` highlight.
- **Accessibility:** menu semantics; first row focused; Esc returns focus to the list.
- **Inspiration:** cmdk action menus (MIT).

### Controls

#### 4.5 QButton
- **Purpose:** an action. One component, five styles.
- **Styles:** `primary` (accent fill, `onAccent` text; at most one per view), `secondary` (`raised` fill, hairline), `quiet` (text only, hover wash), `destructive` (`warning` text; the fill appears only in a confirmation), `glass` and `glassProminent` (only on the frame layer; `.buttonStyle(.glass)` / `.glassProminent` on macOS 26, `secondary` / `primary` look before).
- **Anatomy:** optional symbol, label (`body` medium), optional trailing keycap.
- **States:** rest, hover, pressed (`press`), focused (2 pt accent ring, offset 2), disabled, busy (label stays, a waterline runs along the bottom edge; never a spinner).
- **Sizes:** small 22, regular 28, large 36; radius `control`; capsule variant for chip-like actions.
- **Accessibility:** standard button; busy announces "in progress".
- **Inspiration:** Apple Liquid Glass buttons (Apple's terms); beautifului.dev Approval Card buttons (MIT).

#### 4.6 QSegmented
- **Purpose:** switch between 2 to 5 views or modes of one surface.
- **Anatomy:** capsule track (`inset` on a sheet; glass container on the frame) with a selected pill that slides (`matchedGeometryEffect`; on glass, `glassEffectID` within a `GlassEffectContainer`).
- **States:** selected, hover, focused, disabled segment.
- **Sizes:** height 28 (large 32); segment min width 64.
- **Motion:** `select`.
- **Accessibility:** tab group; Control-Tab and Command-1..n where the surface defines them; arrows move when focused.
- **Inspiration:** Cult UI segmented and toggles (MIT), uiverse sliding switches (MIT).

#### 4.7 QToggle and QLevelSlider
- **Purpose:** on/off, and a continuous level (volume, brightness, dimming).
- **QToggle:** a `ToggleStyle` on the native `Toggle`: capsule 36 x 20, thumb 16, on-fill `accent`. States: on, off, mixed, disabled, focused. Motion `select`.
- **QLevelSlider:** a capsule track 28 high with the fill as the level and the symbol and value inside the track (Control Centre idiom); the compact form is a 6 pt capsule with a 14 pt thumb. Built on `Slider` semantics (custom drawing, `accessibilityRepresentation { Slider(...) }`). Detent haptic at 0, 50, 100. States: rest, dragging, focused (arrows adjust 5%, Shift 20%), failed (springs back with `settle`, `warning` status line appears under it).
- **Accessibility:** native toggle and slider semantics; value spoken with unit.
- **Inspiration:** macOS Control Centre (Apple HIG); uiverse toggles (MIT).

#### 4.8 QField and QPromptBar
- **Purpose:** text entry. `QField` is the search and filter field; `QPromptBar` is the composer for Claude and Autopilot.
- **QField anatomy:** leading symbol, text (AppKit `NSTextField` host, as today), trailing accessory (clear button, count, or mode chip). Sizes: hero 60 (command bar, `field` type), regular 36, compact 28. A waterline can run along its bottom edge while a provider is searching.
- **QPromptBar anatomy:** a glass capsule (`glassEffect(.regular.interactive(), in: .capsule)`, min height 40, grows to 5 lines then scrolls): leading attach button, text, trailing model chip (menu) and send button (accent circle 28 with arrow; becomes a stop square while streaming). Optional row of `QContextChip`s above it.
- **States:** empty (placeholder), typing, focused (2 pt accent ring replaces the edge), disabled (no key: placeholder explains), streaming (send becomes stop).
- **Accessibility:** text field with label; send and stop are buttons with spoken shortcuts.
- **Inspiration:** beautifului.dev Prompt Bar and Search (MIT); cmdk input (MIT).

#### 4.9 QChip and QKeycap
- **Purpose:** a small labelled token. Kinds: `tag` (static type or state word), `filter` (toggle with optional count), `tool` (summary of agent tool calls, "4 tool calls", expandable), `context` (an attachment: selection, screenshot, file; removable), `action` (a capsule button, used in the Island and the selection popover).
- **Anatomy:** capsule, optional 11 pt symbol, `label` text (lowercase), optional count (tabular) or close glyph. `QKeycap` is a 5 pt-radius rounded rect, min 18 x 18, `keycap` type, `inset` fill on sheets and vibrant fill on glass.
- **States:** rest (`inset` fill), hover, selected (`selection` fill, `accent` text), disabled; state chips take `stateWash` plus the ripple glyph.
- **Sizes:** height 22 (large 28 for action chips).
- **Motion:** `select` on toggle; count uses numeric roll.
- **Accessibility:** filter chips are toggles ("Images, 12, selected"); keycaps are read as key names (existing `ShortcutText.spoken`).
- **Inspiration:** beautifului.dev Tool Chips, Filter Table chips and Context Cards (MIT); shadcn kbd (MIT).

### Lists and navigation

#### 4.10 QRow and QSelectionList
- **Purpose:** the one list row and the one keyboard-driven list. Replaces `SelectionList`, `nativeRow`, `NativeSelectionBackground` and feature copies.
- **Row anatomy:** leading icon (28, or 20 compact) > title (`rowTitle`, match ranges in `headline` weight, not colour) > subtitle (`body`, `textSecondary`, same line after 8 pt, or second line in the tall size) > spacer > trailing accessory (one of: `label` type word, keycaps, inline control, value numeral, hover actions).
- **States:** rest; hover (`hover` wash); selected (`selection` fill, radius `control`; one highlight per list that glides between rows with `matchedGeometryEffect`); selected but panel not key (wash only); disabled; running (waterline on the row's bottom edge).
- **Hover actions:** up to 3 quiet icon buttons appear trailing on hover or selection (opacity 0.12 s).
- **Sizes:** 40 regular, 32 compact, 52 two-line; list inset 6.
- **Motion:** `glide` (pointer), `select` (keyboard); insert and remove with `.move(edge: .top)` plus opacity under `settle`.
- **List:** lazy; type-to-filter aware; sections with `QSectionHeader`; Option-arrows jump sections; Command-1..9 for visible rows where the surface opts in.
- **Accessibility:** list and row semantics; selected trait; accessory read after the title; hover actions exposed as AX custom actions.
- **Inspiration:** cmdk lists (MIT); beautifului.dev Search and Records Table rows (MIT); HyperUI hover row actions (MIT).

#### 4.11 QSectionHeader
- **Purpose:** names a group. `label` type, lowercase, `textTertiary`, height 24, optional trailing count or action. Not sticky. AX header trait.

#### 4.12 QSidebarNav
- **Purpose:** move between pages of a multi-page tool (Telemetry, Autopilot groups).
- **Anatomy:** on the frame glass, 200 wide (72 rail under the surface's breakpoint): compact `QRow`s with symbol, title, optional trailing value or count; one gliding highlight.
- **States:** selected, hover, unavailable (dimmed, tooltip says why), collapsed rail.
- **Motion:** `glide`.
- **Accessibility:** outline semantics; Command-1..9 as the surface defines.
- **Inspiration:** beautifului.dev Sidebar Nav gliding highlight (MIT); Apple sidebars (HIG).

#### 4.13 QTaskRow
- **Purpose:** one step of a plan or run: what it is, its state, and one metric (J9, J4).
- **Anatomy:** step number (tabular `label`, in a 20 pt circle) > title (`rowTitle`) and optional detail line (`data`) > trailing metric (`data`: duration, cost or count) > state glyph. The number circle doubles as the state: outline (pending), accent ring with waterline under the row (running), check drawn once (done, `.symbolEffect(.drawOn)` where available), `caution` drop plus ring (needs approval), `warning` (failed), dash (skipped).
- **States:** pending, running, waiting, done, failed, skipped; expanded (shows tool input and output in a `QWell`).
- **Motion:** state change `settle`; one ring on done.
- **Accessibility:** "Step 2 of 5, Move files, running, 4 seconds".
- **Inspiration:** beautifului.dev Task Rows (MIT).

#### 4.14 QTable
- **Purpose:** aligned records where columns matter (Telemetry table mode, run logs, diff of before and after values).
- **Anatomy:** SwiftUI `Table` with a kit style: header `headline` on `inset`, rows 28, `data` type for numeric columns right-aligned, optional state glyph column, optional delta column (signed, with arrow glyph).
- **States:** sortable header, selected row, empty, stale row (tertiary plus age).
- **Accessibility:** native table semantics.
- **Inspiration:** beautifului.dev Records Table and Diff Table (MIT); HyperUI tables (MIT).

### Data

#### 4.15 QNumeral
- **Purpose:** typeset a value with its unit and label, the same way everywhere.
- **Anatomy:** value (numeral token) + thin space + unit (`label`, `textSecondary`), optional label above or below, optional state glyph trailing.
- **States:** live; stale (dims to tertiary, shows age); unavailable (an en dash, never 0); estimated (prefix "about" in the AX label and a leading tilde in the drawing).
- **Sizes:** XL, L, M, and inline (`value`).
- **Motion:** numeric roll under `value`.
- **Accessibility:** one element: label, value, unit, state.
- **Inspiration:** Magic UI Number Ticker (MIT) for the roll, realised with `contentTransition(.numericText())`.

#### 4.16 QStatTile
- **Purpose:** one metric at glance depth: value, change, short trend.
- **Anatomy:** `QCard` compact: label (top), `QNumeral` M, optional delta chip (signed, arrow glyph, `label` type; coloured only when the metric defines good and bad), optional `QSparkline` (height 24) along the bottom.
- **States:** live, stale, unavailable, threshold crossed (value takes the state colour, glyph appears, one ring from the sparkline's live end).
- **Sizes:** min 132 x 72; the tall size (132 x 104) includes the sparkline.
- **Accessibility:** "Memory pressure, 91 percent, warning, down 3 in the last minute".
- **Inspiration:** beautifului.dev Insight Cards (MIT); HyperUI stats (MIT).

#### 4.17 QSparkline
- **Purpose:** the last minute or hour of a metric in very little space.
- **Anatomy:** one `Canvas` draw: monotone-cubic line 1.5 pt, 12% to 0% fill, 3 pt drop at the live end; at most 60 points (decimated by the existing `Decimator`); gaps stay gaps.
- **States:** live, frozen, empty (a flat hairline).
- **Motion:** none; it redraws when a sample arrives and only while visible.
- **Accessibility:** hidden when inside a tile (the tile speaks); otherwise one element with a range summary.
- **Inspiration:** HyperUI and Magic UI stat charts (MIT).

#### 4.18 QRing and QGauge
- **Purpose:** a bounded quantity as a shape: progress of a timer or task (ring), a level against limits (gauge).
- **Anatomy:** `Circle().trim` stroke with round caps over a `lineStrong` track; the ring is a full circle, the gauge a 240 degree arc with optional limit arcs outside the track in the state colour. Centre slot for a `QNumeral`.
- **States:** value, indeterminate (not supported: use a waterline), complete (one ring), over limit.
- **Sizes:** 16 (inline, 2 pt stroke), 44, 96, 280 (timer dial, 6 pt stroke).
- **Motion:** `tide` for 1 Hz data, `value` for user-driven changes.
- **Accessibility:** one element with value and limits.
- **Inspiration:** Animata progress components (MIT); uiverse gauges (MIT).

#### 4.19 QStatusGlyph
- **Purpose:** state without colour dependence; the signature.
- **Anatomy:** on a 12 pt grid: hollow ring (off or unknown), filled drop (normal), drop with one ring (caution), drop with two rings (warning). Colour follows the state token; with Differentiate Without Colour, a triangle or cross glyph is added before the word.
- **States:** the four above; `changed` emits one ring (two when the user is needed).
- **Accessibility:** speaks the state word; hidden when a parent speaks it.
- **Inspiration:** qalm's own brand (BRAND.md 10.8).

#### 4.20 QLevelBar
- **Purpose:** a read-only level (battery, storage, budget used). 6 pt capsule, fill `accent` or state colour, optional ticks at 25% steps under it, optional threshold mark. Motion `tide`. One AX element.

### Agent (Claude and Autopilot)

#### 4.21 QDisclosure
- **Purpose:** keep the reasoning and steps of an agent one click away so answers stay short (J4, J9).
- **Anatomy:** a one-line header (chevron, summary such as "Thought for 6 s" or "3 steps", elapsed numeral) that expands to a `QWell` with an optional two-segment `QSegmented` ("Steps", "Reasoning"); steps are `QTaskRow`s.
- **States:** collapsed, expanded, live (the header shows the status pill and elapsed time), failed.
- **Motion:** `settle`.
- **Accessibility:** disclosure semantics; live summary changes are announced politely at most once per 5 s.
- **Inspiration:** beautifului.dev Thinking (MIT).

#### 4.22 QApprovalCard
- **Purpose:** ask for a decision before an agent acts, showing exactly what will happen (C16, C17).
- **Anatomy:** `QCard`: question (`title`), exact content in a `QWell` (the text to be written, the files to be moved, the command), up to 4 stacked options as full-width `secondary` buttons with a keycap each (1 to 4), footer with a pager ("1 of 3", arrows) when several approvals queue, "Skip" (quiet) and the primary action. A destructive action is never the default.
- **States:** waiting (status glyph: caution, two rings once), answered (collapses to a one-line receipt: "Approved, 14:06"), expired, failed.
- **Motion:** `settle` on collapse; pager cross-fade.
- **Accessibility:** announced when it appears ("Autopilot needs approval"); focus lands on the safe option; Return activates the focused option only.
- **Inspiration:** beautifului.dev Approval Card (MIT).

#### 4.23 QStatusPill
- **Purpose:** the state of an agent or long action in one glance: "working 0:14", "waiting for you", "done", "stopped", "failed".
- **Anatomy:** capsule 22 high: `QStatusGlyph` or Autopilot glyph, state word (`label`), elapsed numeral (tabular, driven by the surface's shared 1 Hz clock; the glyph's ring steps through three static positions on the same tick, so there is no second timer).
- **States:** working, waiting, done, stopped, failed. Reduce Motion: static glyph, elapsed time still counts.
- **Accessibility:** live region, polite; elapsed time is not re-announced.
- **Inspiration:** beautifului.dev Agent Screen status pill and Loading State's elapsed timer (MIT), without the looping loader.

#### 4.24 QCodeBlock and QDiffView
- **Purpose:** show code or text changes legibly, with copy.
- **QCodeBlock:** `QWell`, header (language `label`, Copy quiet button), `code` type, tint from the single `CodeTint` (the duplicate in `QalmClaude/Markdown/` is removed), horizontal scroll, max height 240 then scroll.
- **QDiffView:** word-level diff: removed text `warning` with strikethrough on `stateWash(warning)`, added text `normal` with underline on `stateWash(normal)` (never colour alone); a "changes" and "result" `QSegmented`.
- **Accessibility:** code is one text element; diff reads "removed", "added".
- **Inspiration:** beautifului.dev Code Block and Diff Table (MIT).

#### 4.25 QSelectionToolbar
- **Purpose:** act on selected text in one step (J4).
- **Anatomy:** a row of `action` chips (symbol plus word) that wraps to two rows at most, followed by a compact `QPromptBar`. Lives inside the selection popover's frame (it is a panel near the pointer, not an overlay on the other app).
- **States:** choosing, chip pressed (`press`, then the result view replaces the row under `settle`).
- **Accessibility:** toolbar semantics; chips have number shortcuts 1 to 9.
- **Inspiration:** beautifului.dev Selection Actions (MIT).

### Feedback

#### 4.26 QToast and QNotice
- **QToast purpose:** confirm a reversible action and offer Undo. Anatomy: one line (glyph, sentence, optional "Undo" quiet button with keycap Z) in the action bar's leading slot, or an L3 capsule over content when the surface has no action bar; a waterline shrinks along its bottom edge for its lifetime (one linear animation, 2 s plain, 5 s with Undo). Motion `fade`.
- **QNotice purpose:** a one-time, non-modal message that needs reading or one decision. Anatomy: `frameCompact` panel 360 wide, one card: symbol, one sentence (`body`), optional second sentence saying what to do, up to 2 buttons. Max 3 stacked (existing rule). Every action dismisses.
- **Accessibility:** toast is a polite announcement; notice is an AX dialog without stealing focus.
- **Inspiration:** uiverse toast and loader bars (MIT) for the countdown line.

#### 4.27 QWaterline
- **Purpose:** the only progress indicator.
- **Anatomy:** a 2 pt `accent` line on the top or bottom edge of its container (field, row, card, panel, button), clipped to the container's corner.
- **States:** determinate (width = fraction, `value` motion); indeterminate (a 30% segment sweeps once with `sweep`, then rests full-width at 35% opacity until done; the elapsed time in a status pill or hint carries the "still working" message); countdown (shrinks linearly); done (fades 0.12 s; one ring if the action was the user's).
- **Accessibility:** progress indicator semantics with value or "in progress".
- **Inspiration:** replaces Magic UI and Aceternity shimmer ideas, which the footprint rule excludes; uiverse loader bars (MIT) for the shape.

#### 4.28 QEmptyState
- **Purpose:** say why a view is empty and what to do, in one place.
- **Anatomy:** centred: 20 pt symbol (`textTertiary`), one sentence (`body`, `textSecondary`), optional one `secondary` button or key hint. No illustration.
- **Kinds:** empty (nothing yet), no results, needs permission (button opens the right Settings pane), needs setup (for example no API key), failed (says what failed and the fix).
- **Inspiration:** beautifului.dev Search empty state (MIT); BRAND.md voice rules.

#### 4.29 Carried over, restyled only
`MiniScreen` (window placement miniature), `TypeTile`, `ThumbnailLoader`, `IconCache`, `Haptics`, `HUDFormat` (as `QFormat`), `HUDBrandMark` (as `QMark`, used only in onboarding, About and the menu bar glyph). The Telemetry instrument kit (`Sources/QalmTelemetry/Views/Kit/`) stays in its target and re-bases on `QRing`, `QSparkline`, `QLevelBar`, `QStatTile` and Stillwater tokens.

### 4.30 Considered and cut

| Idea (source) | Why it is cut |
|---|---|
| Pixel-grid looping loader (beautifului.dev Loading State) | A loop while idle-waiting; the waterline plus elapsed time does the job |
| Streaming text shimmer or typewriter cursor | The arriving text is the motion; new text fades in 0.12 s per chunk |
| Recommendation Card with confidence meter, Fine-tune Card, Flowchart (beautifului.dev) | qalm has no confidence data, no tuning controls and no graph-shaped data; no job |
| Animated borders, spotlight hover glow, dock magnify, mesh backgrounds, gradient text (Magic UI, Aceternity, React Bits) | Decorative; continuous GPU work; flagged by the sources research |
| Custom chat bubbles for the assistant | Assistant text reads better as plain prose on the sheet; only the user's message gets a bubble |
| Pulsing status dots | Replaced by the static ripple glyph that emits one ring on change |

---

## 5. Surface specifications

Every surface in the inventory appears exactly once. Sizes are content sizes in points. Window classes, levels, activation behaviour, hotkeys and key maps are unchanged unless a line says otherwise. Each surface is tagged:

- **[Full]**: re-laid-out in this branch (phase 4 or 5 in section 11).
- **[Skin]**: in this branch it receives the new tokens (through the legacy bridge) and the new frame and sheet (through `QPanelFrame`), but its layout is redone in a follow-up phase. The spec below is the target for that follow-up.

In the wireframes, `░` marks glass frame, plain boxes are the sheet or cards, `[ ]` is a button or chip, `( )` is a capsule.

### 5.1 Menu bar status item and menu [Full]

- **Job:** J13 and J5: reach any tool, and see at once if something needs attention (permission missing, shortcut conflict).
- **Layout:** native `NSStatusItem` and native `NSMenu`, rebuilt on open as today. Never a popover or custom window.

```
 ◉  (18 pt template ripple glyph; 4 pt caution dot top-right when attention is needed)
┌──────────────────────────────────────────┐
│  82 % battery   6.8 W power   41 °C soc  │  header row: up to 3 pinned metrics (view item)
├──────────────────────────────────────────┤
│  Command bar                    ⌃⌥Space  │
│  Clipboard                          ⌃⌥V  │
│  Ask Claude                         ⌃⌥A  │
│  Quick controls                          │
│  Telemetry                          ⌃⌥D  │
│  Autopilot                          ⌃⌥P  │
├──────────────────────────────────────────┤
│  ▲ Accessibility permission needed...    │  only when true
│  ▲ Shortcut conflicts (2)...             │  only when true
├──────────────────────────────────────────┤
│  Shortcuts...                            │
│  Settings...                         ⌘,  │
│  Quit qalm                           ⌘Q  │
└──────────────────────────────────────────┘
```

- **Hierarchy:** attention items are the only coloured rows (symbol in `caution`). Tool rows list only running features, with SF Symbols and the user's current shortcut shown as the menu item's key equivalent text.
- **Interactions:** standard menu keyboard behaviour. The header row is a non-interactive `NSMenuItem.view` (an `NSHostingView` of three `QNumeral` M) sampled once in `menuNeedsUpdate`; it never updates while open and holds no timer.
- **States:** no pinned metrics or sensors off: header row omitted. Island fallback readout row (existing) merges into the header row.
- **Changes vs today:** the glyph becomes the brand ripple mark drawn in code as a template image (BRAND.md section 8 finally ships) instead of `smallcircle.filled.circle`; the menu gains the header row, tool rows with shortcuts and symbols. The DEBUG "Diagnostics" item stays.

### 5.2 Menu bar readout [Full, small]

- **Job:** J5: pinned values without opening anything.
- **Layout:** unchanged second `NSStatusItem`: one attributed string, `menuBar` type (SF Mono 11 medium), fields separated by two spaces; units in the menu bar's secondary label colour so the digits lead.
- **States:** the fallback ladder (full, compact, dropped, glyph, island) is unchanged. Caution and warning tint the affected field only, with `ResolvedTheme.nsColor(.caution/.warning)` adjusted for the menu bar's effective appearance, plus a leading triangle glyph when Differentiate Without Colour is on. The glyph step draws a 16 pt `QRing`.
- **Changes vs today:** colours come from Stillwater instead of `HUDFont`/`HUDColor`; units are de-emphasised. No behaviour change, no new timers.

### 5.3 The Island [Full]

- **Job:** J5 and J7: transient system feedback (volume, brightness, power, privacy, timers, agent progress) at the notch, and a pinned-metrics peek on hover.
- **Layout:** geometry, modes, dwell times, hit-testing and window behaviour are unchanged (`IslandConstants`). Only the content design changes. Expanded (420 wide, 130 to 170 high):

```
              ┌──────────── notch ───────────┐
┌─────────────┴──────────────────────────────┴─────────────┐
│  ▣  battery                                      82 %    │  glyph 20, label, numeralM + unit
│     on battery · 4:12 left                               │  body, secondary
│  ────────────────────────────────────────────────────    │  hairline, or QLevelBar for level activities
│  6.8 W power      87 cycles      100 % health            │  up to 3 inline QNumerals
│  ( ◷ 5 min )  ( ◒ keep awake )  ( ⚙ settings )          │  up to 3 action chips, height 28
└──────────────────────────────────────────────────────────┘
```

  Peek (wings): symbol in the left wing, `numeralM`-style value at 12 pt in the right wing, the thin level strip under the notch drawn as a `QWaterline` in white.
- **Hierarchy:** one activity at a time (arbiter unchanged); value first, cause second, actions last.
- **Interactions:** unchanged (hover 0.1 s or click to expand, click pins, 20 s timeout, at most 3 actions).
- **States:** agent activities (Claude, Autopilot) show a `QStatusPill` and a determinate waterline when the step count is known; "needs you" emits two rings once. Timer activity shows an inline 16 pt `QRing` and a countdown numeral on the 1 Hz clock, only while expanded or peeking. Idle expanded: pinned metrics as up to 3 `QNumeral` M.
- **Changes vs today:** dark Stillwater tokens replace `HUDTheme` (still `void` black, no glass); typeset numerals with units; chips replace the grey rounded buttons; level strip becomes the waterline; breathing glyph removed.

### 5.4 Notices and confirmations [Full for notices; alerts unchanged]

- **Job:** J13: tell the user one thing once, without taking focus (notices); ask before an irreversible action (confirmations).
- **Layout:** notice = `QNotice` (4.26): 360 wide, `frameCompact`, stacked at most 3, top-right of the pointer's screen.

```
░┌────────────────────────────────────┐░
░│ ▲  Copied, not pasted.             │░
░│    Paste with ⌘V in the app.       │░
░│                 [ Dismiss ] [ Fix ]│░
░└────────────────────────────────────┘░
```

- **Interactions:** Tab reaches buttons when the notice is clicked; never becomes key by itself. When the Island is on, notices route to the Island as today.
- **Confirmations:** `ConfirmationPresenter` stays a system `NSAlert` at `.modalPanel` that activates and then re-activates the previous app (unchanged; a system alert is the right, familiar tool for a rare irreversible choice). Agent approvals inside Claude and Autopilot use `QApprovalCard` instead and never activate qalm.
- **Changes vs today:** one card component, voice rules applied (one sentence plus what to do).

### 5.5 Command bar [Full]

- **Job:** J1. The main surface; must feel instant.
- **Layout:** 760 wide; field 60; body up to 420; action bar 36 (constants in `CommandBarLayout` stay; frame radius becomes 24 with a 16-radius sheet).

```
░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
░  ⌕  Search apps, files and commands                       (prefix) ░  field on glass, 22 pt
░▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁▁░  waterline while searching
░┌──────────────────────────────────────┬─────────────────────────────┐░
░│ suggestions                          │                             │░
░│▐▣  Calendar            application  ▌│   detail pane (440)         │░  selected row: selection wash
░│ ▣  Notes               application   │   preview, then meta table  │░
░│ ◧  Window: left half       ⌃ ⌥ ←     │   label      value          │░
░│ ◒  Keep awake  until off    (toggle) │                             │░
░│ ▤  Budget 2027.numbers  ~/Documents  │                             │░
░└──────────────────────────────────────┴─────────────────────────────┘░
░  Calendar                         Open ↩    Paste ⇧↩    Actions ⌘K  ░  action bar on glass
░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
```

- **Hierarchy:** the query, then the selected row, then its primary action. Section headers are lowercase `label`. The trailing accessory is one of: type word (`label`, tertiary), keycaps, inline control, answer value.
- **Hero answer** (calculator, units, currency, dates): a `QCard` at the top of the sheet, 112 high: result in `numeralL` with its unit, the interpreted input above in `caption`, source and age for currency below in `micro`; Return copies and emits one ring from the value.
- **Interactions and keys:** all of `CommandBarKeyMap`, unchanged. Selection highlight glides (`select` for keys, `glide` for pointer). The detail pane opens after the existing 120 ms dwell with `settle`. Prefix keys show as a chip at the field's trailing edge once typed; the always-on prefix strip in the action bar is removed (it is in the cheat sheet).
- **States:** empty query: Suggestions (frecency, 5). No results: the "Ask Claude" fallback row plus one line "No matches" in the section header position. Loading: waterline under the field only while a provider is still running after 150 ms. Provider error: a single row with a caution glyph and the cause. Toasts in the action bar's leading slot.
- **Emoji grid and inline controls:** tiles use `selection`; the inline slider is the compact `QLevelSlider`.
- **Changes vs today:** frame and sheet instead of one grey slab; typeset answer card; lowercase section labels; keycaps as real keycaps; one waterline instead of no loading signal; action bar shows the selected item's name leading.

### 5.6 Windows tool: snap ghost, picker, switcher [Skin; ghost Full]

- **Job:** J2.
- **Snap ghost [Full]:** target-rect preview: `accent` at 16% fill, 1.5 pt `accent` stroke, radius 12, and a centred size capsule (`numeralM`, for example `1280 × 800`). Click-through and non-activating as today. Appears with `fade` only (no scale: it must not look like a moving window).
- **Snap picker (600 x 364):**

```
░ arrange window ░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
░┌────────────────────────┬───────────────────────────────┐░
░│  mini screen map       │  halves    [◧][◨][⬒][⬓]       │░
░│  (current display,     │  thirds    [▏][▕][▎] ...      │░
░│   target highlighted)  │  quarters  [◰][◳][◱][◲]       │░
░│                        │  layouts   (Work) (Writing)   │░
░└────────────────────────┴───────────────────────────────┘░
░  Left half                    Apply ↩   Next display ⇥   ░
```

- **Switcher list (720 wide):** `QField` regular on glass; sheet with `QRow`s: app icon, window title, app name (secondary), trailing chips for display and Space when more than one; sections by app or recency as today. Grid mode: thumbnails in `QCard`s with the selected card edged in `accent`; title under each.
- **Keys:** unchanged, including the local monitor that exists only while the switcher is visible.
- **States:** no windows: `QEmptyState` "No windows match". Screen Recording not granted in grid mode: needs-permission empty state with a button to Settings; list mode keeps working. Accessibility not granted: needs-permission state.
- **Changes vs today:** shared rows, chips and tiles; the ghost becomes accent-tinted with a typeset size.

### 5.7 Quick controls [Full]

- **Job:** J6: change sound device, volume, dimming, keep-awake or a system state in one step.
- **Layout:** 360 wide, height follows content, `frameCompact`, `.modules` variant (cards on glass):

```
░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
░┌──────────────────────────────────┐░
░│ sound                            │░
░│ (♪ ━━━━━━━━━━━━━━━━━━──────  62 %)│░  QLevelSlider, 28 high, value inside
░│ ▣ MacBook Air Speakers      ●  1 │░  device rows, compact; ● = selected
░│ ▣ AirPods Pro                  2 │░
░│ mic  (USB Mic ▾)        [ mute ] │░
░└──────────────────────────────────┘░
░┌──────────────────────────────────┐░
░│ keep awake              (toggle) │░
░│ (30 min)(1 h)(2 h)(until off)    │░  QSegmented
░│ display too (toggle)   58:12 left│░  countdown numeral
░└──────────────────────────────────┘░
░┌──────────────────────────────────┐░
░│ dimming                          │░
░│ Built-in   (━━━━━━━────)   40 %  │░
░│ LG UltraFine (━━━──────)   20 %  │░
░│ lowers contrast; saves no power  │░  caption
░└──────────────────────────────────┘░
░ [◐ Dark] [▣ Lock] [☾ Sleep] [▤ Trash…] ░  glass tiles in one GlassEffectContainer
░  Sound · Volume     Adjust ←→   esc ░
```

- **Hierarchy:** the level you are adjusting is the largest thing in each card; values are numerals with units, right-aligned in a fixed column.
- **Interactions:** existing `ControlPanelKeys` (arrows move and adjust, number keys pick devices, Tab between modules). Focus is a 2 pt accent ring on the focused control. Destructive tiles (Empty Trash) keep the system confirmation.
- **States:** failure: the control springs back (`settle`) and a status line with `stateWash(warning)` appears inside that card stating cause and fix. Module off in Settings: card absent. No external display: one dimming row. Keep-awake countdown ticks on the 1 Hz clock only while the panel is visible.
- **Changes vs today:** Control Centre-style level sliders; cards on glass instead of grey boxes on a grey slab; typeset values; system tiles become a merged glass group.

### 5.8 Clipboard timeline [Full]

- **Job:** J3.
- **Layout:** 860 x 540 default, min 640 x 400, resizable; detail hides under the existing width threshold.

```
░  ⌕  Search clipboard                                    (type:image ×) ░
░  (all 128) (text 80) (links 14) (images 12) (code 9) (colours 4) (files 9) ░  filter chips with counts
░┌───────────────────────────────┬──────────────────────────────────────┐░
░│ pinned                        │  preview (type-aware, in a QWell)    │░
░│ ▤ API base URL            ⌘1  │                                      │░
░│ today                         │                                      │░
░│▐▤ "Glass frames, paper…"  ⌘2 ▌│  ──────────────────────────────────  │░
░│ ▣ screenshot 1280×800     ⌘3  │  source    Safari                    │░
░│ ◉ #2C6E63                 ⌘4  │  copied    14:06 · 2 min ago         │░
░│ yesterday                     │  size      312 characters            │░
░└───────────────────────────────┴──────────────────────────────────────┘░
░  Copied from Safari           Paste ↩   Plain ⇧↩   Pin P   Actions ⌘K   ░
```

- **Hierarchy:** the item text or thumbnail leads; the type is shown by the leading `TypeTile`, not by a word; time is in the section header and the detail meta table.
- **Interactions and keys:** all of `ClipboardKeyMap`, unchanged. Tab and Shift-Tab move across filter chips. Hover or selection reveals row actions (pin, delete). Delete shows a `QToast` with Undo (Z) and a 5 s countdown waterline.
- **States:** empty history: "Nothing copied yet. Copy something and it appears here." No results: "No clips match" plus the active operators as removable chips. Locked or paused monitor: a status line under the chips. Caps reached: toast (existing rule). Edit and zoom views replace the detail pane under `settle`.
- **Changes vs today:** filter chips with counts; one row component; meta as a typeset table; undo countdown visible.

### 5.9 Claude chat [Full]

- **Job:** J4: ask in place, see what Claude is doing and what it cost, never lose the frontmost app.
- **Layout:** 480 x 640, min 400 x 420.

```
░  ✦ Claude   Why is my Mac warm?          (Opus ▾) ($0.03) [✎] [⋯] ░  header on glass
░┌──────────────────────────────────────────────────────────────────┐░
░│                                       ( Why is my Mac warm? )    │░  user: selection-wash bubble
░│  Let me read the sensors.                                        │░  assistant: plain prose
░│  ▸ 2 tool calls · 0.6 s                                          │░  QChip tool; expands to QTaskRows
░│  ┌ memory pressure ┐┌ free space ┐┌ battery temp ┐               │░  QStatTiles (telemetry tool)
░│  │ 91 %  ◉◦◦       ││ 3.1 GB ◉◦◦ ││ 41 °C  ◉◦    │               │░
░│  └─────────────────┘└────────────┘└──────────────┘               │░
░│  Why it is warm                                                  │░  markdown: title type
░│  The SoC is at 58 °C ...                                         │░
░│  ┌ shell ───────────────────────────────── Copy ┐                │░  QCodeBlock
░│  │ top -l 1 -o cpu -n 5                         │                │░
░│  └──────────────────────────────────────────────┘                │░
░└──────────────────────────────────────────────────────────────────┘░
░  (selection: 312 chars ×)                                           ░  context chips
░  ( +   Message Claude                              (Opus ▾)  ↑ )   ░  QPromptBar on glass
░  Send ↩   New line ⇧↩   New chat ⌘N        sent only when you send ░
```

- **Hierarchy:** the answer is the content; process (thinking, tools) is collapsed by default into a `QDisclosure` or a tool chip; cost and model are quiet pills in the header.
- **Interactions:** existing keys. Tool confirmations (`write_clipboard` and others) are `QApprovalCard`s inline in the transcript showing the exact content; Return approves only when the card has focus. The model chip is a menu. Clicking a tool chip expands it in place.
- **States:**
  - Empty: three suggestion rows ("Why is my Mac warm?", "Summarise the selection", "What is using my battery?") and the privacy line.
  - No API key: needs-setup `QEmptyState` with an inline `QField` for the key (existing key prompt), nothing else.
  - Streaming: text appears as it arrives; a `QStatusPill` ("working 0:04") sits above the prompt bar; send becomes stop; a waterline runs on the prompt bar's top edge.
  - Cut off or failed: a status line with the cause and "Retry".
  - Usage popover: L3 popover with a `QTable` (input, output, cache, cost).
- **Changes vs today:** prompt bar and header float on glass; tool cards collapse to chips; telemetry tiles become typeset stat tiles with ripple state glyphs; the blue default accent and focus-ring-as-border are gone.

### 5.10 Claude selection popover [Full]

- **Job:** J4: improve or explain the text selected in any app, and put the result back.
- **Layout:** 440 wide, 196 to 460 high, `frameCompact`, placed near the pointer.

```
░┌──────────────────────────────────────────────┐░   choosing
░│ "Glass frames, paper holds. Liquid Glass…"   │░   the selection, 2 lines, secondary
░└──────────────────────────────────────────────┘░
░ (✎ improve 1)(↧ shorter 2)(✓ fix 3)(⇄ translate 4)(? explain 5) ░  QSelectionToolbar
░ ( Ask about this…                          ↑ ) ░

░┌──────────────────────────────────────────────┐░   result
░│ (changes | result)                            │░   QDiffView
░│ Glass frames the controls; paper holds the…   │░
░└──────────────────────────────────────────────┘░
░  Replace ↩    Copy ⌘C    Retry ⌘R    esc        ░
```

- **Interactions:** number keys pick an action; typing goes to the prompt; Return replaces the selection in the target app (existing AX path, target app re-activated as today); Command-C copies.
- **States:** working: the selection card shows a waterline and the status pill; no selection readable: "No selected text found. Copy it first, then press the shortcut." with the copy-fallback setting link; failure: status line with cause; long result scrolls inside the sheet card.
- **Changes vs today:** action chips with number keys replace the plain list; diff styling no longer relies on colour alone.

### 5.11 Plan & time [Skin]

- **Job:** J7.
- **Target layout (760 x 540):**

```
░  plan & time        (timers | stopwatch | focus | schedule)        [⚙] ░
░┌───────────────────────────────┬──────────────────────────────────────┐░
░│        ╭───────────╮          │ running                       3 of 5 │░
░│       ╱   tea       ╲         │ ◔ Laundry      44:58   [⏸][+1][×]    │░
░│      │    3:10       │        │▐◔ Tea           3:10   [⏸][+1][×]   ▌│░
░│       ╲  ends 20:34 ╱         │ ◔ Bread      1:30:00   paused        │░
░│        ╰───────────╯          │ finished                             │░
░│ ( 5m tea                  ↩ ) │ ◉ Stretch      done 1 s ago [restart]│░
░│ (1)(3)(5)(10)(15)(25)(45) min │                                      │░
░└───────────────────────────────┴──────────────────────────────────────┘░
░  3 timers, 1 paused        Start ↩   Pause space   Add a minute +       ░
```

- **Hierarchy:** the dial's numeral (`numeralXL`) is the one hero; the ring is 6 pt accent on a `lineStrong` track with no minute numbers around it (ticks only at 5-minute marks); rows carry a 16 pt `QRing` each.
- **States:** no timers: the dial shows the setter with the placeholder duration; Schedule without Calendar permission: needs-permission empty state (opt-in, working "no"); focus running: ring plus "focus" label and the session count.
- **Interactions:** unchanged. Sweep layers keep `WindowActivity` gating, now through `qSurfaceVisible`.
- **Changes vs today:** quieter dial (numbers round the face removed), typeset numerals, shared rows, segmented control on glass.

### 5.12 Trackpad scale [Skin]

- **Job:** J12.
- **Target layout (580 x 520):** header on glass with `QSegmented` for modes (check, calibrate, sensor, history, about). Sheet: hero card (grams in `numeralXL`, unit `g`, state word and ripple glyph: "stable"), stability shown as a 96 pt `QGauge` beside it, confidence as a `QLevelBar` with ticks, then the pad diagram in a `QWell`. Inspector stays a separate 280-wide popover built from `QTable`.
- **States:** no contact (numeral is an en dash, hint "Rest the object on the trackpad"), over range (warning status line), relative fallback (caution line, "relative only"), calibrating (wizard steps as `QTaskRow`s), paused after 3 minutes (button "Resume").
- **Changes vs today:** one hero; shared gauge and bar; honest-limits copy unchanged.

### 5.13 Telemetry dashboard, spec card, network test [Skin]

- **Job:** J8.
- **Target layout (1040 x 680 default, min 760 x 480):**

```
░ telemetry  ◉ system normal      (instruments | table)  ( ⌕ filter )  [⏸][⇪] ░
░ overview    ░┌───────────────────────────────────────────┬──────────────────┐░
░ power    ∿  ░│ ┌ power flow (wide card) ────────────────┐│ inspector        │░
░ thermal  ∿  ░│ │ adapter ▸ 8.31 W ▸ battery 83 %        ││ value, unit      │░
░ compute  ∿  ░│ └────────────────────────────────────────┘│ source · rate ·  │░
░ memory   ∿  ░│ ┌ cpu ───┐ ┌ gpu ───┐ ┌ memory ┐ ┌ temp ─┐│ age              │░
░ storage     ░│ │ 26 %   │ │ 14 %   │ │ 49 %   │ │44.7 °C││ thresholds       │░
░ ...         ░│ │ ∿∿∿∿∿  │ │ ∿∿∿∿   │ │ ∿∿∿∿   │ │ ∿∿∿∿  ││ chart (QWell)    │░
░ (QSidebarNav░│ └────────┘ └────────┘ └────────┘ └───────┘│                  │░
░  on glass)  ░└───────────────────────────────────────────┴──────────────────┘░
░ MacBook Air · M4 · up 3 d 04:12 · 91 metrics        Page ⌘1-9  Detail ↩  Copy ⌘C ░
```

- **Hierarchy:** three depths as in BRAND.md 10.1: glance (stat tiles), look (hover shows range and state), study (inspector). The overview is a bento grid of `QStatTile`s plus the power-flow card; instruments (die map, thermal map, core heatmap, battery pack) stay custom but re-base on Stillwater tokens and the single-hue ramp.
- **States:** sensor unavailable: tile absent, page lists it under "not readable on this Mac"; stale: tertiary plus age; frozen or scrubbing: a caution chip "frozen 14:06" in the header; table mode: `QTable`.
- **Spec card (880 x 600) and network test:** same frame and sheet; the exported PNG uses opaque `panel` (no glass) with typeset numerals; the network test shows a determinate waterline per phase and result stat tiles.
- **Changes vs today:** sidebar on glass with gliding highlight; arc gauges on the overview replaced by stat tiles with sparklines (more information in less ink); remaining `HUD*` use removed.

### 5.14 Autopilot task panel [Full, last in the cut order]

- **Job:** J9: watch, steer and stop delegated work.
- **Layout:** 820 x 560, min 640 x 420.

```
░ autopilot   (● working 0:42)             $0.12 · 18.4k tok   [ Stop ⌘. ] ░
░ (running 1)(queued 2)(finished 14)                                        ░  filter chips with counts
░┌──────────────────────┬──────────────────────────────────────────────────┐░
░│▐Sort screenshots    ▌│ Sort screenshots into folders                    │░
░│  step 3 of 5 · 0:42  │ ┌ plan ───────────────────────────────────────┐ │░
░│ Rename invoices      │ │ ① Find screenshots on Desktop     0.4 s  ✓   │ │░  QTaskRows
░│  queued              │ │ ② Group by month                  1.2 s  ✓   │ │░
░│ Weekly tidy          │ │ ③ Move 42 files                   0:12   ◔   │ │░
░│  queued              │ │ ④ Report                                 ○   │ │░
░│                      │ └──────────────────────────────────────────────┘ │░
░│                      │ ┌ needs approval ─────────────────── 1 of 1 ───┐ │░  QApprovalCard
░│                      │ │ Move 42 files to ~/Pictures/Screenshots?     │ │░
░│                      │ │ [1 Allow once] [2 Always for this folder]    │ │░
░│                      │ │                        [ Skip ] [ Allow ↩ ]  │ │░
░│                      │ └──────────────────────────────────────────────┘ │░
░└──────────────────────┴──────────────────────────────────────────────────┘░
░  Step 3 of 5                 Pause space   Stop ⌘.   Export log ⌘E          ░
```

- **Hierarchy:** Stop is always visible, top right, in every state. Then the current step, then approvals, then the log (collapsed `QDisclosure` under the plan).
- **Interactions:** existing keys (Command-period, Space, Command-E). The panel never activates qalm and never becomes key unless clicked.
- **States:** no tasks: empty state with the command bar hint ("Type Autopilot in the command bar"); running: status pill with elapsed, cost and tokens on the 1 Hz clock while visible; waiting: two rings once and the approval card focused; finished: result card with receipt lines and Undo where the tool supports it; failed or stopped: status line and the last step expanded.
- **Changes vs today:** removes the last `HUDTheme` use in Autopilot; steps become task rows with metrics; requests become approval cards; one status pill.

### 5.15 Autopilot quiet panels: plan card, request, first run, grant sheet [Full, with 5.14]

- **Job:** J9 and J13: approve a plan or request without the panel taking the keyboard; understand what leaves the Mac; grant access deliberately.
- **Layout:** `frameCompact` panels shown with `orderFrontRegardless`, never key until clicked (unchanged). Plan card 520 x 520: title, numbered `QTaskRow`s (pending), estimated cost numeral, autonomy level chip, "Run" primary and "Edit" quiet. Request 480 x 440: one `QApprovalCard` with pager. First run 480 x 400: three plain statements with symbols (what is sent, what is never sent, how to stop) and one primary button. Grant sheet: the app or folder, the access level as a `QSegmented`, the duration, and the exact consequence sentence.
- **States:** expired request (collapses to a receipt), several queued (pager), screenshots disabled by setting (statement shown).
- **Changes vs today:** shared approval card and task rows; identical wording and button order across all four.

### 5.16 Capture tools: OCR overlay, colour picker, snippets [Skin]

- **Job:** J10.
- **OCR overlay:** full-screen frozen frame as today; the selection rectangle uses the ghost style (accent 16% fill, 1.5 pt stroke) with a size capsule; the instruction is one glass capsule at the top centre ("Drag to select text · esc to cancel"). Result goes to the clipboard with an Island capture activity or a toast.
- **Colour picker:** the system `NSColorSampler` loupe (no qalm UI); the result appears as a clipboard colour item (5.8) and an Island peek showing the swatch and hex in `value` type.
- **Snippets:** rows in the command bar (5.5) with the expansion preview in the detail pane; the editor is in Settings.
- **States:** Screen Recording not granted: a notice with a button to Settings; nothing recognised: toast "No text found".
- **Changes vs today:** shared selection rectangle and capsule.

### 5.17 Automations (in Settings) [Skin]

- **Job:** J11.
- **Target layout:** a Settings pane. Rules as `QCard` rows: a sentence built from chips, "when (lid closes) then (mute output)", a `QToggle`, last run time and result glyph. Editor: three stacked cards (when, only if, then), each a list of chips with a "+" menu; a live sentence preview at the top; a "Test" secondary button. Templates as a grid of `QCard`s. Run log as a `QTable`.
- **States:** no rules: empty state with "Start from a template"; untrusted rule: caution status line with "Review"; paused: header chip "paused".
- **Changes vs today:** removes `HUDTheme` use; rules read as sentences.

### 5.18 Settings window [Skin, plus two new panes Full]

- **Job:** J13.
- **Layout:** unchanged normal `NSWindow` (the one intentional activation path), 820 x 580, `NavigationSplitView`. Background `canvas`; panes are `Form` with `.formStyle(.grouped)` restyled with kit rows; standard controls throughout.
- **Sidebar regrouped into labelled sections** (order is not a contract): *qalm*: General, Appearance (new), Shortcuts, Desktop (new). *Tools*: Command bar, Windows, Clipboard, Quick controls, Plan & time, Capture. *Instruments*: Island & menu bar, Telemetry, Sensors, Scale. *Agents*: Claude, Autopilot, Automations. Last: About.
- **Appearance pane [Full]:** theme (`pond` or follow the macOS accent), haptics (moved from General). Nothing else; light and dark follow the system.
- **Desktop pane [Full]:** section 6.9.
- **States:** permission rows show the ripple glyph with granted, not granted or not asked, and one button; a feature that is off shows its pane with the toggle and a one-line description only.
- **About:** `QMark`, version, data folder, complete-removal instructions, and the Acknowledgements list (section 13).
- **Changes vs today:** grouped sidebar; two new panes; all panes on one row style. Per-pane re-layout of existing feature panes is follow-up work.

### 5.19 Onboarding [Skin]

- **Job:** J13: get to a working command bar with only the permissions the user chooses.
- **Target layout (560 x 520):** one step per screen: `display` headline, one sentence, one control group, a step indicator (dots, static), "Continue" primary and "Not now" quiet on every permission step (C14). The "Your cockpit" step is renamed "At a glance" (cockpit language is retired) and gains a Desktop element toggle, off by default.
- **States:** permission granted while the window is open: the row's glyph changes with one ring. Closing by any route completes onboarding (unchanged).

### 5.20 Cheat sheet [Skin]

- **Job:** J13: recall shortcuts.
- **Target layout (520 x 420):** frame and sheet; two columns of `QRow` compact with keycaps trailing; the arrow cluster as `MiniScreen` tiles; unbound commands in a collapsed `QDisclosure`; a filter `QField` (type to filter).

### 5.21 What's-new notice and Diagnostics [Skin]

- **What's new (640 x 600, was "v2 notice"):** normal window shown only after the user's own first menu open (unchanged): `display` headline and up to 5 rows (symbol, one sentence, optional "Show me"). Reused for this redesign's release, including a row for the desktop element with a "Turn on" button.
- **Diagnostics (DEBUG, 420 x 420):** `QTable` of counters; gains the footprint counters in section 8.4.

### 5.22 Script output panels and live query windows [Skin]

- **Job:** J1: read the result of a script or a live query started from the command bar.
- **Target layout:** frame and sheet; output in a `QCodeBlock` without height cap (560 x 380); live queries (520 x 420) as a `QSelectionList` with a count in the header and a waterline while the query gathers. Exit status as a status line (normal or warning) with duration.

---

## 6. Desktop element: the day lens [Full]

### 6.1 Job and requirement

- **Job:** J5 and J7: when the desktop is in view (between tasks, after Show Desktop, on a second display), see where the day stands and what is next, without opening anything.
- **Owner requirement:** qalm is visible on the desktop itself, with no branding at all, as a single dynamic element.
- **Constraint:** real desktop widgets need a WidgetKit app extension, which needs Xcode. This is therefore an ordinary window at desktop level, owned by the app.

### 6.2 Which single element, and why

Chosen: **the day lens**, a glass disc holding a 24-hour ring (noon at the top, so "now" travels over the top like the sun) with today's events as arcs, a drop at now, and one typeset line in the centre saying how long until the next thing.

| Candidate | Useful at a desktop glance? | Why not chosen |
|---|---|---|
| **Day ring with next event and focus block** | Yes: "what is next and how long do I have" is the question people have when they surface between tasks; the menu bar clock does not answer it | Chosen |
| System pressure glyph (CPU, memory, heat) | Rarely: you look at the desktop when you are not working the machine; the Island, readout and Telemetry already cover it | Redundant; needs sensor subscriptions that wake irregularly; not actionable from a click-through element |
| Battery or power tide | Sometimes | Duplicates the menu bar battery and the Island |
| Clock digits only | No | Duplicates the menu bar clock |
| Text-only "next up" line | Yes | Small text over arbitrary wallpaper is the hardest thing to keep legible; less beautiful; it is kept as the lens's centre line |
| Now playing | Sometimes | The Island and Control Centre own it; changes too often for a minute cadence |
| Weather | Yes | Needs network and location; outside qalm's scope and rules |

The lens also works with no Calendar permission (date face plus qalm timers), so the opt-in permission has a working "no" (C14).

### 6.3 Anatomy

Size M is 176 pt across. All drawing is one `Canvas` plus three `Text`s.

```
              ╭──────── noon ────────╮
          ╭───╯   ▂▂▂ (event arc)    ╰───╮
        ╭─╯                             ●╰─╮      ● now-drop (9 pt)
       ╱              in                    ╲     track: 3 pt, ink 18%
 06 ─ │             12 min                   │ ─ 18   elapsed arc: 3 pt, ink 55%
       ╲        design review               ╱     event arcs: 5 pt, ink 45% (past 22%)
        ╰─╮                             ╭─╯       next event arc: 5 pt, accent
          ╰───╮                     ╭───╯         ticks at 0, 6, 12, 18 h: 1 x 4 pt
              ╰───── midnight ──────╯
```

| Part | Spec (size M) |
|---|---|
| Disc | 176 pt circle: glass plus `lensScrim` (6.5); no shadow, no border beyond the glass edge |
| Ring | Radius 72, centred; midnight at the bottom, clockwise, noon at the top |
| Centre, line 1 | `label` 11 pt, lowercase: "in", "now", "focus", a timer's name, or the weekday |
| Centre, line 2 | `numeralL` 30 pt with a `label` unit: "12 min"; 26 pt for "1 h 20" |
| Centre, line 3 | `label` 11 pt, one line, max 96 pt wide, tail-truncated: the event title, or the month |
| Ink | `textPrimary` of the lens's appearance; the lens follows the system appearance |

Centre priority ladder (first match wins):

| # | Condition | Line 1 / 2 / 3 | Ring extra |
|---|---|---|---|
| 1 | A qalm timer or focus block is running | name or "focus" / remaining "24 min" ("<1 min" under a minute; never seconds) / "until 15:30" | Accent arc from now to the end time |
| 2 | A calendar event is in progress | "now" / "18 min" / title | That event's arc in accent |
| 3 | A next event today starts within 10 h | "in" / "12 min" or "1 h 20" / title | Next event's arc in accent |
| 4 | Otherwise (or no Calendar access) | weekday / day of month / month | None |

All-day and declined events are ignored; the calendars shown follow Plan & time's existing calendar selection. With `desktop.showTitles` off, line 3 shows the start time instead of the title.

No wordmark, no ripple mark, no "qalm" text, no tooltip. The only link to qalm is Settings.

### 6.4 Window

`DesktopPanel: NSPanel` in `Sources/QalmCore/UI/Desktop/` (the only place desktop-level windows may be created; isolation rule added, 9.2).

| Property | Value | Why |
|---|---|---|
| Style | `[.borderless, .nonactivatingPanel]`; `canBecomeKey` and `canBecomeMain` false | Never takes focus |
| Level | `CGWindowLevelForKey(.desktopWindow) + 1` | Above the wallpaper, below desktop icons and every app window; icons are never covered |
| Mouse | `ignoresMouseEvents = true` always, except in positioning mode (6.8) | Clicks reach Finder's desktop: click-to-reveal-desktop, icon drags and context menus work as if the lens were not there |
| Collection behaviour | `[.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]` | On every Space; does not slide with Spaces or tile in Mission Control or Exposé; absent from full-screen Spaces and Command-backtick cycling |
| Other | `isExcludedFromWindowsMenu = true`, `hidesOnDeactivate = false`, `hasShadow = false`, `isOpaque = false`, clear background, `animationBehavior = .none`, `isReleasedWhenClosed = false` | Invisible to window management |
| Capture | `sharingType = .none` unless `desktop.showInCaptures` is on (default off) | Event titles stay out of screen sharing and screenshots by default |
| Content | `NSHostingView` inside the existing AppKit glass wrapper (`GlassBackground`, circular radius) | Reuses tested code |
| Accessibility | One static AX element: "Day, 14:06. Design review in 12 minutes." | The same facts are reachable in Plan & time; the lens needs no interaction |

### 6.5 Legibility on any wallpaper

- **Glass disc:** macOS 26 `NSGlassEffectView` style `.regular` (not `.clear`: regular adapts for legibility). The wallpaper shows through and tints the disc, which is what makes it feel part of the desktop.
- **Scrim:** `lensScrim` (62% of `panel` in light, `canvas` in dark) between glass and content. Worst case, ignoring the glass's own frosting: dark lens over a pure white wallpaper gives white-ish ink 5.1:1; light lens over pure black gives ink 5.4:1. So 11 pt labels pass 4.5:1 on any wallpaper, and the test `LensContrastTests` recomputes this. 62% is the floor; do not lower it.
- **macOS 15 fallback:** `NSVisualEffectView` material `.hudWindow`, behind-window blending, same scrim.
- **Reduce Transparency or Increase Contrast:** opaque `panel`/`canvas` disc with a 1 pt `hcLine` edge.
- **Render check:** the render kit draws the lens over three sample wallpapers (bright, dark, busy high-frequency) in light and dark (10.4).

### 6.6 Placement, sizing, displays

- **Size:** setting S, M (default), L = 13%, 17%, 22% of the shorter side of the display's `visibleFrame`, clamped to 120...280 pt and rounded to 4 pt. Type and strokes scale by `diameter / 176`, with text never below 11 pt (size S drops line 3 before shrinking text).
- **Default position:** bottom-left of the `visibleFrame`, inset 48 pt. Reason: icons fill from the top-right downward, Apple's widgets are usually placed top-left, the Dock is accounted for by `visibleFrame`.
- **Stored position:** a unit point within the `visibleFrame` (0...1, 0...1) per display, keyed by the display's UUID (`CGDisplayCreateUUIDFromDisplayID`), so resolution, scaling and Dock changes keep the relative place. The disc is always clamped fully inside the `visibleFrame`.
- **Displays:** setting "Show on": main display (default), all displays, or a named display. One panel per shown display; rebuilt on `NSApplication.didChangeScreenParametersNotification` (debounced by one run-loop turn). An unknown display uses the default position.

### 6.7 Update cadence and idle cost

The lens is event-driven with one coarse one-shot timer. Nothing below one minute ever happens.

| Trigger | Action |
|---|---|
| One-shot timer aligned to the next wall-clock minute (leeway 5 s) when the centre shows a countdown under 60 min or a running timer; aligned to the next 5-minute mark otherwise; 5-minute marks always in Low Power Mode | Redraw; reschedule |
| `EKEventStoreChanged` (through `CalendarProviding.observeChanges`), debounced 2 s | Refetch today's events once (at most 50 kept); redraw |
| qalm timer or focus block starts, changes or ends | Redraw; reschedule |
| `NSCalendarDayChanged`, `NSSystemClockDidChange`, time zone change, wake | Refetch; redraw; reschedule |
| Window `occlusionState` loses `.visible` (fully covered), screen locked, display asleep, session resigned, feature or setting off | Cancel the timer; do nothing until visible again |
| Becomes visible again | Redraw immediately; reschedule |

- The ring's drop moves 0.25 degrees a minute (about 0.3 pt at size M), so there is no animation of the ring at all. The centre numeral uses `contentTransition(.numericText(countsDown: true))`, one shot per change, skipped under Reduce Motion.
- EventKit is never queried on the minute tick; ticks only recompute from the cached list.
- Budgets (section 8): at most 1 wake a minute while visible and 0 while hidden; under 4 ms main-thread per redraw; at most 4 MB resident per display; zero cost when the setting is off (no window, no observers).

### 6.8 Positioning without ever taking clicks in normal use

- **Enter:** "Reposition..." in Settings > Desktop, or the command bar row "Move desktop element". There is no way to enter by clicking the lens.
- **In the mode:** the panel sets `ignoresMouseEvents = false`, moves to `.floating` level and shows a dashed 1.5 pt accent outline with a hint capsule under it: "Drag to move · arrows nudge · return to finish". Drag is handled by the panel's own `mouseDown`/`mouseDragged` (no monitors). Arrows nudge 8 pt (Shift 1 pt). It snaps to a 3 x 3 grid of anchor positions within 12 pt. The panel still cannot become key by click-through of other apps; arrow and Return keys are read from the Settings window while it is key, and from the command bar's own key handling in the second route.
- **Exit:** Return, Esc (reverts), the "Done" button in Settings, closing Settings, or 60 s without input (one-shot). On exit: `ignoresMouseEvents = true`, level back to desktop, position saved.
- **Without dragging:** the Desktop pane has a 3 x 3 position picker and a "Reset position" button, which is also the accessible route.
- **Guarantee (tested):** `ignoresMouseEvents` is true whenever the mode is not `.positioning`, and the mode cannot outlive 60 s of inactivity or the Settings window.

### 6.9 Settings > Desktop

| Control | Key (new, additive) | Default |
|---|---|---|
| Show the day lens on the desktop | `desktop.enabled` | off |
| Show on (main, all, a display) | `desktop.display` | `main` |
| Size (S, M, L) | `desktop.size` | `m` |
| Position: 3 x 3 picker, "Reposition...", "Reset" | `desktop.position.<displayUUID>` | bottom-left |
| Show event titles | `desktop.showTitles` | on |
| Show in screenshots and screen sharing | `desktop.showInCaptures` | off |
| Calendar access row (shared with Plan & time) | existing permission flow | not asked until switched on |

The pane shows a live miniature of the lens (the same view at 96 pt). If Plan & time is off, the pane says "The day lens uses Plan & time. Turn it on to show timers and events." and the lens falls back to the date face.

### 6.10 Code placement and the face seam

- `Sources/QalmCore/UI/Desktop/`: `DesktopPanel`, `DesktopHost` (displays, visibility, scheduling, positioning mode), `DesktopScheduler` (pure, clock-injected), and the versioned protocol:

```swift
public protocol DesktopFace: AnyObject {            // DesktopFaceAPI.version = 1
    static var id: String { get }
    func nextRefresh(after now: Date, lowPower: Bool) -> Date   // never sooner than 60 s
    @MainActor func makeView(diameter: CGFloat) -> AnyView
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken
}
```

- `Sources/QalmTime/Desktop/DayLensFace.swift`: the only face in this release; it owns the data it already has (calendar, timers, focus). `TimeFeature.start()` registers it; `stop()` removes it and the host closes its windows (C8).
- Future faces (a different instrument, or a user choice between faces) plug in through `DesktopFace` with no change to the host. One face at a time; the "single element" rule is part of the host.

---

## 7. Accessibility and localisation

### 7.1 Accessibility

| Area | Requirement |
|---|---|
| Contrast | Text 4.5:1, meaning-carrying graphics 3:1, in every theme, appearance and worst-case sheet (3.2.4, 6.5); unit-tested |
| Colour independence | State = glyph plus word; series 2 dashed; diff uses strike and underline; selection has a shape, not only a tint |
| Reduce Motion | Every token becomes `fade`; no ripple, roll, stagger or scale (3.7.2) |
| Reduce Transparency, Increase Contrast | Opaque frame and sheet, `hcLine` edges, `hcTextSecondary`, 3 pt focus ring (3.5) |
| Differentiate Without Colour | Extra triangle or cross before state words; menu bar readout gains a glyph |
| Keyboard | Every action reachable without the pointer; focus ring 2 pt `accent`, offset 2, radius of the control plus 2; focus order follows reading order; Esc always unwinds one level |
| VoiceOver | One element per instrument (label, value, unit, state); decorative layers hidden; lowercase-drawn labels carry the original string as the AX label; live regions polite and rate-limited (4.21, 4.23) |
| Pointer targets | Minimum 24 x 24 pt hit area even when the drawn control is smaller |
| Text size | Settings, onboarding and the Claude transcript follow the system text size up to 1.5x; fixed-size instruments do not, and expose values to VoiceOver and to the hover zoom |
| Non-activating panels | Remain operable with Full Keyboard Access and VoiceOver; focus is never taken from another app without the user's hotkey |

Each row has a render-matrix variant (10.4) or a unit test (8.3).

### 7.2 Localisation

- Strings stay in code as today (no resource bundles); all new strings go through the existing string helpers so a later catalogue is mechanical. English only in this release.
- Layout must survive 40% longer strings: no fixed-width text containers except numerals; chips and buttons grow; rows truncate the subtitle before the title; the lens truncates line 3.
- Numbers, dates, durations and units use `FormatStyle` with the user's locale (decimal separator, 12 or 24 hour clock, first weekday), through `QFormat`. The lens's ring always has midnight at the bottom regardless of locale.
- Lowercasing of labels is applied with the locale-aware `.textCase(.lowercase)`; languages where lowercasing changes meaning can switch it off in the theme (`labelCase: nil`), which is why it is a token.
- Right-to-left: rows, chips and bars mirror via SwiftUI layout direction; rings, gauges, the day lens and sparklines (time flows left to right) do not mirror.

---

## 8. Performance and footprint budgets

All existing budgets in `docs/V2-SPEC.md` section 12 stand. The redesign may not raise any of them. New and restated budgets, each with its test:

### 8.1 Budgets

| # | Budget | How it is tested |
|---|---|---|
| B1 | Idle (no qalm window visible, lens off): no change from today: under 0.5% CPU, under 165 MB resident, no timer under 5 s | Existing structural tests (Island, sensors, automations) stay green; manual `ps` check in RELEASE-CHECK N11 before and after |
| B2 | The kit starts no timers and no observers by itself | `KitIdleTests`: instantiate every kit component offscreen with `qSurfaceVisible = false`; assert the injected scheduler and clock received zero requests |
| B3 | No endless animation anywhere | `noRepeatForeverAnywhere` widened from `UI/HUD` to all of `Sources/`; also forbids `TimelineView(.animation`, `.repeatCount(.infinity`, `repeatCount = .infinity`, `.symbolEffect(` with `.repeating` and no count |
| B4 | Periodic view drivers: only `TimelineView(.periodic` at 1 s or slower, only behind `qSurfaceVisible` | Source scan test lists every `TimelineView(` and requires it to be in an allow-list file with its interval; `SurfaceVisibilityTests` checks the clock stops when the window is occluded, hidden or the screen sleeps (fake notifications) |
| B5 | At most 6 glass layers per surface, never nested | `QGlass` increments a counter in the render environment; `GlassBudgetTests` renders every catalogued surface and asserts count and nesting depth |
| B6 | Command bar: hotkey to first frame within the existing budget; `surfaceIn` never delays first responder | Existing layout and key-map tests; new `CommandBarAppearTests` asserts the field is first responder before the animation transaction is committed |
| B7 | Panel trees are released on close | Existing per-feature stop and release tests; new `PanelHostTests.contentIsReleasedOnClose` (weak reference to the root model) |
| B8 | Day lens: at most 1 wake per minute while visible, 0 when occluded, locked, asleep or off; EventKit never queried on a tick | `DesktopSchedulerTests` with an injected clock: `ticksAlignToTheMinute`, `fiveMinuteCadenceWhenNoCountdown`, `noTimerWhileOccluded`, `noTimerWhileLockedOrAsleep`, `offMeansNoWindowsNoObservers`, `tickDoesNotFetchEvents` |
| B9 | Day lens: under 4 ms per redraw, at most 4 MB resident per display | `DayLensRenderTests` measures 100 offscreen redraws (median under 4 ms on the CI runner, generous 3x ceiling to avoid flakes); memory is a manual RELEASE-CHECK line |
| B10 | Sparkline and chart: at most 60 points drawn; redraw only on a new sample while visible | `QSparklineTests` (decimation), reuse of the passive-subscription tests |
| B11 | Each rendered PNG under 300 KB; the whole render run under 120 s | Render kit asserts file size; CI job time |
| B12 | Binary size growth under 1.5 MB for the in-scope phases | `scripts/build-app.sh` output compared in the PR description (manual) |

### 8.2 Design rules that keep the budgets

- Glass is composited by the window server; a static panel over a static desktop costs nothing between frames. Do not animate anything behind or inside glass continuously.
- `Canvas` for rings, sparklines and the lens (one draw call, no view tree per point). No `.drawingGroup()` unless measured.
- One selection highlight per list (moved, not re-created). Lists stay lazy.
- Hover effects exist only on interactive rows and cards, and do no work without a pointer.
- The render kit, its sample wallpapers and its simulated glass are test-only code and are never linked into the app.

### 8.3 Contract tests (new or replaced)

`ThemeContrastTests`, `ThemeSchemaTests` (decode v1, unknown keys ignored, bad file falls back to `pond`), `ThemeBridgeTests` (every legacy `HUD*`/`Native*` token forwards to a Stillwater token), `KitSurfaceTests` (API manifest), `KitRenderSmokeTests` (every component, every state, light and dark, non-blank), `LegacyTokenUseTests` (after phase 4: no `HUDColor`, `HUDFont`, `NativeMetrics`, `NativeType` outside the bridge files and the [Skin] surfaces' allow-list, which shrinks to empty by P10), `ReduceMotionTests` (every motion token resolves to `fade`), `StateGlyphTests` (four states distinguishable in greyscale renders), `DesktopPanelTests` (level, behaviour flags, click-through invariant, positioning timeout), `LensContrastTests`.

### 8.4 Diagnostics counters (DEBUG window)

Live panels, live glass layers, active periodic timelines, desktop panels, next lens tick, theme id and schema version.

---

## 9. Coexistence compliance

### 9.1 Rule by rule

| Rule | How the redesign honours it | Evidence |
|---|---|---|
| No event taps, no global monitors (C5) | Nothing new listens outside qalm's windows. Lens positioning uses its own window's mouse events. Hover uses tracking areas and `onHover` in qalm's own views | `scripts/check-isolation.sh` unchanged rules; no new exceptions |
| No system-setting writes (C3, C11) | The UI layer writes only qalm's own `settings.json`. The lens reads the display list, calendar and wallpaper-independent glass; it writes nothing | Isolation script; `desktop.*` keys only |
| No focus stealing | All panels stay `.nonactivatingPanel`; `QPanelHost` does not change `FloatingPanel` activation; the lens and ghost can never be key; quiet Autopilot panels keep `orderFrontRegardless`. The only activation paths remain Settings, onboarding, what's new and system alerts | `FloatingPanelChromeTests` extended; `DesktopPanelTests.neverKeyNeverMain` |
| Private APIs read-only and only in `QalmSensors` (C4) | The kit, the lens and the render kit use public AppKit, SwiftUI, EventKit and CoreGraphics only. `CGWindowLevelForKey` is public | Isolation script |
| Menu bar clicks never blocked (C13) | Status item and readout remain native `NSStatusItem`s with a native `NSMenu`; the Island's hit area is unchanged; no new window sits at or above the menu bar | `IslandGeometryTests`; no new window above `.floating` except in lens positioning mode, which is `.floating` and user-started |
| Desktop clicks never blocked (new, same spirit) | The lens is click-through at all times outside positioning mode, sits below icons, and is absent from full-screen Spaces | `DesktopPanelTests.clickThroughUnlessPositioning`, `.positioningEndsAfterSixtySeconds` |
| Add, never replace (C2) | No system UI is replaced or covered: not Spotlight, not Control Centre, not the Dock, not Apple's widgets | Design review |
| Opt-in permissions with a working "no" (C14) | The lens works without Calendar access; switcher grid, OCR and Schedule keep their needs-permission states | Empty-state renders in the catalogue |
| Independent switches, clean stop (C8) | `desktop.enabled` off or Plan & time off closes lens windows and observers; theme change needs no restart | `offMeansNoWindowsNoObservers`; `FeatureRunnerTests` |
| Fail visibly (C10) | Every surface has an explicit failed state (status line or empty state); nothing fails silently into a blank panel | Catalogue contains a failed-state render per [Full] surface |
| Agents never get the last word (C16, C17) | `QApprovalCard` shows exact content, never defaults to a destructive option, and Stop is always visible | Autopilot UI tests |

### 9.2 Isolation script additions (made by the implementation PRs, not by this document)

- `desktopWindow`, `desktopIconWindow` and `kCGDesktop` may appear only under `Sources/QalmCore/UI/Desktop/`.
- `ignoresMouseEvents = false` may appear only in `DesktopHost.swift` (positioning) and existing allow-listed files.
- `QalmRenderKit` may be imported only by test targets (same rule as `QalmAutopilotTestKit`).
- `Sources/QalmCore/UI/Kit/` may not import or name any feature target.

---

## 10. Rendering and screenshot plan

### 10.1 Goal

One command renders every surface, in every required variant, to PNG, with no app launch, no Xcode and no permissions, so the owner can review the redesign and reviewers can see each PR's effect.

```
QALM_RENDER_DIR="$PWD/docs/screenshots/redesign" scripts/test.sh --filter RedesignRenders
```

Optional: `QALM_RENDER_ONLY=commandbar,claude` (surface ids), `QALM_RENDER_VARIANTS=light,dark`. With `QALM_RENDER_DIR` unset the suites are skipped (as today, so CI is unaffected). The six existing `QALM_*_SNAPSHOTS` variables keep working until P10.

### 10.2 The kit

- New test-only target `QalmRenderKit` (`Sources/QalmRenderKit/`, depends on `QalmCore`; not a dependency of the `qalm` executable; import forbidden outside test targets).
- One technique: offscreen borderless `NSWindow` + `NSHostingView` + `layoutSubtreeIfNeeded` + a short run-loop spin + `cacheDisplay(in:to:)` into an `NSBitmapImageRep` at 2x. This draws real AppKit-backed controls (sliders, toggles, text fields, lists), which `ImageRenderer` cannot, so the per-feature offscreen flags and look-alike drawings are deleted as surfaces migrate.
- API:

```swift
public enum Render {
    public static func png<V: View>(_ view: V, id: SurfaceID, state: String,
                                    size: CGSize, variants: Set<Variant> = .standard,
                                    backdrop: Backdrop = .dusk) throws
}
public enum Variant { case light, dark, increaseContrast, reduceTransparency, reduceMotion }
public enum Backdrop { case dusk, noon, busy, flat }   // drawn in code, no image files
```

- `SurfaceID` is a `CaseIterable` enum of every surface in section 5 plus `desktopLens` and `kit`. Each feature's test target registers its surfaces and states with `@testable import` (views stay `internal`). `RenderCatalogTests` fails if a [Full] surface has no entry, or lacks its empty, loading and failed states.

### 10.3 Simulating glass

Real `NSGlassEffectView` cannot be captured offscreen. The kit sets `\.qGlassMode = .simulated(backdrop)`; in that mode `QGlass` (the kit's single glass entry point, used by `QPanelFrame`, glass buttons and the lens) draws: the backdrop cropped to its rect and blurred once (Core Image Gaussian, radius 30), saturation +20%, `frameTint`, a 1 pt inner highlight (white 30% at the top fading to 0) and a 0.5 pt outer edge (black 12%). The sample wallpapers are code-drawn gradients: `dusk` (blue to rose, like today's screenshots), `noon` (bright sky), `busy` (high-contrast stripes and noise for worst-case legibility), `flat` (grey, for small files). The simulation is labelled in the catalogue as an approximation; final judgement of glass is on a real Mac (RELEASE-CHECK).

### 10.4 Matrix and output

| Set | Variants | Backdrops |
|---|---|---|
| Every [Full] surface, every state | light, dark | dusk |
| Every [Full] surface, main state | increase contrast, reduce transparency (light and dark) | dusk |
| Every [Skin] surface, main state | light, dark | dusk |
| Component kit sheet (every component and state on one page per group) | light, dark, increase contrast | flat |
| Desktop lens: four ladder states, sizes S, M, L | light, dark, reduce transparency | dusk, noon, busy |

Output: `docs/screenshots/redesign/<surface>/<surface>-<state>-<variant>.png`, opaque, 2x, each under 300 KB, plus a generated `docs/screenshots/redesign/index.html` contact sheet (plain HTML, no scripts) grouping files by surface. Before-and-after pairs reuse the existing files under `docs/screenshots/`.

### 10.5 What the renders assert

Not golden images. Each render asserts: non-blank, expected pixel size, more than a minimum count of distinct colours, file size, glass layer count (B5), and for text-bearing kit components a sampled contrast between the darkest and lightest text pixels and their neighbourhood. Greyscale conversion of the state-glyph sheet must keep four distinct shapes.

### 10.6 Limits

Needs a logged-in GUI session (WindowServer). Over plain SSH or on CI the suites skip. Symbol effects, springs and glass refraction are not captured; motion is reviewed on device with the checklist in P6.

---

## 11. Implementation plan

Phases are PR-sized (one squash-merged PR each unless split is noted), ordered so the app is shippable after every phase. **P0 to P6 are IN SCOPE for this branch** (one implementation pass by a few engineers). P7 to P10 are follow-ups. Within P4 there is an explicit cut order: if time runs out, cut from the bottom.

Suggested split for three engineers after P1: A = P2 kit (controls, lists) then P4a, P4c; B = P2 kit (data, agent, feedback) then P4b, P4e; C = P0, P3, then P5 and P4d.

### IN SCOPE

| Phase | Work | Acceptance criteria |
|---|---|---|
| **P0 Render kit** | `QalmRenderKit` target, `Render.png`, backdrops, simulated glass, `SurfaceID`, catalogue driver, `index.html`; register the existing surfaces as they are today to produce a baseline set | The one command (10.1) writes a PNG for every surface in light and dark into `docs/screenshots/redesign/baseline/`; suites skip when the variable is unset; isolation script forbids importing the kit from app targets; CI green |
| **P1 Tokens and theme seam** | `Kit/Tokens/*`, `QalmTheme` v1, `ThemeRegistry` (`pond`, `system`), `ResolvedTheme`, `QRendering`, `qSurfaceVisible`, `QFormat`; legacy `HUD*` and `Native*` tokens forward to Stillwater; `appearance.theme` key | `ThemeContrastTests`, `ThemeSchemaTests`, `ThemeBridgeTests`, `ReduceMotionTests` pass; existing `HUDTokenTests` assertions that still apply are ported, not deleted; every existing surface renders with the new palette, type and radii with no layout change; `noRepeatForeverAnywhere` widened to all of `Sources/` and passing |
| **P2 Component kit** | All components in section 4 (may be split into two PRs: containers, controls, lists / data, agent, feedback); `QGlass`; `KitSurface.json` | `KitRenderSmokeTests`, `KitSurfaceTests`, `KitIdleTests`, `GlassBudgetTests`, `StateGlyphTests` pass; the kit sheet renders for all variants; no component needs an offscreen flag; `BreathGroup` has no remaining call sites in the kit |
| **P3 Frame adoption and shell** | `QPanelHost` and `QPanelFrame` wired into `FloatingPanel` so all panels get frame and sheet; menu bar ripple glyph and menu (5.1); readout colours (5.2); notices (5.4); snap ghost (5.6); Settings sidebar grouping and Appearance pane (5.18) | Every floating panel shows the glass frame with a sheet or module cards and passes `GlassBudgetTests`; `FloatingPanelChromeTests` extended and green (activation behaviour unchanged); status menu matches 5.1; `SurfaceVisibilityTests` pass |
| **P4 Flagship surfaces** (cut order, top first) | **a** Command bar (5.5). **b** Claude chat and selection popover (5.9, 5.10). **c** Quick controls (5.7) and Clipboard (5.8). **d** Island content (5.3). **e** Autopilot task panel and quiet panels (5.14, 5.15) | Per surface: layout matches the wireframe; all states in the spec are in the render catalogue (empty, loading, failed included); key-map tests unchanged and green; no `HUD*`/`Native*` use left in that surface (`LegacyTokenUseTests` allow-list shrinks); feature budget tests green; before-and-after PNGs in the PR |
| **P5 Desktop element** | `UI/Desktop/*`, `DayLensFace` in `QalmTime`, Settings > Desktop pane, command bar row, onboarding toggle, isolation rules (9.2) | All B8 and B9 tests and `DesktopPanelTests`, `LensContrastTests` pass; off by default; lens renders for the matrix in 10.4; manual check on the reference Mac: clicks pass through to icons and wallpaper, absent from Mission Control tiles and full-screen Spaces, pauses when covered and when locked, positioning mode exits on every route |
| **P6 Gates and review set** | Full render run committed to `docs/screenshots/redesign/`; RELEASE-CHECK additions (real-glass legibility over three wallpapers, motion checklist, idle `ps` measurement, lens memory); Acknowledgements in About; what's-new rows | Owner sign-off on the PNG set; idle CPU and RSS within B1 on the reference Mac; `scripts/test.sh` and `scripts/build-app.sh` green with warnings as errors |

Honest estimate: P0 to P3 are about 40% of the effort, P4 about 45%, P5 about 10%, P6 about 5%. P4e is the likeliest cut; if it is cut, Autopilot still gets the new tokens and frame from P1 and P3 and moves to P7.

### FOLLOW-UP (not this branch)

| Phase | Work | Acceptance criteria |
|---|---|---|
| P7 Telemetry | Re-layout to 5.13; instrument kit re-based on `QRing`, `QSparkline`, `QStatTile` | No `HUD*` use in `QalmTelemetry`; overview budget (under 2% CPU on AC) re-measured |
| P8 Time and Scale | Re-layout to 5.11, 5.12 | Sweep layers gated by `qSurfaceVisible`; render states complete |
| P9 Remaining surfaces | Windows picker and switcher (5.6), Capture (5.16), Automations (5.17), Settings feature panes (5.18), Onboarding (5.19), cheat sheet (5.20), what's new and Diagnostics (5.21), script and live panels (5.22) | Each matches its target layout; catalogue complete for all `SurfaceID`s |
| P10 Clean-up | Delete `UI/HUD` and `UI/Native` bridges, old snapshot suites and variables; update BRAND.md sections 9 and 10 and V2-SPEC section 5 to point here; consider user theme files | `LegacyTokenUseTests` allow-list empty; no deprecated symbol left |

### Definition of done for any phase

Tests and isolation check green; no new warning; render PNGs for touched surfaces attached; every new string follows the voice rules; no new settings key renamed or removed; no budget in section 8 exceeded.

---

## 12. Risks and open questions

### 12.1 Risks

| Risk | Likelihood | Effect | Mitigation |
|---|---|---|---|
| Real Liquid Glass looks different from the simulation (tint strength, edge highlights, adaptive darkening) | High | Token opacities (`frameTint`, `lensScrim`) need tuning | Contrast never depends on glass (sheet and scrim are tested in the worst case); P6 includes an on-device tuning pass limited to those two tokens |
| Desktop-level window interacts badly with Apple's desktop widgets, Stage Manager, or "click wallpaper to reveal desktop" | Medium | Lens overlaps or is hidden by system UI | Level is below icons; position is user-set; manual matrix in P5; fall back to `.desktopIconWindow - 1` if widgets draw above it |
| `sharingType = .none` is not honoured by every capture path on recent macOS | Medium | Event titles could appear in a screen share | `desktop.showTitles` off is the reliable control; the Settings text says so plainly |
| `occlusionState` for a desktop-level window is reported differently than for normal windows | Medium | Lens ticks while covered (still only 1 per minute) or fails to resume | Wake, unlock, Space-change and screen-parameter notifications also trigger a redraw; worst case cost is one wake a minute |
| Legacy bridge changes every surface at once in P1 | Medium | A [Skin] surface looks wrong until its follow-up | Baseline versus P1 renders reviewed for every surface before merge |
| Scope: P4 is large | Medium | Not all flagship surfaces land | Explicit cut order; bridge and frame guarantee no surface is left on the old look |
| Rounded titles and lowercase labels read as "too soft" or hurt scanning | Low | Identity needs adjusting | Both are single tokens (`title` family, `labelCase`) |
| The 1 Hz shared clock is misused for more views | Low | Idle cost creeps up | Allow-list test B4 |
| macOS 15 fallback drifts from the macOS 26 look | Medium | Two looks again | Fallback is specified per layer (3.5); render kit can force `qGlassMode = .material` |

### 12.2 Open questions for the owner

1. **Accent:** is pond (teal) the default, with "follow macOS accent" as the option, or the other way round?
2. **Lens dial:** 24-hour ring with noon at the top (chosen) or a waking-hours ring (for example 06:00 to 24:00) with more room per event?
3. **Lens default corner:** bottom-left is proposed; is there a preferred corner on the reference Mac?
4. **Minimum deployment:** keep the macOS 15 fallback paths, or raise the minimum to macOS 26 and delete them (simpler, smaller)?
5. **Breathing:** retired here in favour of the status pill and elapsed time. Keep it anywhere (for example the Island's idle glyph)?
6. **Event titles on the desktop:** on by default (proposed, hidden from captures) or off by default?
7. **Menu header row** with pinned metrics: wanted, or should the menu stay text-only?
8. **Autopilot in this branch (P4e):** keep as last in the cut order, or protect it by moving Clipboard to follow-up?

---

## 13. Acknowledgements and licences

Policy: ideas only. No code, CSS, markup, assets or text were or will be copied from any source below; every component is written from scratch in SwiftUI and AppKit. Re-implementing an idea does not trigger these licences' notice requirements; the list is a courtesy and is shown in Settings > About > Acknowledgements.

### 13.1 Sources used, and why these

| Source | Licence | What it inspired here | Why chosen |
|---|---|---|---|
| Apple Human Interface Guidelines, Liquid Glass and materials guidance, SF Symbols, SF fonts | Apple's developer terms; SF Symbols and system fonts used through system APIs only | Frame-and-sheet layering, glass controls, Control Centre-style sliders, iconography | The platform itself; the redesign must look native first |
| beautifului.dev ("Crafted primitives for AI-native interfaces") | MIT, Copyright (c) 2026 Shane Levine (as stated by the owner at `/license`; re-verify before release, since the earlier sources research could not fetch the site) | Approval card, tool chips, task rows, thinking disclosure, prompt bar, status pill with elapsed time, filter chips with counts, gliding sidebar highlight, insight cards, code block, selection actions, search empty state | The only source in the set designed for agent interfaces, which is exactly Claude, Autopilot, the command bar and the selection popover; its pill-and-card calm matches the brand. Not used wholesale: its looping loader and shimmer conflict with the footprint rules, and it has no instrument or notch vocabulary |
| Magic UI | MIT | Number ticker (as numeric content transitions), bento grid for the Telemetry overview | Best reference for the data roll; everything animated-forever from it is excluded |
| Cult UI | MIT, Copyright (c) 2023 Jordan-Gilliam | Sliding segmented pill, dynamic-island morph reference | Closest reference to the Island and to merged glass controls |
| HyperUI | MIT, Copyright (c) Mark Mead | Stat tile density, hover row actions, table layout | Accessibility-checked, restrained layouts |
| Animata | MIT, Copyright (c) Animata | Progress ring and timer proportions | Simple, bounded animations |
| shadcn/ui and cmdk | MIT | Command palette structure, action menu, key hints | The de facto command palette reference |
| uiverse.io (galaxy repository) | MIT | Toggle thumb feel, toast countdown bar | Small, single-purpose ideas |
| qalm's own `docs/BRAND.md` | Project | Palette, ripple, voice, numerals | Continuity with the brand |

### 13.2 Considered and not used

| Source | Reason |
|---|---|
| Aceternity UI | Licence is per-item and not clearly MIT; style is showy and continuous, against principles 2 and 3 |
| React Bits | MIT plus Commons Clause; mostly animated backgrounds and text effects with no job here |
| 21st.dev | Per-author licences that cannot be verified as a set |
| beUI | Overlaps the sources above without adding a pattern qalm needs |

### 13.3 Trademarks

"Claude" is Anthropic's name and is written as they write it. Apple, macOS, SF Symbols and Liquid Glass are Apple's. The desktop element carries no marks of any kind, including qalm's.
