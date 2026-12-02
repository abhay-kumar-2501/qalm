# Audit of docs/UI-REDESIGN-PRD.md ("Stillwater")

Auditor: independent review, 2026-12-02. Inputs: the PRD (1409 lines), the owner's request, `docs/BRAND.md`, the code under `Sources/` and `Tests/`, `scripts/check-isolation.sh`, the current renders in `docs/screenshots/`, git history, the inventory and sources notes, and a fetch of beautifului.dev. Nothing was built or run except a small WCAG contrast script (numbers below are from it).

Severity: **Blocker** = must change before implementation starts; **Major** = will cause a wrong result, a failed acceptance criterion or a rule breach if left alone; **Minor** = fix while editing.

## Verdict

**Revise, then implement.** The PRD is careful about coexistence, footprint, seams and rendering, and the job table (2.2) is solid. It needs changes before one implementation pass begins. Two things block it. First, the visual direction is mostly the pre-#20 BRAND.md system applied again, so the owner may see it as "what we had" or "what we have". Second, the desktop element's contrast figures are wrong, so its own test cannot pass. There are also 13 Major findings: internal contradictions, test holes, and a scope that is too large for one pass.

Findings: **2 Blocker, 13 Major, 27 Minor** (42 total).

---

## 1. Owner fit

**F1 Blocker: Stillwater is mostly BRAND.md section 10 again, and the PRD does not say so.**
- The palette is "carried over from BRAND.md section 9 unchanged" (PRD 3.2.1, l.126).
- The type table matches BRAND.md 10.2 almost row for row: display 34 light Rounded, hero/numeralL 30 regular Rounded, title 15 semibold Rounded, label 11 medium Rounded lowercase with +0.3 tracking, value 15 SF Mono (PRD 3.3, l.198-216 vs BRAND.md l.263-276).
- The radii, the ripple, `tide`, the "still pond" idea and lowercase labels also come back.
- Commit `9575cff` (PR #20, "native macOS 26 look") deliberately removed exactly this from every surface except the Island: lowercase labels, ripples, breath, the sage accent and the Appearance pane. Its stated aim was to make panels look native. The owner now dislikes the result, but nothing shows the owner liked the earlier system either.
- The PRD's diagnosis (1.1) never mentions this history. Its cure is mostly "apply BRAND.md consistently, plus a glass frame".
- That may be the right answer. But the owner's verdict on it is unknown, and the whole single pass rests on it.

Required: add a "history and why this time is different" paragraph to 1.1. Add an owner direction gate before P2: render 2 or 3 directions (for example Stillwater as written, a darker "deep pond" frame with a translucent sheet, and an accent-follows-macOS variant) on 2 flagship surfaces from P0 and P1, and let the owner pick before the kit is built.

**F2 Major: the visible change on the in-scope surfaces is small, and the "cool" layer is thin.**
- The sheet is 94% opaque `panel` (`#F8FAF9`). In light mode that is the near-white slab the owner sees today (`docs/screenshots/commandbar/commandbar-suggestions.png`, `commandbar/control-panel.png`). Glass shows only in an 8 pt gutter and the header and footer strips.
- The command bar wireframe (5.5) keeps today's geometry exactly: 760 wide, 60 field, 40 rows, 36 action bar, 420 body. "Frame radius becomes 24" is already true, since `CommandBarLayout` has a glass radius of 24 per the inventory.
- The three most visually distinctive surfaces are [Skin] and deferred to P7 and P8: Telemetry, the Plan & time dial and Scale.
- The result is that the PNG set the owner judges will show teal instead of blue, Rounded numerals, lowercase labels and a glass rim. That is the same layout in a new colour.

Required:
- (a) Bring one visually rich surface into scope. The Telemetry overview bento, or the Plan & time dial, would serve better than P4e Autopilot, which is already last in the cut order.
- (b) Give the frame more presence: a taller glass header band with the title and segmented control, and the accent-tinted glide highlight.
- (c) State the before-and-after pairs the owner will judge in 10.4.

**F3 Minor: lowercasing labels lowercases acronyms.** The wireframes show "41 °C soc" (5.1), "cpu" and "gpu" (5.13), and "telemetry" titles. "SoC" becoming "soc" is wrong, and lowercase acronyms read worse. PR #20 removed lowercasing partly for this reason. Add a rule: acronyms and proper nouns in labels keep their case. Better, make `labelCase` default to sentence case and let the owner choose.

**F4 Minor: the accent.** Today's panels follow the user's macOS accent (`Color.accentColor`, from #20). The PRD makes teal the default and leaves the reverse as open question 1. Put this choice in the F1 direction gate rather than leaving it open in 12.2.

## 2. MECE, contradictions, coverage

**F5 Major: glass on glass.**
- 3.5 (l.248) says "glass is never placed on glass", and B5 (l.1207) asserts the nesting depth.
- Yet `QButton.glass` and `glassProminent` are "only on the frame layer" (4.5). The `QSegmented` pill on glass (4.6), `QPromptBar` (4.8, `glassEffect(.regular.interactive())`) and the quick-controls tile group (5.7) all sit on the L0 `NSGlassEffectView` frame. That is glass on glass by any count, so `GlassBudgetTests` as written fails on the first flagship surface.

Required: define the allowed case explicitly. For example, "L0 frame plus one `GlassEffectContainer` of controls placed directly on the frame counts as depth 1; glass over L1 or L2 content counts as depth 2 and is forbidden." Make B5 assert that definition.

**F6 Major: the PRD gives two different results for "Plan & time off".**
- 6.9 (l.1145) says the lens "falls back to the date face".
- 6.10 (l.1160) says `TimeFeature.stop()` removes the face and the host closes its windows.
- 9.1 C8 (l.1247) says "Plan & time off closes lens windows".

Pick one. Recommended: the date face (or the improved fallback from F14) lives in `QalmCore/UI/Desktop` as the host's default face. `DayLensFace` overrides it when Time is running.

**F7 Minor: phase tags disagree.** P5 adds an onboarding toggle and P6 adds what's-new rows, but 5.19 and 5.21 are [Skin] in P9. Say these are small additions to the existing views in P5 and P6.

**F8 Minor: the TimelineView rule excludes code that already exists.** 3.7.2 rule 3 (l.317) and B4 (l.1205) allow only `TimelineView(.periodic`. The code already uses `TimelineView(.everyMinute)` (`Sources/QalmTime/UI/StopwatchFace.swift:68`, `Sources/QalmTime/UI/ScheduleTab.swift:32`) and an ungated `.periodic` in `Sources/qalm/Diagnostics.swift:35`. Name these in the B4 allow-list, and allow `.everyMinute`.

**F9 Minor: the lens size does not match its own formula.** "Size M is 176 pt" (6.3), but M is 17% of the shorter side of `visibleFrame` (6.6). On the reference 13" Air (1470 x 956 pt, visible height about 900) that gives about 150 pt. State M as the formula and draw the anatomy at a reference diameter.

**F10 Minor: the simulated glass would ship in the app.** 8.2 (l.1221) says the simulated glass "is test-only and never linked into the app". But `QGlass`, in the shipping `QalmCore` kit, has a `.simulated(backdrop)` mode that does a Core Image blur (10.3). Make `QGlass` read an injected renderer from the environment, and put the simulation code in `QalmRenderKit`.

**F11 Minor: Autopilot surfaces are missing.** 5 claims every surface appears exactly once, but the AUTOPILOT-V3-PRD section 9 surfaces are absent: history and replay timeline, schedules, skills, takeover and hand-back, and the Autopilot settings pane. Add one line mapping them to kit parts (`QTable`, `QTaskRow`, `QStatusPill`) so later work does not invent new parts.

**F12 Minor: there is no calendar selection to follow.** 6.3 says the lens's "calendars shown follow Plan & time's existing calendar selection". No such selection exists: `Sources/QalmTime/TimeServices.swift:162` queries `calendars: nil`. Declined events are already filtered at l.165. Reword this, or scope a calendar picker.

**F13 Minor: chips on glass break the text rule.** The clipboard filter chips (5.8) and the quick-controls footer (5.7) are drawn on the frame glass. 3.2.3 says text on glass uses only vibrant styles. Say that chips carry their own opaque `inset` fill, so token text rules apply.

## 3. Usefulness

**F14 Major: the lens's fallback face is the option 6.2 rejected.**
- With no Calendar access, or Time off, the lens shows weekday, day and month (ladder row 4).
- 6.2 rejects "clock digits only" because it "duplicates the menu bar clock".
- Calendar access is opt-in and off by default, and EventKit only sees calendars added to macOS Calendar. So the date face is the likeliest first impression.

Required: make the no-calendar face useful from qalm's own data. For example, a day-progress ring with today's focus total and timer count. On battery it could add the "time left" arc. It should always show the next qalm timer.

**F15 Minor: the menu header row duplicates other readouts.** The pinned-metrics header row (5.1) repeats the readout and the Island. Omit it by default when the menu bar readout is on, or resolve open question 7 before P3.

**F16 Minor: P2 builds parts with no in-scope consumer.** `QSidebarNav` (Telemetry), `QGauge` and `QLevelBar` (Scale and Telemetry) and most of `QSparkline` have no consumer in P3 to P5. See F28.

**F17 Minor: `stagger` slows the speed surfaces.** On the command bar and clipboard (J1, J3), up to 160 ms of stagger on rows makes results feel late. Forbid stagger on speed surfaces.

## 4. Rule compliance (coexistence, footprint, motion, real APIs)

API claims checked and correct:
- `NSGlassEffectView` has `style` (`.regular`/`.clear`), `tintColor`, `cornerRadius` and `contentView`.
- SwiftUI has `glassEffect(_:in:)`, `Glass.regular.tint().interactive()`, `GlassEffectContainer`, `glassEffectID(_:in:)`, `.buttonStyle(.glass/.glassProminent)` and `.symbolEffect(.drawOn)` on macOS 26.
- `CGWindowLevelForKey(.desktopWindow)` and `.desktopIconWindow` are public, as are `NSWindow.occlusionState`, `sharingType` and `.canJoinAllSpaces/.stationary/.ignoresCycle`.
- `CGDisplayCreateUUIDFromDisplayID` is public.
- Nothing in the PRD needs an event tap, a global monitor or a settings write. Lens dragging uses the panel's own events.
- Widening `noRepeatForeverAnywhere` to all of `Sources/` passes today, because the code has no `repeatForever`.

**F18 Major: B3 misses the loops that exist today.**
- Indefinite symbol effects with `isActive:` run until they are switched off. An example is `.symbolEffect(.variableColor.iterative, isActive: model.isBusy ...)` at `Sources/QalmClaude/Chat/ChatHeader.swift:44`.
- Indeterminate `ProgressView()` spinners animate continuously: `ChatHeader.swift:38`, `Chat/MessageViews.swift:57`, `Chat/ToolCardView.swift:85`, `QalmClipboard/Previews/ImagePreview.swift:22`, `QalmTelemetry/Views/PanelCards.swift:60`.
- The PRD says "never a spinner" (3.1), but B3's patterns (`repeatForever`, `TimelineView(.animation`, `.repeatCount(.infinity`, `.repeating`) catch none of these.

Required: add `ProgressView()` with no `value:`, and `.symbolEffect(` with `isActive:` for indefinite effects (pulse, variableColor, breathe, rotate, wiggle with repeat). Use an allow-list for [Skin] files that shrinks to empty by P10.

**F19 Minor: the isolation rules in 9.2 need detail.**
- The script's convention is to add self-test cases for every new rule.
- The rule "`ignoresMouseEvents = false` only in DesktopHost.swift and existing allow-listed files" must name `Sources/QalmIsland/Island/Windows/IslandPanels.swift:101`. There is no existing allow-list.

**F20 Minor: the `.fullScreenNone` rationale is wrong.** `.fullScreenNone` means the window cannot itself be made full screen. The lens stays out of full-screen Spaces because it lacks `.fullScreenAuxiliary` and sits at desktop level. Fix the "Why" column, and have `DesktopPanelTests` assert that `.fullScreenAuxiliary` is absent.

**F21 Major (privacy): event titles show on the desktop by default.**
- `desktop.showTitles` defaults to on (6.9) and relies on `sharingType = .none` to keep titles out of shares.
- The PRD's own risk table (12.1) rates "`sharingType = .none` not honoured by every capture path" as Medium. Recent ScreenCaptureKit full-display captures are reported not to honour it reliably.
- Meeting titles would then show on the desktop during a full-screen share.

Default `desktop.showTitles` to off, with start times shown instead (this resolves open question 6), and keep the Settings text honest.

## 5. Desktop element

Choice: a day ring with the next event, timers and focus is a good single element. It answers a real "between tasks" question, needs no network, is still between minutes and carries no branding. The window recipe is sound and has precedent in desktop-level overlay tools: desktop level + 1, click-through, `.stationary`, `.ignoresCycle`, non-activating, `canBecomeKey` false. The idle design is good: one coarse one-shot timer, occlusion-gated, and no EventKit fetches on a tick.

**F22 Blocker: the lens contrast math is wrong, so `LensContrastTests` cannot pass.**
- Recomputed (WCAG 2.x, sRGB compositing). Dark lens: 62% `canvas` over white = `#6A6F6E`. Light lens: 62% `panel` over black = `#9A9B9A`.

| On worst-case scrim | Light (`#9A9B9A`) | Dark (`#6A6F6E`) | PRD claim |
|---|---|---|---|
| `textPrimary` | 5.44 | **4.33** | "5.1" (dark) |
| `textSecondary` | 2.72 | 2.47 | not stated |
| `accent` (next-event arc) | **2.14** | **2.67** | needs 3:1 |
| ink 45% (event arcs) | **2.06** | **2.11** | needs 3:1 |
| ink 55% (elapsed arc) | **2.46** | **2.45** | needs 3:1 |

- The dark text fails 4.5:1, and every arc that carries meaning fails the PRD's own 3:1 (7.1).
- Raising the scrim helps text, but alpha-blended ink never passes. At 0.80, `textPrimary` is 9.02 / 8.32, `textSecondary` 4.52 / 4.75 and `accent` 3.55 / 5.14, but ink at 45% is still 2.39 / 3.05.

Required: scrim at 0.80 or more. Draw arcs in solid tokens (event = `textSecondary`, past = `lineStrong` as decoration only, next = `accent`, elapsed = `textPrimary`). Update 6.5, 3.2.1 and the test. Note the trade-off: the disc becomes less glassy, which feeds F2. Judge it in the `busy` render.

**F23 Major: positioning mode is underspecified and partly unworkable.**
- The command bar route (6.8) reads arrows and Return "from the command bar's own key handling". But the command bar closes after running a row, so nothing is left to read keys. "Closing Settings" is not an exit for that route.
- On the Settings route, arrows collide with the focused form controls.
- Snapping to anchors "within 12 pt" undoes 1 pt nudges.
- Dragging a never-key panel needs `acceptsFirstMouse` (or `performDrag(with:)`). The PRD doesn't say.

Required:
- Keep one route: Settings > Desktop. The command bar row opens that pane in positioning mode.
- Give the mode a dedicated focusable "position" control that owns the arrow keys.
- Snap only on drag release.
- Specify the drag mechanism.

**F24 Minor: "main display" is ambiguous.** `NSScreen.main` follows the key window, so the lens would jump between displays. Specify the menu-bar display (`NSScreen.screens.first` / `CGMainDisplayID()`).

**F25 Minor: Stage Manager and widgets.** The Stage Manager strip occupies the left edge, so a bottom-left default sits under it. Read `com.apple.WindowManager` `GloballyEnabled` (read-only) to choose bottom-right when Stage Manager is on, or decide this through open question 3. Add Stage Manager on and off to the P5 manual matrix.

**F26 Minor: idle cost assumes a static wallpaper.** Glass at desktop level is recomposited by WindowServer whenever the wallpaper changes, for example third-party live or video wallpapers. Note this in 12.1. Under Reduce Transparency the disc is opaque, so the cost goes away.

## 6. Feasibility

**F27 Major: the in-scope slice is too big for one pass.**
- P0 to P6 contains: a new render kit, a token system bridging two token families, about 29 kit components each with all-state renders in 3 variants, a frame host wired under every panel, five flagship re-layouts, the desktop element and gates.
- P1 says every surface re-renders "with no layout change". But the `Native*` tokens are semantic: system text styles (`NativeType`: `.title3`, `.body`, caption), `Color.accentColor` and `.quaternary` fills. Forwarding them to fixed Stillwater sizes changes metrics, so that criterion is neither achievable nor checkable.

Required:
- P2 builds only the components that P3 to P5 consume. Move `QSidebarNav`, `QGauge`, `QLevelBar` and the Telemetry instrument re-base to P7 and P8.
- Replace "no layout change" with "layout and key-map tests green, before and after renders reviewed".
- Add the F1 owner gate after P1.

**F28 Major: the parallel split invites conflicts.**
- P4 depends on P3, because `QPanelHost` changes `FloatingPanel.setContent`, which every panel uses. The three-engineer split (11) doesn't state that order.
- Every feature test target needs a `Package.swift` dependency on `QalmRenderKit`, so engineers would collide on one file.

Required:
- Add an explicit dependency graph: P0 → P1 → (P2, P3) → P4 and P5.
- Make P0 the one owner of all `Package.swift` edits.
- Assign file ownership per engineer.

**F29 Major: `RenderCatalogTests` has no mechanism.**
- It "fails if a [Full] surface has no entry" (10.2), but registrations live in separate feature test targets.
- Swift has no static registration, and test order across targets is not guaranteed.

Specify one of two mechanisms:
- (a) A post-run check, script or test, that compares the output directory against a `SurfaceID x required-states` manifest.
- (b) Each feature test target has its own completeness test for its own `SurfaceID`s.

**F30 Minor: the render plan is workable with CLT only.** It uses the technique already in use: offscreen `NSWindow` + `NSHostingView` + `cacheDisplay` in `Tests/QalmControlTests/ControlSnapshotRenders.swift:65-69` and `Tests/QalmScaleTests/TestSupport.swift:196`. It runs through `scripts/test.sh`. Three small fixes:
- `Variant.reduceMotion` does nothing in a still PNG; drop it or define it as "final state without transitions".
- The P0 baseline must port the `ImageRenderer` suites (`CommandBarSnapshotRenders.swift:34`, `HUDPreviewTests.swift:83`).
- Name all seven existing variables, `QALM_PREVIEW_DIR` included.

**F31 Minor: `DesktopFace` concurrency.** In Swift 6 the protocol should be `@MainActor public protocol DesktopFace`, rather than mixing a non-isolated `static id` and `nextRefresh` with a `@MainActor makeView`. Confirm that `ObservationToken` is public in `QalmCore`; it is used in `QalmScale` and `QalmTime`.

**F32 Minor: `GlassBackground.make` needs new parameters.** It takes no tint or scrim, but 3.5 (`frameTint`) and 6.4 (circular lens with `lensScrim`) need them. List this API change in P1 or P3.

## 7. Accessibility, contrast, localisation

**F33 Major: selection over the sheet is never tested.** 3.2.4 tests `selection` over opaque `panel`, but selected rows and chips sit on the translucent sheet. Composited over the worst-case sheet:
- Light `accent` text on `selection` is **4.17:1** (fails). Selected `QChip` uses accent text (4.9).
- Light `textSecondary` is 5.31.
- Dark `textSecondary` is 4.56, a thin margin.

Required: test `selection` over the worst-case sheet. Selected chip text becomes `textPrimary`, with the accent shown as the fill and edge.

**F34 Minor: the 3.2.4 dark column is slightly off.** Recomputed: 12.30 / 7.03 / **4.54** / 7.60 / 7.25 / 6.16 / 7.52, against the PRD's 12.35 / 7.06 / 4.57 / 7.63 / 7.28 / 6.19 / 7.56. The light column matches. Dark tertiary has a 0.04 margin. Correct the figures, or state them as minimums.

**F35 Minor: text on glass is untestable.** Vibrant `.primary`/`.secondary` text on the frame glass (3.2.3) cannot be contrast-tested offscreen. G4 implies it can. Say so, and rely on the Increase Contrast path plus the real-glass check in RELEASE-CHECK.

**F36 Minor: the string helper is not named.** 7.2 says new strings go "through the existing string helpers", but it names none and the inventory lists none. Name one, or create a single `QString` helper.

**F37 Minor: lens duration format.** Format "1 h 20" and "<1 min" with `Duration.formatted(.units(...))` or `DateComponentsFormatter`, using the user's locale. Do not concatenate strings.

## 8. Licences and attributions

Policy (13): ideas only, no code copied, and a courtesy list. This is correct. Excluding Aceternity (per-item licence), React Bits (Commons Clause) and 21st.dev (per-author) is sound.

**F38 Minor: the beautifului.dev entry is out of date.**
- 13.1 still says the licence is "as stated by the owner ... re-verify, since the earlier sources research could not fetch the site".
- It is now verified: MIT, Copyright (c) 2026 Shane Levine, https://www.beautifului.dev/license.
- I fetched the home page on 2026-12-02. Every component the PRD cites exists there: Loading State, Thinking, Approval Card, Tool Chips, Task Rows, Prompt Bar, Recommendation Card, Context Cards, Diff Table, Records Table, Filter Table, Sidebar Nav, Search, Flowchart, Insight Cards, Code Block, Fine-tune Card, Selection Actions and Agent Screen.
- Update the row with the verified holder, URL and date.

**F39 Minor: some acknowledgement rows lack holders.** Magic UI, shadcn/ui, cmdk and uiverse have no copyright holder or URL in 13.1. The sources research marked shadcn as "reported MIT" (unverified). Verify each and add holder plus URL, since About shows the list.

## 9. Testability of acceptance criteria

**F40 Major: the budget tests never run in CI.** B5 `GlassBudgetTests` "renders every catalogued surface", and `RenderCatalogTests` rely on the render suites. But those suites are skipped when `QALM_RENDER_DIR` is unset and on CI (10.1, 10.6). Make B5 an always-on test: lay out each surface in an offscreen `NSHostingView` and count `QGlass` instances through a preference key or counter, with no PNG written.

**F41 Major: manual checks are mixed into agent acceptance.** Several criteria can only be checked by a person on the reference Mac:
- P5: click-through to icons, absence from Mission Control and full-screen Spaces, pause when covered or locked.
- P6: idle `ps` within B1, real-glass legibility, owner sign-off.

The engineer agents cannot honestly mark these done in one pass. Split each phase's criteria into "automated (agent gate)" and "owner RELEASE-CHECK". Add a short script or checklist for the manual items.

**F42 Minor: several criteria are vague.**
- "Layout matches the wireframe" (P4), and "no layout change" (P1; see F27).
- `CommandBarAppearTests` "before the animation transaction is committed" is not observable. Assert instead that the field is first responder when `show()` returns.
- B9 "median under 4 ms ... generous 3x ceiling" is ambiguous. Give one number, and say where it runs if render suites skip on CI.
- `KitSurfaceTests` relies on a JSON manifest, but Swift cannot reflect initialiser labels. Make it a compile-time usage file that constructs every public component with its labels, with the JSON kept as documentation.

---

## Required revisions, in priority order

1. **Add an owner direction gate (F1, F2, F4).** Add a 1.1 paragraph on the #20 history. After P1, render 2 or 3 directions on the command bar and one rich surface, and have the owner choose (including the default accent) before P2 starts.
2. **Fix the lens contrast (F22).** Scrim at 0.80 or more; arcs in solid tokens; correct 6.5 and the `LensContrastTests` spec; review the `busy` render.
3. **Raise the visual impact in scope (F2).** Swap P4e Autopilot for the Telemetry overview or the Plan & time dial. Give the frame a real glass header band. List the before-and-after pairs the owner will judge.
4. **Cut the slice to one pass (F27, F16).** P2 builds only components used in P3 to P5. Drop "no layout change" from P1.
5. **Sequence the work and assign files (F28).** P0 → P1 → (P2, P3) → P4 and P5; one owner for all `Package.swift` edits; file ownership per engineer.
6. **Define allowed glass layering (F5).** Frame plus one control container directly on it is depth 1; glass over sheet content is forbidden. Make B5 test exactly that.
7. **Close the footprint test holes (F18, F8).** Forbid indeterminate `ProgressView()` and `isActive:` indefinite symbol effects, with a shrinking allow-list. Allow-list the existing `.everyMinute` and Diagnostics timelines.
8. **Resolve the lens lifecycle and fallback (F6, F14).** The host owns a default face that uses qalm's own data (day progress, focus total, next timer); `DayLensFace` overrides it when Time runs. One rule for "Time off".
9. **Default event titles off (F21).**
10. **Specify positioning as one route through Settings (F23, F24).** Dedicated arrow-key control, snap only on release, `acceptsFirstMouse`, and the menu-bar display meaning "main".
11. **Test selection over the worst-case sheet (F33, F34).** Selected chip text becomes `textPrimary`; correct the dark contrast column.
12. **Make the always-on tests real (F40, F29, F42).** Run the glass budget without the render directory. Define how the render catalogue is checked for completeness. Replace vague criteria with checkable ones.
13. **Separate agent gates from owner checks (F41)** in every phase table.
14. **Fix the smaller items (F3, F7, F9, F10, F12, F13, F19, F20, F25, F31, F32, F36 to F39).** Exempt acronyms from lowercasing; settle the phase tags; size M by formula; inject the simulated glass from the render kit; fix the calendar-selection wording; add isolation self-tests and the IslandPanels allowance; correct the `.fullScreenNone` rationale; handle Stage Manager in placement; make `DesktopFace` `@MainActor`; add `GlassBackground` tint parameters; name the string helper; update the licence rows with verified holders and dates.

---

## Re-check of revision 2

Scope: commit `335cf21` ("Lumen, three themes"), Appendix A, and the sections it touches. This was a focused re-check, not a second full audit. I recomputed every contrast figure with the same WCAG 2.x sRGB-compositing script.

**Verdict on revision 2:** both Blockers are resolved. Of the 13 Majors, 12 are resolved and 1 (F27) is mostly resolved. The revision introduces **2 new Majors** (N1, N2) and 5 Minors. Fix N1 and N2 (each is a few lines) and the PRD is ready for the implementation pass.

### Blockers

**F1 Owner fit: resolved in substance.**
- The BRAND.md look is gone. Lumen is a new direction: smoked full-panel glass with clear control bands, a graphite and violet palette, SF Pro (not Rounded), Expanded labels, sentence case, and a static accent glow.
- 1.1 now states the PR #20 history honestly.
- Three themes (`ion`, `sage`, `system`) are rendered for every review pair, so the owner picks the default at P6.
- I accept the rebuttal (no gate before P2) as the manager's call. It only costs anything if the owner rejects the *structure*, not just the palette.

Residual risk (Minor, R1): the light appearance body is `base` at 86% (`#F3F4F8`), which is still close to today's near-white slab. The new identity mainly shows in dark. Cheap mitigation that does not block anything: send the owner the P1 renders plus the P2a kit sheets in all three themes as soon as they exist, so a structural objection arrives before P4 rather than at P6.

**F22 Lens contrast: resolved.** I recomputed 6.5 independently. Lens scrim, worst case:

| Theme | Scrim | `textPrimary` | `textSecondary` | `accent` | `line` |
|---|---|---|---|---|---|
| `ion` dark | `#32343A` | 11.43 | 7.61 | 5.58 | 3.91 |
| `ion` light | `#D1D2D5` | 12.56 | 7.38 | 4.95 | 3.27 |
| `sage` dark / light | | 11.06 / 12.37 | 7.47 / 7.21 | 6.27 / 5.38 | 3.82 / 3.30 |
| `system` dark / light | | 11.25 / 12.49 | 7.36 / 7.48 | (uses `textPrimary`) | 3.67 / 3.45 |

- These match the PRD within 0.04.
- Every arc is now a solid token (no alpha-blended ink), and every value clears its "needs" column.
- The 3.2.4 body, plate and selection table also checks out. `ion` dark plate rounds to `#24252C` rather than `#23252B`; that is immaterial.
- Lowest allowed text ratio is 4.57 (`system` dark tertiary on body), matching the PRD's 4.56 claim within rounding.

### Majors: spot-check of resolutions

| Finding | Status | Note |
|---|---|---|
| F2 visual delta | Resolved | Telemetry overview is in scope (P4c), the command bar geometry changes, and 12 before-and-after pairs are listed (10.4) |
| F5 glass depth | Resolved on paper | Depth rule and budget are defined (3.5), popovers are opaque, and B5 reads a `QGlassCensus` preference. See N4 and N5 |
| F6 lens lifecycle | Resolved | The shell owns the host, `DayFace` lives in Core, and Time only adds or removes its own face |
| F14 fallback face | Resolved | Battery and "time left today" rows; no bare clock during the day |
| F18 endless animation | Resolved | B3 patterns cover `isActive:` effects and indeterminate `ProgressView`; the allow-list names the files |
| F21 titles | Resolved | Off by default, with honest Settings text |
| F23 positioning | Resolved | Settings only; a position pad owns the arrows; `acceptsFirstMouse` plus `performDrag(with:)` drags a never-key panel; snap only on release |
| F27 scope | Mostly resolved | Autopilot is out, so one large surface is gone. But adding the Telemetry overview means P2 still builds almost every component (only `QTable` is deferred). Still large for one pass; the cut order remains the safety valve |
| F28 sequencing | Resolved, but see N1 | |
| F29 catalogue completeness | Resolved | Per-target tests plus a post-run manifest check |
| F33 selection contrast | Resolved | Verified: selection over worst-case plate, `ion` text is at least 5.02 dark and 5.21 light; selected chips use `textPrimary` |
| F40 CI coverage | Resolved | The census needs no PNG or render directory |
| F41 owner checks | Resolved | Every phase splits "agent gate" from "owner check" |

No other rejections in Appendix A. F39 is partly accepted: shadcn/ui and cmdk get a P6 verify-or-drop gate, which is adequate.

### New findings introduced by revision 2

**N1 Major: P3 runs alongside P2a but depends on it, and two engineers own one directory in the same phase.**
- 11.2 runs P2a (engineer A) and P3 (engineer C) in parallel.
- P3 wires `QPanelHost` into `FloatingPanel` so that every panel gets the frame, bands and body. Those parts are `QPanelFrame` and `QGlass`, which A builds in P2a in `Kit/Containers`.
- C also owns `Kit/Containers/QPanelHost.swift` in that same phase. That breaks 11.3's own rule ("no directory has two owners in the same phase") and hides a dependency.

Fix, either:
- move `QGlass`, `QPanelFrame` and the `QGlassCensus` preference into P1, or into a small "P2a-1" that merges before P3 starts; or
- put `QPanelHost` in its own directory, and make P3 wait for P2a's containers PR.

**N2 Major: the `system` theme's accent graphics fall below 3:1, and nothing tests them.**
- 3.2.2 says `system` draws accent lines and glyphs with `accentFill`, which is `controlAccentColor`.
- That colour carries the beam (the only progress indicator), running-ring arcs, sparkline live data and the selection edge.
- With default system blue `#0A84FF`, worst case: **2.93:1 on dark body** and **2.42:1 on light body** (3.06 on light plate). Other user accents are worse; yellow on light, for example.
- `ThemeContrastTests` only checks `line`, state glyphs and `onAccent` for graphics, so this ships untested. `system` is one of the three candidate defaults.

Fix: in `system`, derive a per-appearance graphics accent from `controlAccentColor` by shifting its lightness until it reaches 3:1 against worst-case body and plate (or fall back to `textPrimary`). Add "accent graphics at least 3:1 on body and plate" to `ThemeContrastTests` for every theme, testing `system` against a sample of the macOS accents.

**N3 Minor: the selection edge is too faint in light appearance.** The edge is `accent` at 55% over `plate`: about 2.55:1 for `ion`, `sage` and `system`. In dark it is about 3.1 to 3.4. The selected state is a non-text indicator, so a solid 1 pt `accent` edge is better (`ion` light: 6.27). The tint alone is too weak to carry the state.

**N4 Minor: the census can be bypassed.**
- `GlassBudgetTests` only sees glass created through `QGlass`. A direct `.glassEffect(` or `.buttonStyle(.glass)` call skips it.
- Add a source-scan rule: these are allowed only in the `QGlass` file.
- The frame glass is AppKit (`GlassBackground`), so `QPanelHost` must register depth 0 in the census explicitly.

**N5 Minor: depth-1 glass over AppKit glass is unproven on device.** The depth rule matches what the APIs allow: SwiftUI glass controls in a `GlassEffectContainer`, inside an `NSHostingView`, inside an `NSGlassEffectView`'s `contentView`. But how glass sampling glass looks (muddy, double-tinted) cannot be judged from simulated renders. Add it to the P3 owner check. Name the fallback now: bands with an opaque `base` underlay beneath the control container.

**N6 Minor: engineer C is the critical path.** C owns P0, P3, P4d, P4f, P5 and P6, which is most of the serial path. A and B wait on C at both P0 and P3. Move P4f (quick controls, `Sources/QalmControl`) to A or B.

**R1 Minor:** the residual owner-fit note under F1 above.

### Required before implementation

1. Fix N1: either container parts in P1, or P3 waits for the containers PR, with one owner per directory.
2. Fix N2: a derived graphics accent for `system`, plus a test for accent graphics at 3:1 in every theme.
3. Optional and cheap: N3 to N6, and the R1 early peek for the owner.
