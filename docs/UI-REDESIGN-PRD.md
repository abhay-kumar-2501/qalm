# qalm UI/UX redesign: product requirements

Status: revision 4. Revision 2 answered the design audit (`docs/UI-REDESIGN-AUDIT.md`); revision 3 added the owner's product bar and re-check items N1 to N6; revision 4 aligns with the independent product audit (`qalm-product-audit.md`, in the scratch workspace root): a default product of five visible tools, its glossary, onboarding and settings structure. **The owner has since decided** (2.8 is now the resolved table): the instruments suite stays but hides and restores in one step; a request to do something simply runs in the background; AI uses the user's own key, asked for at first use; the target is macOS 26 and later; the audit's other cuts stand. This branch owns product-audit roadmap items 4, 6, 7, 8, 14, 22 and 24, and deleting the v2 notice (11.7). Responses in Appendix A. For implementation on branch `claude/feat-ui-redesign`. Date: 2026-12-02.

Scope: every user-facing surface of the qalm macOS menu bar app, one unified design system ("Lumen", token schema v1) that replaces both systems in the code today (`HUDTheme` and the `Native*` tokens), three built-in themes for the owner to choose between, a shared component kit, a new opt-in desktop element, and a shared render kit that produces PNGs of every surface.

How to read this with the other docs:

- `docs/BRAND.md` still owns the name, voice, wordmark, logo and app icon (sections 1 to 8, 11, 12). This PRD supersedes BRAND.md sections 9 and 10 and `docs/V2-SPEC.md` section 5 on look. Behaviour, shortcuts, budgets and coexistence rules in `docs/MVP-SPEC.md` and `docs/V2-SPEC.md` are unchanged.
- `docs/PRD.md` and `docs/specs/00-architecture.md` describe an unrelated operating system and are ignored.
- Another session owns `Sources/QalmAutopilot*` and `Tests/QalmAutopilot*`. This branch plans no edits there (sections 5.14, 5.15, 11).
- Section numbers are stable; implementation PRs cite them (for example "UI-PRD 4.9").

Contents: 1 Goals, non-goals, principles. 2 Users and jobs. 3 Visual language. 4 Component kit. 5 Surface specs. 6 Desktop element. 7 Accessibility and localisation. 8 Performance budgets. 9 Coexistence compliance. 10 Render kit. 11 Implementation plan. 12 Risks and open questions. 13 Acknowledgements and licences. Appendix A Audit response.

---

## 1. Goals, non-goals, principles

### 1.1 The problem, and the history

The app has had two looks, and the owner is happy with neither.

- **Look 1, "calm pond" (BRAND.md sections 9 and 10, `HUDTheme`):** sage-teal accent, green-grey neutrals, SF Pro Rounded, lowercase labels, ripples and breathing. It was soft and quiet, and it lowercased acronyms and looked foreign next to macOS.
- **PR #20 (commit `9575cff`, "native macOS 26 look")** deliberately removed look 1 from every surface except the Island: system fonts, semantic colours, the user's accent, stock controls, one sheet of Liquid Glass per panel. Its aim was to look native.
- **Look 2, today:** native but anonymous. Looking at `docs/screenshots/`: flat grey boxes on a grey or near-white slab, default blue, stock segmented controls and sliders, numbers and labels at one size, glass used only as a backdrop. The Island, readout tints, parts of Telemetry, Autopilot and Automations still draw look 1, so the app also disagrees with itself.

The owner dislikes look 2, and nothing shows the owner liked look 1. So this redesign does neither again. **Why this time is different:** it keeps what #20 got right (native controls, system fonts, real Liquid Glass, standard keys) and adds what neither look had: a structure for glass (clear glass carries controls, smoked glass carries content), real depth, a confident accent used as light, and typeset numerals. And because taste cannot be settled on paper, the theme seam ships three built-in themes and the render kit renders the review set in all three, so the owner chooses the default at review time (section 3.2.5, 10.4) instead of the build stopping for a decision.

### 1.2 Goals

| # | Goal | Measured by |
|---|---|---|
| G1 | One design system. Every surface draws only from Lumen tokens and kit components | No `HUDColor`/`HUDFont`/`NativeMetrics`/`NativeType` use outside the bridge files and a shrinking allow-list (test, 8.3) |
| G2 | A distinctive look that is plainly native macOS 26 and plainly not today's | Owner review of the before-and-after pairs in 10.4, in three themes |
| G3 | Every element serves an everyday job | Each surface section states its job; anything without one is listed under "cut" |
| G4 | Legible on any wallpaper, in dark and light, with every accessibility setting | Token contrast tests for everything drawn on token surfaces (3.2.4); text on clear glass uses system vibrancy and is checked on device (7.1) |
| G5 | No footprint regression; idle cost stays near zero | Section 8 budgets, each with a test that runs in CI |
| G6 | Future-proof seams | Versioned theme schema with three themes, kit API usage file, desktop face protocol |
| G7 | qalm is visible on the desktop itself, without branding | Section 6, opt-in, tested click-through and idle cost |
| G8 | Reviewers can see every surface without running the app | One command renders all in-scope surfaces to PNG (section 10) |

### 1.3 Non-goals

- No change to behaviour contracts: hotkey ids and defaults, verb ids, metric and activity ids, existing `settings.json` keys, `FeatureModule`/`CommandProvider`/`AppContext` shapes, key maps, isolation rules. New settings keys are additive only.
- **Target OS: macOS 26 and later** (owner decision). There are no non-glass fallback designs; Reduce Transparency and Increase Contrast are the only opaque paths. Raising `Package.swift`'s platform to `.macOS(.v26)` is a one-line change made by engineer C in P0; existing `#available(macOS 26.0, *)` guards stay harmless and are removed in P10.
- No new features except the desktop element, the Appearance settings, and what the first minute needs (starters in the empty bar, the "Ask Claude" capsule and its ranking rule, a three-step first run, fresh-install defaults). No new data collection, no network use.
- No new dependencies, fonts, images, audio or resource bundles. All UI stays code; icons stay SF Symbols plus glyphs drawn in code.
- No sound. No Xcode-only technology (no WidgetKit, app extensions, asset catalogs, Icon Composer).
- No redesign of the wordmark, logo or app icon. No edits to Autopilot targets, except one coordinated change to `Sources/QalmAutopilotUI/AutopilotCommandProvider.swift` for the request contract (5.5), made by or with the agreement of the Autopilot session.
- No pixel-golden test suite (glass cannot be captured offscreen; see 10.5).

### 1.4 Principles

In order of priority (principle 0 is the owner's product bar and outranks the rest; a design that fails it is cut, however good it looks):

0. **Simple, real, premier.** (a) *Simple and broad:* an everyday Mac user who is not technical understands it and wants it within the first minute; one obvious entry point; sensible defaults; advanced options out of sight until asked for; plain words. (b) *Real problems:* every surface answers a problem people already have, never one invented to show a feature. (c) *Premier:* capable, future-proof and with agentic AI that is ready for ordinary users, better than competing products. Section 1.5 turns this into tests.
1. **Coexist.** qalm adds to macOS and never competes with it: no focus stealing, no intercepted input, no blocked menu bar or desktop click, no system setting written by the UI layer (section 9).
2. **Useful before beautiful.** An element earns its place by doing a job a person has on an ordinary day.
3. **Still by default.** Nothing moves without a cause; every animation is one-shot, runs only while its surface is visible, and has a Reduce Motion form. Nothing repeats forever, including spinners.
4. **Clear glass carries controls, smoked glass carries content.** Liquid Glass is used boldly, across the whole panel, and contrast is still guaranteed by token math, not by hoping for a kind wallpaper.
5. **Numbers are typeset.** Big, tight, tabular numerals; a unit on every value; a clear size step between value, unit and label.
6. **One accent, used as light.** The accent marks what is selected and what is live. State colour appears only when a state is real, and never without a shape and a word.
7. **Follow the Mac.** System appearance, accessibility settings, standard controls and keys, sentence case, acronyms left alone.
8. **One part, one job, everywhere.** A row, chip, toast or progress line is the same kit component in every feature.

### 1.5 The first-minute test (acceptance for principle 0)

**Owner check (the real test), P6.** Hand the reference Mac, with a fresh qalm install, to someone who is not technical and say nothing. Pass if, within 60 seconds and without help, they (1) open qalm, (2) do one useful thing (open an app, find a file, or ask a question and get an answer), and (3) can say in a sentence what qalm is for. Repeat with two people. Any place they hesitate is logged and fixed before sign-off.

Target, from the product audit: median time from first launch to the first accepted paste, fix or answer under 60 seconds.

**Agent gates (automated proxies, always on):**

| Test | Asserts |
|---|---|
| `FirstRunTests.defaultsMatchTheTable` | A fresh settings store enables exactly the default-on set in 2.6 and nothing else |
| `FirstRunTests.onboardingIsThreeScreensWithNoPrompts` | First run has exactly 3 screens; none requests a permission, a key or a setting other than "Open at login"; each can be closed |
| `FirstRunTests.emptyBarShowsStarters` | With no usage history, the bar's empty state shows the starter rows in 2.5 |
| `FirstRunTests.visibleToolsAreReachableFromTheBar` | Each of the five visible tools (2.6) has a row under its plain name; nothing marked hidden in 2.6 appears in the bar on a fresh install |
| `PermissionCardTests.neverAtLaunchNeverTwo` | No permission is requested at launch; a first-use card (5.4) names one permission, one sentence and one button; two cards are never shown at once |
| `PlainLanguageTests.noJargonInStrings` | No string in `QStrings` contains a word on the banned list `Tests/QalmCoreTests/JargonList.txt` (initially: telemetry, readout, HUD, cockpit, probe, frecency, provider, daemon, payload, instrument, inspector, annunciator, quiet panel, tier, verb) |
| `PlainLanguageTests.namesMatchTheTable` | Every user-visible feature name equals the "Name in the UI" column of 2.7 |
| `SettingsDisclosureTests.fourPanesPlusAdvanced` | On a fresh install the Settings sidebar shows exactly General, Shortcut, Privacy & permissions, Tasks, and a collapsed Advanced group |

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

### 2.4 The default product: five visible tools

The product audit's verdict is that qalm fails "simple" today (7 onboarding steps, 15 settings panes, 21 shortcuts, about 88 settings keys) and that the default product should be five tools. This PRD adopts that as the target for a new user. The sentence: **"Press one key and tell your Mac what you need. qalm finds it, answers it, or does it in the background, and shows you what it did."**

| # | Visible tool (name in the UI) | Jobs | Surface | In this branch |
|---|---|---|---|---|
| 1 | The bar (no name; "Open qalm") | J1 find and launch, quick answers, J4 ask, J9 start a task, J6 and J7 as typed commands | 5.5 | Full |
| 2 | Clipboard | J3 | 5.8 | Full |
| 3 | Fix my text | J4 on selected text | 5.10 | Full |
| 4 | The notch status light | J5: task status, "needs you", timer, charging | 5.3 | Full |
| 5 | Background tasks | J9 | 5.14, 5.15 | Specified here; built by the session that owns `Sources/QalmAutopilot*` |

Everything else is either reached as a row in the bar, or hidden for new users (2.6). Nothing is deleted in this branch: hiding means fresh-install defaults and visibility only.

### 2.5 One entry point

**Decision: the bar.** One field with the placeholder **"Search, ask, or tell me what to do"**.

- **Ways in, all the same bar:** the shortcut (Control-Option-Space, unchanged default; first run offers "Change"); a click on the menu bar icon (5.1); an "Open qalm" chip on the idle notch panel (5.3).
- **What typing does:**
  - A name shows apps and files, as now.
  - A question shows an **Answer** row as the top hit. Return shows the answer in the bar's detail plate, with "Continue in chat" (5.5).
  - An instruction ("tidy the screenshots on my Desktop") is not a separate choice. The same top row carries it; Return hands it to the background-task engine, the bar says so in one short line and closes, the user keeps working, and progress shows at the notch (5.5, 5.3). qalm never takes focus to do it. There is no "Do this in the background" row and no mode to pick.
  - A command word runs the thing directly: "timer 20", "keep awake 1 hour", "mute", "dark mode", "copy text from screen".
- **Text selected in another app** (product audit item 14): if Accessibility is already granted, the bar reads the selection after it has appeared (existing `SelectionReader`, existing 150 ms budget, never delaying the field) and shows it as a context chip with the four Fix my text actions as the first rows. Without the permission nothing is read and nothing is asked.
- **One shortcut taught.** Clipboard keeps its own (Control-Option-V). Every other shortcut still exists and is listed under Settings > Shortcut, but none is taught, and for a new user only the window halves and maximise keys stay bound (D5).

**Starters** (product audit item 15). Until there is usage history, the empty bar shows starter rows, written as things to do, not feature names:

| Starter | Runs | Source |
|---|---|---|
| Paste something I copied earlier | Clipboard | This branch |
| Fix the grammar in a sentence | Fix my text, on sample text if nothing is selected | This branch |
| Set a timer for 20 minutes | Timer command; shown at the notch | This branch |
| Keep my Mac awake for an hour | Keep-awake command | This branch |
| Why is my Mac warm? | The Mac health answer in the bar (5.13) | This branch |
| Tidy the screenshots on my Desktop, and the other starter tasks | Runs in the background (5.5); anything that sends, buys or deletes still asks at the notch | Task suggestions come from the Autopilot provider when its session ships them; the bar shows whatever suggestions providers return, at most eight |

With a calendar connected, the empty bar's first line is "Next: 3 pm, Design review" (the whole value of the Schedule tab in one line).

### 2.6 What a new user sees (fresh installs only; existing users keep their settings; no key is renamed)

| Feature | New-user state | Decision |
|---|---|---|
| The bar: apps, files, calculator, units, dates, time zones, answers, requests that run in the background | On | D6, owner 2 |
| Clipboard | On, simplified default view (5.8) | D9 |
| Fix my text | On | |
| Notch status light | On: task status, "needs you", timer, charging. Volume, brightness and now playing off | D7 |
| Background tasks | On; started from the bar; a Claude key is asked for at first use | Owner 2, 3 |
| Copy text from screen | On, as a bar command | |
| Window halves and maximise keys | On; other window keys unbound; picker, saved layouts and switcher not shown | D5 |
| Timers, keep awake, sound output, mute, dark mode, lock, sleep | Typed commands in the bar; no panel shown | D3, D4 |
| Mac health answer | On, in the bar | Roadmap 22 |
| **Instruments** (Mac health dashboard, menu bar stats, extra sensors, scale) | **Hidden**, restored in one step ("Show instruments", 2.9) | Owner 1 |
| Day ring | Off; Advanced | 6.12 |
| Display dimming; stopwatch and focus sessions; emoji grid, quicklinks, scripts, live queries, snippets, colour picker; automation rules editor; shortcut cheat sheet | Off and not shown; still present in the build and switchable under Advanced | D3, D4, D8, D10, D11, D12 |
| The "what changed" notice | Deleted (`Sources/qalm/V2Notice.swift`); there are no v1 users | D12, roadmap 23 |
| Diagnostics | Debug builds only | |

All of these states live in one file, `Sources/qalm/FreshInstallDefaults.swift` (engineer C), applied once when no `settings.json` exists. Apart from the v2 notice, nothing is removed from the code.

**Progressive disclosure:** Settings is four panes plus Advanced (5.18); each pane shows at most six controls with the rest under "More options"; model choice, budgets, price tables, token and cost clocks, sampling rates and thresholds are Advanced only; the bar's footer advertises at most three actions.

### 2.7 Plain names (UI copy only; code names, targets, hotkey ids and settings keys do not change)

| Code or spec name | Say instead | Note |
|---|---|---|
| Command bar, launcher | No name: "Open qalm" | Placeholder "Search, ask, or tell me what to do" |
| Ask Claude row | "Answer" | "Continue in chat" opens the chat panel |
| Selection popover, selection actions | "Fix my text" | Actions: Fix grammar, Rewrite, Summarise, Explain |
| Autopilot | "Tasks" (in Settings and receipts); in the bar it has no name, the request just runs | Whether the word "Autopilot" appears anywhere is the one open naming question (D14) |
| Plan card | "Here is what I will do" | |
| Grant | "Always allow this" | |
| Autonomy level | "How often to ask me" | Three plain choices; the rest under Advanced |
| Hand-off | "Your turn" | Sign in, pay, solve the puzzle |
| Outward or destructive action | "Send", "Delete", "Buy": name the thing | |
| Dry run | "Show me first" | |
| Telemetry, instruments, readout, dashboard | "Mac health" | Menu bar readout: "Menu bar stats" |
| Inspector; Instruments / Table | "Details"; "Cards / List" | Only if the dashboard stays (D1) |
| The Island | Not named in first run; "at the notch" in sentences; "Notch" in Settings | |
| Control, quick controls | "Sound and display" | Only if the panel stays (D3) |
| Plan & time | "Timers" | |
| Capture, OCR | "Copy text from screen" | |
| "Accessibility permission needed..." | "Turn on pasting and window control" | |
| Desktop element, day lens | "Day ring" | |
| Themes `ion`, `sage`, `system` | Violet, Sage, Match macOS | |
| SoC temperature; memory pressure | Chip temperature; Memory in use | Original terms stay in Details |
| API key | "Claude key", with one sentence on where to get one | Asked for by one card when a feature first needs it (5.4); never in first run |
| Telemetry + readout + sensors + scale, as a group | "Instruments" | "Hide instruments", "Show instruments" (2.9) |
| Verbs, tiers, taint, rule of two, quarantined reader, tokens | Never shown (token counts under "More" at most) | |

**Rules for all copy:** say what happens, not how; one sentence per card; no feature names in the first run; every error ends with what the user can do next. Sections 4 to 6 keep code names for precision; read wireframe labels through this table.

### 2.8 Decisions (resolved by the owner, 2026-12-02)

Owner decisions 1 to 4 were given directly; "the audit's other cuts stand" resolves the rest. Fresh installs only, unless noted.

| # | Question | Resolution | What this branch does |
|---|---|---|---|
| D1 | Instruments suite (Mac health dashboard, menu bar stats, extra sensors) | **Stays.** One step to hide, one step to restore, state and data preserved (owner 1). Hidden by default for a new user | 2.9; `instruments.hidden`; P4c overview restyle back in scope; Mac health answer in the bar (P4h) |
| D2 | Scale | Part of Instruments: hidden and restored with them; off until switched on | 2.9 |
| D3 | Sound and display panel; display dimming | Audit stands: actions are bar rows; the panel is not shown; dimming off | Bar rows restyled and simplified (P4a, P4i); panel re-layout **H2 stays held and is not built** unless the owner reverses this |
| D4 | Timers panel, stopwatch, focus sessions, schedule tab | Audit stands: "timer 20" and the notch; "Next:" line in the empty bar; panel not shown | P4i; panel keeps the shared skin only |
| D5 | Window keys | Audit stands: halves and maximise bound; other keys unbound; picker, layouts and switcher not shown | Fresh-install bindings in `FreshInstallDefaults.swift`; ghost restyled; no picker or switcher re-layout |
| D6 | Chat merged into the bar | Audit stands: the answer appears in the bar; chat is "Continue in chat" | Answer plate (P4a, P4b); chat panel restyled as the continuation, last part of P4b; its own shortcut unbound for new users |
| D7 | Notch defaults | Audit stands: task status, needs you, timer, charging on; volume, brightness, now playing off | `island.kind.*` fresh-install defaults; design covers all kinds |
| D8 | Emoji grid, quicklinks, scripts and script panels, live queries, snippets | Audit stands: off and not shown | Defaults only; no dedicated design work |
| D9 | Clipboard default view | Audit stands: operators, edit and zoom modes, single-key shortcuts leave the default view (still working, under "More") | P4e |
| D10 | Colour picker | Audit stands: not shown | Default only |
| D11 | Automation rules editor | Audit stands: off, Advanced only | Default only |
| D12 | Cheat sheet; "what changed" notice | Cheat sheet under Advanced; notice **deleted** | `V2Notice.swift` and its trigger removed in P3 (the one code deletion in this branch) |
| D13 | Menu bar icon click | Audit stands: a click opens the bar; secondary click opens the menu | 5.1, P3 |
| D15 | AI access | **API key for now** (owner 3): one clear "add your key" step when a feature first needs it; no account, no keyless tier | First-use key card (5.4); not in first run |
| D16 | Target OS | **macOS 26 and later** (owner 4); no fallback designs | 1.3, 3.5; one-line `Package.swift` change in P0 |
| D17 | "Do this in the background" row | **No separate row or choice** (owner 2): a request runs in the background, the bar acknowledges and closes, progress at the notch | 5.5 acknowledgement, 5.3 progress, the `QalmCore` contract |

Still open, not blocking: **D14**, whether the word "Autopilot" appears to users at all. This branch's strings say "Tasks" behind one `QStrings` constant.

### 2.9 Hiding and restoring Instruments (owner decision 1)

"Instruments" is the group name for four existing features: the Mac health dashboard (`telemetry`), menu bar stats (the readout), extra sensors (`sensors`) and the scale (`scale`).

- **One key.** `instruments.hidden` (Bool, new, additive). When absent: `false` for an existing install, `true` for a fresh one (set by `FreshInstallDefaults.swift`). Why hidden by default: the product audit found this the largest module with the smallest audience, and a new user who meets 13 pages of readings in the first minute fails the simplicity bar; one typed phrase brings it all back, so nothing is lost by starting quiet.
- **What hiding does.** The shell stops the four features through the existing `FeatureRunner` (so they cost nothing), removes the menu bar stats item, hides their Settings panes and their rows in the bar. It changes no other key: each feature's own `feature.<id>.enabled`, pinned stats, window frames, sensor history, scale calibration and thresholds are untouched on disk.
- **What restoring does.** Sets the key to false and restarts exactly the features whose own switches were on, with their windows, pins and history as they were. Nothing is re-asked.
- **Hide, one step, from three places:** the bar ("Hide instruments"); the "More" menu in the Mac health window's header band, the scale panel's header and the menu bar stats menu; Settings > Advanced > Instruments. After hiding, a notice says "Instruments hidden. Type "Show instruments" to bring them back." with Undo.
- **Restore, one step, from two places:** the bar ("Show instruments"; also offered as the row when someone types "Mac health", "telemetry", "sensors", "scale" or "stats" while hidden) and Settings > Advanced, where a single "Show instruments" switch is the first row. Restoring opens the Mac health overview once, so the user sees that it worked.
- **Not affected by hiding:** the Mac health answer in the bar (5.13), which reads only documented readings on demand, and the notch's charging and timer activities.
- **Tests:** `InstrumentsVisibilityTests`: `hideStopsAllFourAndWritesOneKey`, `restoreBringsBackExactlyWhatWasOn`, `dataSurvivesHideAndRestore` (pins, frame, history file, calibration unchanged byte for byte), `freshInstallIsHiddenExistingInstallIsNot`, `showRowAppearsForInstrumentWordsWhileHidden`.

---

## 3. Visual language: Lumen v1

One system, one set of tokens, one theme value. It replaces `HUDTheme` (`Sources/QalmCore/UI/HUD/`) and the `Native*` tokens (`Sources/QalmCore/UI/Native/`).

### 3.1 Identity in one paragraph

**A slab of smoked glass, lit from within.** Every panel is one piece of Liquid Glass. Its top and bottom bands are clear glass and carry the controls (search field, tabs, prompt bar, key hints) as glass capsules that merge and morph. Between the bands the same glass is smoked: a tinted scrim that lets the wallpaper's colour through but fixes the contrast. Content sits on it in plates of denser glass with a lit top edge. One vivid accent behaves like light: it fills the selection, draws live data, and runs along an edge as a thin glowing beam when something is working. Numbers are large, tight and tabular, with small wide-set units. The design is authored dark first; in light appearance the smoke becomes frost and every rule still holds.

The six signatures, each with a job:

| Signature | What it is | Job |
|---|---|---|
| Smoked slab | Whole-panel glass with a body scrim at 80% (dark) or 86% (light) (3.5) | Bold glass and wallpaper colour without wallpaper-dependent contrast |
| Clear control bands | Header and footer bands of untinted glass carrying glass capsules (3.5) | Controls read as a separate, touchable layer |
| Dense plates | Cards that are denser glass with a 1 pt lit top edge (3.6) | Real depth without drop shadows or grey boxes |
| Live light | Accent beam, accent fills and a soft static glow on things that are running (3.7.3, 4.27) | Shows what is selected and what is live; one progress idiom, no spinners |
| Typeset numerals | 20 to 52 pt tabular numerals, tight tracking, expanded-width unit (3.3) | Values readable at a glance (J5, J8) |
| Shape-coded state | Circle, triangle, octagon glyphs with a word (4.19) | State without relying on colour |

Deliberately rejected: gradient text, animated mesh or aurora backgrounds, infinite shimmer, pulsing dots, animated borders, dock-style magnification, cursor-following glows, glass stacked over content, spinners, breathing loops, lowercase-everything, Rounded type.

### 3.2 Colour

#### 3.2.1 Token roles

Every theme supplies these roles for dark and light. Text and state tokens are opaque colours; surface tokens are a colour plus an opacity.

| Role | Meaning |
|---|---|
| `base` | The theme's neutral: the scrim colour of the smoked body, and the opaque panel colour under Reduce Transparency |
| `plateSolid` | Opaque card colour: popovers, chips, keycaps, exported images, normal windows' cards |
| `well` | Opaque recessed bed: charts, code, text fields |
| `line` | Meaning-carrying lines: gauge tracks, card edges under Increase Contrast, chart axes (3:1 or better) |
| `hairline` | Decorative dividers: white 10% (dark), black 10% (light) |
| `textPrimary`, `textSecondary`, `textTertiary` | Values and titles; labels and units; captions and hints |
| `accent` | Accent for text, lines, glyphs and live data on token surfaces |
| `accentFill`, `onAccent` | Accent for filled controls and the selection tint; the text colour on a full `accentFill` |
| `series2`, `series3` | Second (dashed) and third data series; graphics only |
| `normal`, `caution`, `warning` | State colours for glyphs, state words and threshold marks |

Derived tokens (computed, never authored):

| Token | Definition | Use |
|---|---|---|
| `body` | `base` at 80% (dark), 86% (light) | The smoked scrim between the bands |
| `plate` | Dark: a further `base` at 50% over `body` (denser, darker). Light: white at 55% over `body` | Cards on the body |
| `accentGraphic` | The accent for lines and glyphs: the beam, running-ring arcs, sparklines, the selection edge, the lens's next arc. `ion` and `sage`: equal to `accent`. `system`: `controlAccentColor` shifted in lightness (OKLCH, hue and chroma kept) until it reaches 3:1 against worst-case `body` and `plate` for that appearance; if 3:1 cannot be reached, `textPrimary` | Accent graphics |
| `selection` | `plate` plus `accentFill` at 30% (dark) or 14% (light), with a solid 1 pt `accentGraphic` edge | Selected row, tile, chip; the user's chat bubble |
| `hover` | `textPrimary` at 6% | Hovered row or control |
| `lensScrim` | `base` at 84% (dark), 86% (light) | Desktop element disc (6.5) |
| `stateWash(s)` | State colour at 14% over `plate` | Background of a caution or warning status line |
| `glow` | Shadow of `accent` at 50%, radius 6, no offset; dark appearance only; off under Reduce Transparency and Increase Contrast | Live light (3.7.3) |

Dark plates get darker, not lighter, on purpose: a lighter overlay would lose contrast over a bright wallpaper. Depth comes from density and the lit edge.

#### 3.2.2 The three built-in themes

All three share structure, type, shape and motion; only palettes differ. The owner picks the default at review (3.2.5).

**`ion` (proposed default): cool graphite with electric violet.**

| Role | Dark | Light |
|---|---|---|
| `base` | `#0B0D14` | `#F3F4F8` |
| `plateSolid` | `#171A22` | `#FFFFFF` |
| `well` | `#06070B` | `#E6E8EE` |
| `line` | `#8A90A3` | `#6A7080` |
| `textPrimary` / `Secondary` / `Tertiary` | `#F4F5FA` / `#C6CAD8` / `#A7ACBD` | `#0E1018` / `#363B4A` / `#4E5464` |
| `accent` | `#ABA3FF` | `#4A3AD0` |
| `accentFill` / `onAccent` | `#6A55F5` / `#FFFFFF` (4.96:1) | `#5B47E8` / `#FFFFFF` (5.98:1) |
| `series2` / `series3` | `#5CC8E8` / `#C2B8A3` | `#0E6C8A` / `#6B6557` |
| `normal` / `caution` / `warning` | `#62D68C` / `#F2B84B` / `#FF8F85` | `#165E36` / `#744E00` / `#A8231C` |

**`sage`: the calm alternative.** Green-tinted graphite with the brand's pond teal; it matches the logo and app icon. `base` `#0B1210` / `#F2F6F4`; `plateSolid` `#161F1C` / `#FFFFFF`; `well` `#060A09` / `#E5EBE8`; `line` `#86958F` / `#66736F`; text `#F2F7F5`, `#C3CFCB`, `#A3B2AD` / `#0D1513`, `#34403D`, `#4B5753`; `accent` `#8CC7BA` / `#22594F`; `accentFill` `#2C6E63` both, `onAccent` white (5.97:1); series and states as `ion`.

**`system`: the native alternative.** Neutral greys and the user's macOS accent. `base` `#0E0E10` / `#F4F4F6`; `plateSolid` `#1A1A1D` / `#FFFFFF`; `well` `#070708` / `#E8E8EC`; `line` `#8C8C94` / `#6C6C74`; text `#F5F5F7`, `#C8C8CE`, `#A9A9B1` / `#111113`, `#3A3A40`, `#515157`; `accentFill` = `NSColor.controlAccentColor`; `onAccent` = black or white, whichever contrasts more (for system blue `#0A84FF`: black 5.76:1, white 3.65:1, so black); `accent` for text falls back to `textPrimary` with an underline for links, because an arbitrary user accent cannot be guaranteed 4.5:1; accent lines and glyphs use the derived `accentGraphic` (3.2.1), because the raw system blue is only 2.93:1 on the dark body and 2.42:1 on the light body. Series and states as `ion`.

Settings (additive keys, Settings > General > Appearance): `appearance.theme` = `ion` | `sage` | `system`; `appearance.mode` = `system` (default) | `dark` | `light`, applied by setting each qalm window's `appearance` (no system setting is written). `AppearanceSettingsMigration` is untouched.

#### 3.2.3 Rules

- One accent per theme. `series2` and `series3` are for charts only.
- State colour appears only on a state glyph, a state word, a threshold mark or a status line's wash. State is never colour alone: always the shape glyph (4.19) and a word.
- **Token text colours are for token surfaces:** `body`, `plate`, `plateSolid`, `well`, `selection`. Their contrast is guaranteed by the math in 3.2.4.
- **On clear glass (the bands)** text and glyphs use the system vibrant styles (`.primary`, `.secondary`), 11 pt medium or heavier, never `.tertiary`, never long text. Their contrast cannot be computed or rendered offscreen; it is the system's job, checked on device (7.1), and under Increase Contrast or Reduce Transparency the bands become opaque `base` and token rules apply.
- **Chips, keycaps and buttons always carry their own fill** (`plateSolid`, `well`, `accentFill`, or glass for glass controls), so their text follows token rules wherever they sit, including on a band.
- On `selection`: text is `textPrimary` or `textSecondary` only (tertiary is promoted to secondary; state words use `textPrimary`; a selected chip's text is `textPrimary`, with the accent in the fill and edge).
- Gradients: only the fill under a chart line (accent 16% to 0%), the Island's existing edge fade, and the render kit's sample wallpapers.
- Privacy indicators keep macOS meanings: microphone `caution`, camera `normal`.
- The Island always uses the dark token set on pure black (`#000000`).

#### 3.2.4 Contrast guarantees (unit-tested)

Method (WCAG 2.x, sRGB compositing). The worst case for a translucent surface ignores the glass entirely and assumes the harshest backdrop: pure white behind dark surfaces, pure black behind light ones. `body` = `base` x opacity + backdrop x (1 - opacity), then `plate` and `selection` are composited on top. Example, `ion` dark: `body` = 0.80 x `#0B0D14` + 0.20 x white = `#3C3D43`; `plate` = 0.5 x `#0B0D14` + 0.5 x `#3C3D43` = `#23252B`; `selection` = 0.30 x `#6A55F5` + 0.70 x `#23252B` = `#393468`.

Worst-case ratios, `ion`:

| Token on | body dark `#3C3D43` | plate dark `#23252B` | selection dark `#393468` | body light `#D1D2D5` | plate light `#EAEBEC` | selection light `#D6D4EC` |
|---|---|---|---|---|---|---|
| `textPrimary` | 9.90 | 14.02 | 10.40 | 12.55 | 15.89 | 13.08 |
| `textSecondary` | 6.59 | 9.33 | 6.93 | 7.38 | 9.34 | 7.69 |
| `textTertiary` | 4.76 | 6.75 | not used | 5.00 | 6.33 | not used |
| `accent` | 4.83 | 6.84 | 5.08 | 4.94 | 6.26 | 5.15 |
| `normal` / `caution` / `warning` | 5.91 / 6.02 / 4.89 | 8.37 / 8.53 / 6.92 | glyph only | 5.16 / 4.90 / 4.75 | 6.53 / 6.20 / 6.01 | glyph only |
| `line` (graphics, 3:1) | 3.39 | 4.80 | 3.56 | 3.27 | 4.14 | 3.41 |

Lowest text ratio across all three themes on `body`, `plate` and `selection` (allowed tokens only): 4.56 (`system` dark tertiary on body). `sage`: tertiary 4.69 dark, 5.02 light; accent 5.42 dark, 5.36 light. The body opacities (80% dark, 86% light) are floors for these palettes; lowering either fails the test.

`ThemeContrastTests` recomputes the whole matrix for every built-in theme (and any theme that decodes later): text at least 4.5:1 on every surface it is allowed on, `line`, state glyphs and `accentGraphic` at least 3:1 on `body`, `plate` and `selection`, `onAccent` on `accentFill` at least 4.5:1. For `system` the test runs the derivation against the eight standard macOS accent colours plus graphite, in both appearances.

#### 3.2.5 Choosing the default theme

The review set (10.4) is rendered in `ion`, `sage` and `system`, dark and light. The owner picks the default at the P6 review; changing it is a one-line change to `ThemeRegistry.defaultID` and never blocks the build. The other two stay as user options.

### 3.3 Typography

System fonts only, default design (not Rounded). Identity comes from weight, tracking, tabular digits and one width variant: **SF Pro Expanded** for units and labels (`Font.system(size:weight:).width(.expanded)`), which makes small text look engraved without changing its case. **SF Mono** for dense data and code.

| Token | Family | Size / line (pt) | Weight | Tracking | Use |
|---|---|---|---|---|---|
| `display` | SF Pro | 32 / 38 | semibold | -0.6 | Onboarding and About headline |
| `numeralXL` | SF Pro, tabular | 52 / 54 | medium | -1.5 | The single giant value: timer dial, scale grams |
| `numeralL` | SF Pro, tabular | 32 / 36 | semibold | -0.8 | Hero value on a plate, command bar answer, desktop element |
| `numeralM` | SF Pro, tabular | 20 / 24 | semibold | -0.3 | Stat tile value, Island value |
| `field` | SF Pro | 26 / 32 | regular | -0.3 | Command bar input |
| `title` | SF Pro | 15 / 20 | semibold | 0 | Panel and plate titles |
| `rowTitle` | SF Pro | 14 / 20 | medium | 0 | List row titles |
| `body` | SF Pro | 13 / 18 | regular | 0 | Prose (line 19), row subtitles, settings text |
| `headline` | SF Pro | 13 / 18 | semibold | 0 | Emphasis, table headers |
| `value` | SF Mono | 14 / 18 | medium | 0 | Inline readout values in dense instruments |
| `data` | SF Mono | 12 / 16 | regular | 0 | Data rows, tables, step logs |
| `code` | SF Mono | 12 / 17 | regular | 0 | Code blocks |
| `label` | SF Pro Expanded | 11 / 14 | medium | +0.2 | Units, field labels, state words, chips, section headers |
| `caption` | SF Pro | 11 / 14 | regular | 0 | Meta, footers, timestamps |
| `keycap` | SF Pro | 11 / 14 | semibold | 0 | Key hints |
| `micro` | SF Mono | 10 / 12 | medium | +0.2 | Chart ticks and source lines; the minimum size anywhere |
| `menuBar` | SF Mono | 11 | medium | 0 | Menu bar readout (AppKit attributed title) |

Rules:

- **Value, unit, label.** A value is a numeral token; its unit is `label` in `textSecondary`, after a thin space, baseline-aligned; its label is `label` above or below. Example: `82` (numeralL) `%` (label) over `Battery` (label).
- **Case:** sentence case everywhere, as written in code. Acronyms and proper nouns are never altered (SoC, CPU, GPU, AirPods). The theme has a `labelCase` field (default `nil`, meaning as written) kept only so a later theme could opt in to a transform; nothing in this release uses it. The wireframes in section 5 are schematic; read their labels as sentence case.
- Fixed widths per metric (existing `HUDFormat` rules, moved to `QFormat`).
- Values change with `.contentTransition(.numericText(value:))`; countdowns with `.numericText(countsDown: true)`.
- Paragraphs are never Expanded or Mono.
- Floating panels use fixed sizes; Settings, onboarding and the Claude transcript scale with the system text size through `@ScaledMetric` on `body`, `rowTitle` and `code` (cap 1.5x).

### 3.4 Space, shape, radius

- **Grid:** 4 pt. Tokens `s1` 2, `s2` 4, `s3` 8, `s4` 12, `s5` 16, `s6` 24, `s7` 32, `s8` 48.
- **Standard measures:** header band 52 (command bar 72); footer band 44; body padding 12 (lists 8); plate padding 16 (compact 12); gap between plates 10; row height 44 (compact 32, two-line 56); control height 30 (large 36, small 22).
- **Corners** are `.continuous` and concentric: inner radius = outer radius minus the gap, never under 4.

| Token | Value | Use |
|---|---|---|
| `frame` | 26 | Every floating panel |
| `frameCompact` | 20 | Panels 360 pt wide or narrower |
| `plate` | 16 (12 compact) | Plates and wells |
| `control` | 10 | Buttons, fields, rows, tiles |
| `chip` | capsule | Chips, pills, toggles, glass capsules on bands |
| `keycap` | 6 | Key hints |
| Island | existing `IslandConstants` | Hardware-matched; unchanged |

- **Strokes:** hairline 1 pt pixel-snapped; data line 1.5; gauge and ring 4 (8 on the timer dial); beam 2; round caps and joins.

### 3.5 Materials and layers

| Layer | What | Material | Carries |
|---|---|---|---|
| G0 Frame | The whole panel | `NSGlassEffectView` style `.regular`, corner radius `frame`. | Everything |
| Bands | Header and footer regions of G0, left clear | No scrim; a `hairline` separates band from body | Glass controls (G1), vibrant text |
| G1 Glass controls | Capsules placed directly on a band: glass buttons, the segmented pill and its track, the prompt bar, tile groups | SwiftUI `glassEffect` / `.buttonStyle(.glass)`, all controls of one band inside one `GlassEffectContainer` | A control's own label |
| Body | The region between the bands | `body` scrim drawn above G0 | Token text, plates, wells |
| Plate, well | On the body | `plate` (denser, lit top edge) or opaque `well` | Grouped content, charts, code |
| Popover | Action panel, menus, usage popover, toasts over content | Opaque `plateSolid`, shadow `e2`. Not glass | Transient choices |

**Glass depth rule (tested, B5).** All glass is created in two files only: `Kit/Containers/QGlass.swift` (SwiftUI: `.glassEffect(`, `.buttonStyle(.glass`, `GlassEffectContainer`) and `Native/GlassBackground.swift` (AppKit: `NSGlassEffectView`); a source-scan test forbids those names anywhere else. The AppKit frame is registered in the census explicitly by `QPanelHost` as depth 0. Depth 0 is the frame. Depth 1 is a glass control placed directly on a clear band, inside that band's single `GlassEffectContainer`. That is the only allowed nesting. Forbidden: glass over the body, a plate, a well or a popover; glass inside another depth-1 glass; a second container in one band. Budget per surface: 1 frame, at most 2 containers (one per band), at most 8 depth-1 shapes.

Small module panels (quick controls, notices) have no header band: plates sit on a full-height body; their footer band carries the hints or tile group.

`GlassBackground.make` (AppKit wrapper) gains parameters: `shape` (rounded rect radius or circle) and `bodyScrim` (colour, opacity, insets for the bands). Listed as an API change in P3.

Accessibility substitutions (single switch `QRendering.opaque`):

| Setting | Frame and bands | Body, plates | Controls |
|---|---|---|---|
| Reduce Transparency | Opaque `base` | Opaque `base`; plates `plateSolid` | Glass controls become `plateSolid` with a hairline; no `glow` |
| Increase Contrast | Opaque `base`, 1 pt `line` edge | As above, every plate with a `line` edge | As above; tertiary text becomes secondary; chart fills removed; focus ring 3 pt |

Other surface kinds: the Island is pure black with dark tokens and no glass; normal windows (Settings, onboarding, what's new, diagnostics) are standard windows with opaque `base` content and `plateSolid` cards; the desktop element is one glass disc with `lensScrim` (6.5); the snap ghost and OCR rectangle are `accentFill` at 18% with a 1.5 pt `accent` stroke and no glass.

### 3.6 Elevation and depth

| Token | Treatment | Use |
|---|---|---|
| `e0` | None | Wells, rows |
| `plateEdge` | 1 pt inner top-edge highlight: white 12% (dark), white 80% (light), fading to 0 by 40% of the height; light appearance adds a shadow y 1, blur 3, black 6% | Every plate; this is the depth cue inside panels |
| `e1` | System window shadow | Floating panels |
| `e2` | y 8, blur 28, black 22% (light) / 45% (dark) | Popovers and toasts over content |
| Island | existing radius 8, 35% | Unchanged |
| Desktop element | none | The glass edge separates it |

### 3.7 Motion

#### 3.7.1 Tokens

All one-shot. Springs are SwiftUI `.spring(response:dampingFraction:)`.

| Token | Curve | Used for |
|---|---|---|
| `glide` | spring 0.18 / 0.90 | Hover highlight moving between rows or nav items |
| `select` | spring 0.22 / 0.86 | Selection highlight, segmented pill, toggle thumb |
| `settle` | spring 0.32 / 0.86 | Detail swap, plate expand and collapse, layout change |
| `press` | spring 0.20 / 0.70, scale 0.97 | Press feedback |
| `morph` | spring 0.38 / 0.78 open, 0.28 / 0.90 close | Island (existing values), glass capsules merging (`glassEffectID`) |
| `value` | `.snappy(duration: 0.24)` | Numerals, small bars |
| `level` | ease-in-out 0.9 s | Gauges, rings and levels fed at 1 Hz or slower |
| `surfaceIn` | ease-out 0.12 s, opacity 0 to 1, scale 0.985 to 1 | Panel appears |
| `surfaceOut` | ease-in 0.08 s | Panel leaves |
| `resize` | 0.16 s ease-in-out (AppKit frame animation, top edge fixed) | Panel height change |
| `spark` | 0.45 s: accent edge and `glow` rise in 0.08 s, fall in 0.37 s (`keyframeAnimator` with a `trigger:`) | Confirmation on the control or value that acted |
| `sweep` | linear 1.1 s, once | Beam indeterminate start |
| `stagger` | 20 ms per item, capped at 0.12 s | Only the Telemetry overview's tiles on first appearance. Forbidden on speed surfaces (command bar, clipboard, switcher, quick controls) |
| `fade` | ease-out 0.12 s | Reduce Motion substitute for all of the above |

#### 3.7.2 Rules

1. **Value-triggered only.** `.animation(token, value:)`, or `withAnimation` in an event handler. `phaseAnimator` and `keyframeAnimator` only with a `trigger:`. Forbidden in `Sources/` (test B3): `repeatForever`, `TimelineView(.animation`, infinite repeat counts, indefinite symbol effects driven by `isActive:`, and indeterminate `ProgressView()`.
2. **Visible only.** Every surface provides `\.qSurfaceVisible` (true only while its window is on screen, not occluded, and the display is awake; generalised from `QalmTime`'s `WindowActivity`). Kit components skip animation and periodic work when it is false.
3. **Clocks.** Periodic view drivers are `TimelineView(.periodic(from:by:))` at 1 s or slower and `TimelineView(.everyMinute)`, only behind `qSurfaceVisible`, each listed in the allow-list of test B4. One clock per surface; children read the date from the environment.
4. **Leaving is faster than arriving.** The field is first responder when `show()` returns; no animation delays typing.
5. **Reduce Motion:** every token resolves to `fade`; no spark, stagger, numeric roll or scale; gauges jump. One resolver, `QMotion.resolved(_:)`.
6. **Low Power Mode:** `level` and `stagger` are skipped, matching Telemetry's `InstrumentMotion.allowed`.

#### 3.7.3 Live light

The accent marks what is live, and in dark appearance live things carry the static `glow`: the beam, the progress arc of a running ring, the live end of a sparkline, the desktop lens's now-dot. The glow is a fixed shadow (no animation, no extra layers per frame) and is removed for anything not currently running. It is the one piece of "cool" that also tells the user something: lit means live.

#### 3.7.4 Micro-interactions, each with its job

| Interaction | Where | Job |
|---|---|---|
| Gliding highlight | Lists, sidebar, segmented control | Shows where the keyboard or pointer is |
| Numeric roll | Any changing value | Shows the direction of change |
| Spark | Copy, paste, snap landed, timer started, approval given | Confirms without a banner |
| Beam | Search, streaming, task progress, undo countdown | Work or time remaining, at an edge |
| Glass morph | Send becoming stop, segmented pill, tile group | Shows a control changing role |
| SF Symbol `.replace` / `.bounce` (value-triggered, finite) | Play to pause, mute, pin, check | The new state of a control |

Retired: `breath`, `BreathGroup`, the ripple, `tide` by that name, indeterminate spinners. "Alive but waiting" is the status pill (4.23) with elapsed time on the shared clock.

### 3.8 Iconography

- SF Symbols, weight medium, `.symbolRenderingMode(.hierarchical)`, `textSecondary` by default, `accent` when selected, state colour only with a state. Sizes: 14 pt in rows, 16 pt in bands and tiles, 11 pt in the Island wings, 22 pt in empty states.
- Custom glyphs drawn in code only where no symbol exists: the menu bar mark (5.1) and the Autopilot glyph. State glyphs are SF Symbols (4.19).
- App and file icons from `IconCache`: 32 pt in rows, 44 pt in the command bar's top hit, 20 pt compact.
- No emoji in chrome. No aircraft or cockpit imagery.

### 3.9 Sound and haptics

Sound: none. Haptics unchanged (`appearance.haptics`, only for the user's own direct action).

### 3.10 The token seam (versioned)

```
Sources/QalmCore/UI/Kit/Tokens/
  QalmTheme.swift        // the data: Codable, Sendable, schemaVersion
  ThemeRegistry.swift    // ion, sage, system; defaultID; keys appearance.theme, appearance.mode
  ResolvedTheme.swift    // theme + colour scheme + accessibility -> concrete values
  QColor.swift QFont.swift QSpace.swift QRadius.swift QMotion.swift QElevation.swift QFormat.swift
  QRendering.swift       // accessibility flags, opaque switch, surface visibility, glass renderer
  QStrings.swift         // the single home for new UI strings (7.2)
```

- `QalmTheme` is plain data: `schemaVersion` (1), `id`, `name`, dark and light palettes (hex `UInt32` plus the surface opacities), type table, shape table, motion table, `labelCase`. It is `Codable` so a later version can load `~/Library/Application Support/qalm/themes/*.json`; loading user themes is out of scope, but the schema, version field, contrast validation on decode and fall-back to the default are in scope and tested.
- Compatibility: within schema v1, tokens may be added with defaults; none is removed or renamed. A breaking change is v2 with `QalmTheme.migrate(from:)`.
- Views never read a global. `ResolvedTheme` is injected with `.environment(\.qTheme, ...)` at each surface root by the panel host (4.1). The render kit forces any theme and variant; the Island forces dark.
- `QColor.textPrimary` and friends are `ShapeStyle`s resolved from the environment. AppKit call sites use `ResolvedTheme.nsColor(_:)`.
- **Glass renderer seam:** `QGlass` (the kit's single glass entry point) draws real glass by default and otherwise calls a `QGlassRenderer` taken from `\.qGlassRenderer`. The simulated-glass renderer lives in `QalmRenderKit` (test-only), so no simulation code ships in the app.
- **Legacy bridge:** `HUDColor`, `HUDFont`, `HUDMetrics`, `HUDMotion`, `NativeMetrics`, `NativeType`, `NativeMotion` become deprecated forwards to Lumen tokens in P1. Because `NativeType` uses system text styles and semantic fills, metrics will shift slightly; the acceptance is "layout and key-map tests green, before and after renders reviewed", not "no layout change". The bridge is deleted in P10.

---

## 4. Component kit

### 4.0 Kit contract

- **Where:** `Sources/QalmCore/UI/Kit/` (`Tokens/`, `Containers/`, `Controls/`, `Lists/`, `Data/`, `Agent/`, `Feedback/`). Features depend only on `QalmCore`. The kit imports nothing but SwiftUI and AppKit.
- **Naming:** public types are prefixed `Q`. The prefix never appears in UI text.
- **Built in this branch:** only components an in-scope surface uses (P3 to P5). Everything in this section is in scope except `QTable` (4.14), which waits for its first consumer in P7.
- **Stable API:** the kit is `public`, `QKit.version = 1`. `Tests/QalmCoreTests/KitUsage.swift` constructs every public component with its full initialiser labels, so removing or relabelling an API breaks the test build (8.3). Additions are free; removals need a deprecation in one release first.
- **Rules every component obeys:** reads only `\.qTheme` and `\.qRendering`; no feature knowledge; no timers; no animation without a value trigger; honours `\.qSurfaceVisible`; one accessibility element with label, value and traits unless it is a container; keyboard reachable where interactive; lays out offscreen without special flags.
- **Standard controls first:** where AppKit or SwiftUI has the control (Toggle, Slider, Picker, TextField, Menu), the kit provides a style, not a re-implementation.
- **Inspiration policy:** ideas only, re-implemented natively; no code copied. Each component names its inspiration and that source's licence (collected in section 13).

Each component is specified as: purpose (the job), anatomy, states, sizes, motion, accessibility, inspiration.

### Containers

#### 4.1 QPanelFrame, QPanelHost and QGlass
- **Purpose:** the one chrome for every floating panel: glass slab, clear bands, smoked body. Replaces `NativePanel`, `GlassBackground` call sites and per-feature panel roots.
- **Anatomy:** frame glass (depth 0, radius `frame` or `frameCompact`) > header band (clear, 52 high; command bar 72) > body (the `body` scrim, edge to edge between the bands, 12 pt padding) > footer band (clear, 44 high, usually a `QActionBar`). A `hairline` separates each band from the body. Variants: `.banded` (header, body, footer), `.modules` (no header; plates on a full-height body; optional footer), `.bare` (frame only).
- **QGlass:** the single entry point for any glass. It registers itself in the `QGlassCensus` preference (depth, container, parent) so the depth rule in 3.5 is testable, and it draws through `\.qGlassRenderer` when one is injected (render kit).
- **Band fallback:** `QRendering.bandUnderlay` (default off) puts an opaque `base` layer under a band's control container. It is the named fallback if depth-1 glass over the AppKit frame glass looks muddy or double-tinted on a real Mac (P3 owner check); switching it on needs no layout change.
- **Host:** `QPanelHost` (in its own directory, `Kit/Host/`) wraps `FloatingPanel.setContent` and injects `qTheme`, `qRendering`, `qSurfaceVisible` (from `NSWindow.occlusionState` plus screen sleep and lock notifications) and the shared 1 Hz clock, and applies `appearance.mode`. `FloatingPanel` window behaviour (non-activating, `.floating`, Esc closes, placement) is unchanged.
- **States:** normal; opaque (Reduce Transparency or Increase Contrast); key or not key (when not key, the selection loses its accent edge).
- **Motion:** `surfaceIn`, `surfaceOut`, `resize`.
- **Accessibility:** the frame is an AX group titled with the surface name; Esc always closes.
- **Inspiration:** Apple HIG Materials and Liquid Glass (glass as the control layer); Apple's terms.

#### 4.2 QCard and QWell
- **Purpose:** the two content surfaces on a body: a card (a plate: one grouped unit) and a well (a recessed bed for charts, code, fields).
- **Anatomy:** `QCard` is a `plate` rounded rect with `plateEdge` (3.6), padding, optional header (title in `title`, trailing accessory) and footer. `QWell` is opaque `well` with no edge. `QCard(solid: true)` uses `plateSolid` (popovers, normal windows, exports).
- **States:** rest; hover (interactive cards only: `hover` overlay); selected (`selection`); disabled (40% opacity).
- **Sizes:** padding regular 16, compact 12; radius `plate`.
- **Motion:** `settle` on expand or collapse.
- **Accessibility:** a card with a title is an AX group with that label.
- **Inspiration:** beautifului.dev card proportions (MIT); HyperUI stat and card blocks for density (MIT).

#### 4.3 QActionBar
- **Purpose:** tells the user what the keys do right now, and carries transient confirmations. Replaces `ActionBar`, `PanelFooter`.
- **Anatomy:** the footer band, 44 high: leading context text or `QToast`; trailing up to 4 hints, each a verb (`body`, vibrant secondary) plus `QKeycap`s; the primary hint's verb is vibrant primary.
- **States:** hints; toast showing (replaces the leading text for its lifetime); overflow (hints beyond 4 fold into "Actions").
- **Motion:** toast cross-fade `fade`.
- **Accessibility:** each hint is a button (clicking performs the action); VoiceOver reads "Open, Return".
- **Inspiration:** shadcn/ui and cmdk footers (MIT).

#### 4.4 QActionPanel
- **Purpose:** every other thing you can do with the selected item, filterable by typing (Command-K). Replaces `ActionPanel`.
- **Anatomy:** popover (opaque `plateSolid`, never glass), 280 wide, shadow `e2`: filter field, sectioned `QRow`s (compact), keycaps trailing.
- **States:** list; filtered; empty ("No actions match").
- **Motion:** `surfaceIn` anchored bottom-trailing; `glide` highlight.
- **Accessibility:** menu semantics; first row focused; Esc returns focus to the list.
- **Inspiration:** cmdk action menus (MIT).

### Controls

#### 4.5 QButton
- **Purpose:** an action. One component, five styles.
- **Styles:** `primary` (accent fill, `onAccent` text; at most one per view), `secondary` (`plateSolid` fill, hairline), `quiet` (text only, hover wash), `destructive` (`warning` text; the fill appears only in a confirmation), `glass` and `glassProminent` (only directly on a clear band, inside that band's `GlassEffectContainer`: depth 1 in 3.5; `.buttonStyle(.glass)` / `.glassProminent`).
- **Anatomy:** optional symbol, label (`body` medium), optional trailing keycap.
- **States:** rest, hover, pressed (`press`), focused (2 pt accent ring, offset 2), disabled, busy (label stays, a beam runs along the bottom edge; never a spinner).
- **Sizes:** small 22, regular 28, large 36; radius `control`; capsule variant for chip-like actions.
- **Accessibility:** standard button; busy announces "in progress".
- **Inspiration:** Apple Liquid Glass buttons (Apple's terms); beautifului.dev Approval Card buttons (MIT).

#### 4.6 QSegmented
- **Purpose:** switch between 2 to 5 views or modes of one surface.
- **Anatomy:** capsule track (`well` on a body; on a band, track and pill are depth-1 glass in the band's container) with a selected pill that slides (`matchedGeometryEffect`; on glass, `glassEffectID` within a `GlassEffectContainer`).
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
- **Purpose:** text entry. `QField` is the search and filter field; `QPromptBar` is the composer for Claude (and later Autopilot).
- **QField anatomy:** leading symbol, text (AppKit `NSTextField` host, as today), trailing accessory (clear button, count, or mode chip). Sizes: hero 60 (command bar, `field` type), regular 36, compact 28. A beam can run along its bottom edge while a provider is searching.
- **QPromptBar anatomy:** lives in the footer band only. A glass capsule (`glassEffect(.regular.interactive(), in: .capsule)`, min height 40, grows to 5 lines then scrolls): leading attach button, text, trailing model chip (menu) and send button (accent circle 28 with arrow; becomes a stop square while streaming). Optional row of `QContextChip`s above it.
- **States:** empty (placeholder), typing, focused (2 pt accent ring replaces the edge), disabled (no key: placeholder explains), streaming (send becomes stop).
- **Accessibility:** text field with label; send and stop are buttons with spoken shortcuts.
- **Inspiration:** beautifului.dev Prompt Bar and Search (MIT); cmdk input (MIT).

#### 4.9 QChip and QKeycap
- **Purpose:** a small labelled token. Kinds: `tag` (static type or state word), `filter` (toggle with optional count), `tool` (summary of agent tool calls, "4 tool calls", expandable), `context` (an attachment: selection, screenshot, file; removable), `action` (a capsule button, used in the Island and the selection popover).
- **Anatomy:** capsule with its own opaque fill (so token text rules hold even on a band), optional 11 pt symbol, `label` text, optional count (tabular) or close glyph. `QKeycap` is a 6 pt-radius rounded rect, min 18 x 18, `keycap` type, `well` fill on bodies and vibrant fill on glass.
- **States:** rest (`well` fill), hover, selected (`selection` fill and edge, `textPrimary` text), disabled; state chips take `stateWash` plus the state glyph.
- **Sizes:** height 22 (large 28 for action chips).
- **Motion:** `select` on toggle; count uses numeric roll.
- **Accessibility:** filter chips are toggles ("Images, 12, selected"); keycaps are read as key names (existing `ShortcutText.spoken`).
- **Inspiration:** beautifului.dev Tool Chips, Filter Table chips and Context Cards (MIT); shadcn kbd (MIT).

### Lists and navigation

#### 4.10 QRow and QSelectionList
- **Purpose:** the one list row and the one keyboard-driven list. Replaces `SelectionList`, `nativeRow`, `NativeSelectionBackground` and feature copies.
- **Row anatomy:** leading icon (28, or 20 compact) > title (`rowTitle`, match ranges in `headline` weight, not colour) > subtitle (`body`, `textSecondary`, same line after 8 pt, or second line in the tall size) > spacer > trailing accessory (one of: `label` type word, keycaps, inline control, value numeral, hover actions).
- **States:** rest; hover (`hover` wash); selected (`selection` fill, radius `control`; one highlight per list that glides between rows with `matchedGeometryEffect`); selected but panel not key (wash only); disabled; running (beam on the row's bottom edge).
- **Hover actions:** up to 3 quiet icon buttons appear trailing on hover or selection (opacity 0.12 s).
- **Sizes:** 40 regular, 32 compact, 52 two-line; list inset 6.
- **Motion:** `glide` (pointer), `select` (keyboard); insert and remove with `.move(edge: .top)` plus opacity under `settle`.
- **List:** lazy; type-to-filter aware; sections with `QSectionHeader`; Option-arrows jump sections; Command-1..9 for visible rows where the surface opts in.
- **Accessibility:** list and row semantics; selected trait; accessory read after the title; hover actions exposed as AX custom actions.
- **Inspiration:** cmdk lists (MIT); beautifului.dev Search and Records Table rows (MIT); HyperUI hover row actions (MIT).

#### 4.11 QSectionHeader
- **Purpose:** names a group. `label` type, sentence case, `textTertiary`, height 24, optional trailing count or action. Not sticky. AX header trait.

#### 4.12 QSidebarNav
- **Purpose:** move between pages of a multi-page tool (Telemetry now; Autopilot groups later).
- **Anatomy:** on the frame glass, 200 wide (72 rail under the surface's breakpoint): compact `QRow`s with symbol, title, optional trailing value or count; one gliding highlight.
- **States:** selected, hover, unavailable (dimmed, tooltip says why), collapsed rail.
- **Motion:** `glide`.
- **Accessibility:** outline semantics; Command-1..9 as the surface defines.
- **Inspiration:** beautifului.dev Sidebar Nav gliding highlight (MIT); Apple sidebars (HIG).

#### 4.13 QTaskRow
- **Purpose:** one step of a plan or run: what it is, its state, and one metric (J9, J4).
- **Anatomy:** step number (tabular `label`, in a 20 pt circle) > title (`rowTitle`) and optional detail line (`data`) > trailing metric (`data`: duration, cost or count) > state glyph. The number circle doubles as the state: outline (pending), accent ring with a beam under the row (running), check drawn once (done, `.symbolEffect(.drawOn)` where available), `caution` triangle (needs approval), `warning` octagon (failed), dash (skipped).
- **States:** pending, running, waiting, done, failed, skipped; expanded (shows tool input and output in a `QWell`).
- **Motion:** state change `settle`; one spark on done.
- **Accessibility:** "Step 2 of 5, Move files, running, 4 seconds".
- **Inspiration:** beautifului.dev Task Rows (MIT).

#### 4.14 QTable
- **Purpose:** aligned records where columns matter (Telemetry table mode, run logs, diff of before and after values).
- **Anatomy:** SwiftUI `Table` with a kit style: header `headline` on `well`, rows 28, `data` type for numeric columns right-aligned, optional state glyph column, optional delta column (signed, with arrow glyph).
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
- **States:** live, stale, unavailable, threshold crossed (value takes the state colour, glyph appears, one spark from the sparkline's live end).
- **Sizes:** min 132 x 72; the tall size (132 x 104) includes the sparkline.
- **Accessibility:** "Memory pressure, 91 percent, warning, down 3 in the last minute".
- **Inspiration:** beautifului.dev Insight Cards (MIT); HyperUI stats (MIT).

#### 4.17 QSparkline
- **Purpose:** the last minute or hour of a metric in very little space.
- **Anatomy:** one `Canvas` draw: monotone-cubic line 1.5 pt, 12% to 0% fill, 3 pt dot at the live end (with `glow` while live); at most 60 points (decimated by the existing `Decimator`); gaps stay gaps.
- **States:** live, frozen, empty (a flat hairline).
- **Motion:** none; it redraws when a sample arrives and only while visible.
- **Accessibility:** hidden when inside a tile (the tile speaks); otherwise one element with a range summary.
- **Inspiration:** HyperUI and Magic UI stat charts (MIT).

#### 4.18 QRing and QGauge
- **Purpose:** a bounded quantity as a shape: progress of a timer or task (ring), a level against limits (gauge).
- **Anatomy:** `Circle().trim` stroke with round caps over a `line` track; the ring is a full circle, the gauge a 240 degree arc with optional limit arcs outside the track in the state colour. Centre slot for a `QNumeral`.
- **States:** value, indeterminate (not supported: use a beam), complete (one spark), over limit.
- **Sizes:** 16 (inline, 2 pt stroke), 44, 96, 280 (timer dial, 6 pt stroke).
- **Motion:** `level` for 1 Hz data, `value` for user-driven changes.
- **Accessibility:** one element with value and limits.
- **Inspiration:** Animata progress components (MIT); uiverse gauges (MIT).

#### 4.19 QStatusGlyph
- **Purpose:** state without colour dependence.
- **Anatomy:** SF Symbols at 12 pt, one shape per state: `circle` (off or unknown, `textTertiary`), `circle.fill` (normal), `exclamationmark.triangle.fill` (caution), `xmark.octagon.fill` (warning). Colour follows the state token. A state word always accompanies it, visibly or for VoiceOver.
- **States:** the four above; on change the glyph does one `.symbolEffect(.bounce, value:)` (finite), and when the user is needed the owning control sparks twice, 0.18 s apart, once.
- **Accessibility:** speaks the state word; hidden when a parent speaks it.
- **Inspiration:** Apple's system status conventions (HIG).

#### 4.20 QLevelBar
- **Purpose:** a read-only level (battery, storage, budget used). 6 pt capsule, fill `accent` or state colour, optional ticks at 25% steps under it, optional threshold mark. Motion `level`. One AX element.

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
- **States:** waiting (status glyph: caution, two sparks once), answered (collapses to a one-line receipt: "Approved, 14:06"), expired, failed.
- **Motion:** `settle` on collapse; pager cross-fade.
- **Accessibility:** announced when it appears ("Autopilot needs approval"); focus lands on the safe option; Return activates the focused option only.
- **Inspiration:** beautifului.dev Approval Card (MIT).

#### 4.23 QStatusPill
- **Purpose:** the state of an agent or long action in one glance: "working 0:14", "waiting for you", "done", "stopped", "failed".
- **Anatomy:** capsule 22 high: `QStatusGlyph` or Autopilot glyph, state word (`label`), elapsed numeral (tabular, driven by the surface's shared 1 Hz clock; no second timer, no spinner).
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
- **QToast purpose:** confirm a reversible action and offer Undo. Anatomy: one line (glyph, sentence, optional "Undo" quiet button with keycap Z) in the action bar's leading slot, or a `plateSolid` capsule (shadow `e2`) over content when the surface has no action bar; a beam shrinks along its bottom edge for its lifetime (one linear animation, 2 s plain, 5 s with Undo). Motion `fade`.
- **QNotice purpose:** a one-time, non-modal message that needs reading or one decision. Anatomy: `frameCompact` panel 360 wide, one card: symbol, one sentence (`body`), optional second sentence saying what to do, up to 2 buttons. Max 3 stacked (existing rule). Every action dismisses.
- **Accessibility:** toast is a polite announcement; notice is an AX dialog without stealing focus.
- **Inspiration:** uiverse toast and loader bars (MIT) for the countdown line.

#### 4.27 QBeam
- **Purpose:** the only progress indicator.
- **Anatomy:** a 2 pt `accent` line on the top or bottom edge of its container (field, row, card, panel, button), clipped to the container's corner, with `glow` in dark appearance while it is running.
- **States:** determinate (width = fraction, `value` motion); indeterminate (a 30% segment sweeps once with `sweep`, then rests full-width at 35% opacity until done; the elapsed time in a status pill or hint carries the "still working" message); countdown (shrinks linearly); done (fades 0.12 s; one spark if the action was the user's).
- **Accessibility:** progress indicator semantics with value or "in progress".
- **Inspiration:** replaces Magic UI and Aceternity shimmer ideas, which the footprint rule excludes; uiverse loader bars (MIT) for the shape.

#### 4.28 QEmptyState
- **Purpose:** say why a view is empty and what to do, in one place.
- **Anatomy:** centred: 20 pt symbol (`textTertiary`), one sentence (`body`, `textSecondary`), optional one `secondary` button or key hint. No illustration.
- **Kinds:** empty (nothing yet), no results, needs permission (button opens the right Settings pane), needs setup (for example no API key), failed (says what failed and the fix).
- **Inspiration:** beautifului.dev Search empty state (MIT); BRAND.md voice rules.

#### 4.29 Carried over, restyled only
`MiniScreen` (window placement miniature), `TypeTile`, `ThumbnailLoader`, `IconCache`, `Haptics`, `HUDFormat` (as `QFormat`), `HUDBrandMark` (as `QMark`, used only in onboarding, About and the menu bar glyph). The Telemetry instrument kit (`Sources/QalmTelemetry/Views/Kit/`) stays in its target; the parts the overview uses re-base on `QGauge`, `QSparkline`, `QLevelBar` and `QStatTile` in P4c, the rest in P7.

### 4.30 Considered and cut

| Idea (source) | Why it is cut |
|---|---|
| Pixel-grid looping loader (beautifului.dev Loading State) | A loop while idle-waiting; the beam plus elapsed time does the job |
| Streaming text shimmer or typewriter cursor | The arriving text is the motion; new text fades in 0.12 s per chunk |
| Recommendation Card with confidence meter, Fine-tune Card, Flowchart (beautifului.dev) | qalm has no confidence data, no tuning controls and no graph-shaped data; no job |
| Animated borders, spotlight hover glow, dock magnify, mesh backgrounds, gradient text (Magic UI, Aceternity, React Bits) | Decorative; continuous GPU work; flagged by the sources research |
| Custom chat bubbles for the assistant | Assistant text reads better as plain prose on the body; only the user's message gets a bubble |
| Pulsing status dots, spinners | Replaced by static shape glyphs, the beam and elapsed time |
| Glass popovers and glass cards over content | Break the depth rule (3.5); popovers are opaque plates |

---

## 5. Surface specifications

Every surface in the inventory appears exactly once. Sizes are content sizes in points. Window classes, levels, activation behaviour, hotkeys and key maps are unchanged unless a line says otherwise. Each surface is tagged:

- **[Full]**: re-laid-out in this branch (P3, P4 or P5 in section 11).
- **[Skin]**: in this branch it receives the new tokens (through the bridge) and the new frame, bands and smoked body (through `QPanelHost`); its layout is redone in a follow-up phase. The spec below is the target for that follow-up.
- **[Follow-up, other owner]**: Autopilot surfaces; no edits in this branch.

Reading the wireframes: `░` is clear glass (bands, and the panel's edge); the boxed region is the smoked body, which in the real panel runs edge to edge between the bands; `[ ]` is a button or chip, `( )` is a capsule. Labels in wireframes are schematic: real labels are sentence case and acronyms keep their case (3.3).

### 5.1 Menu bar icon and menu [Full]

- **Job:** J13: the visible way in for someone who has not learned the shortcut, and the place problems are shown.
- **Layout:** native `NSStatusItem` and native `NSMenu`, rebuilt on open as today. Never a popover or custom window.

```
 ◉  (18 pt template brand mark; 4 pt caution dot top-right when something needs attention)
┌──────────────────────────────────────────┐
│  Open qalm                      ⌃⌥Space  │  the entry point, always first
├──────────────────────────────────────────┤
│  ▲ Turn on pasting and window control... │  only after a feature needed it and was refused
│  ▲ 2 shortcuts need attention...         │  only when true
├──────────────────────────────────────────┤
│  Shortcuts...                            │
│  Settings...                         ⌘,  │
│  Quit qalm                           ⌘Q  │
└──────────────────────────────────────────┘
```

- **Hierarchy:** one obvious action. Attention rows are the only coloured rows (symbol in `caution`) and are written as what to do, not what is wrong.
- **Interactions:** standard menu behaviour. Feature-contributed items (the existing `menuItems()` seam) appear between the first and second separators and are kept to one line each.
- **Click behaviour (D13, resolved):** a click opens the bar. A secondary click or Control-click opens the menu below. When something needs attention (the caution dot), the bar opens with that item as a card at the top of its body. The menu is never blocked or replaced by a custom window; it is the native menu on the secondary click.
- **Cut against the bar:** the list of every tool with its shortcut (the bar's starters do this better, 2.5) and the pinned-stats header row (it repeated the menu bar stats and the notch).
- **Changes vs today:** the icon becomes the brand mark drawn in code as a template image instead of `smallcircle.filled.circle`; "Open Command Bar" becomes "Open qalm"; warnings are plain sentences. The DEBUG "Diagnostics" item stays in debug builds.

### 5.2 Menu bar readout [Full, small]

- **Job:** J5: pinned values without opening anything.
- **Layout:** unchanged second `NSStatusItem`: one attributed string, `menuBar` type (SF Mono 11 medium), fields separated by two spaces; units in the menu bar's secondary label colour so the digits lead.
- **States:** the fallback ladder (full, compact, dropped, glyph, island) is unchanged. Caution and warning tint the affected field only, with `ResolvedTheme.nsColor(.caution/.warning)` adjusted for the menu bar's effective appearance, plus a leading triangle glyph when Differentiate Without Colour is on. The glyph step draws a 16 pt `QRing`.
- **Changes vs today:** colours come from Lumen instead of `HUDFont`/`HUDColor`; units are de-emphasised. No behaviour change, no new timers.

### 5.3 The Island [Full]

- **Role (product audit):** first of all the status light for background tasks and the place "needs you" appears; then timer and charging. It does not chase notch-app feature parity. For a new user only those kinds are on (D7); the design below still covers every kind for users who switch them on. The idle expanded panel gains one action chip, "Open qalm" (2.5).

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

  Peek (wings): symbol in the left wing, `numeralM`-style value at 12 pt in the right wing, the thin level strip under the notch drawn as a `QBeam` in white.
- **Hierarchy:** one activity at a time (arbiter unchanged); value first, cause second, actions last.
- **Interactions:** unchanged (hover 0.1 s or click to expand, click pins, 20 s timeout, at most 3 actions).
- **States:** agent activities (Claude, Autopilot) show a `QStatusPill` and a determinate beam when the step count is known; "needs you" emits two sparks once. Timer activity shows an inline 16 pt `QRing` and a countdown numeral on the 1 Hz clock, only while expanded or peeking. Idle expanded: pinned metrics as up to 3 `QNumeral` M.
- **Background task progress (owner decision 2; the visible half of the request contract in 5.5).** Posted through the existing `ActivityPosting` seam with the existing `autopilot` activity kind; this branch draws it, the engine supplies the payload (title, step index and count when known, state, optional receipt line and undo token).

```
 peek (wings)        ◔  2 of 5                         left: task glyph   right: step count, or elapsed "0:42" when the count is unknown
 expanded            Tidying your screenshots          ( Working 0:42 )   title in plain words; status pill
                     Moving 42 files to Pictures                          current step, one line
                     ━━━━━━━━━━━━━━━━━━━──────────────                    determinate beam (glowing); one sweep then steady when the count is unknown
                     ( Stop )  ( Details )                                Details opens the task's own view (other session)
 needs you           Tidying your screenshots          ( Needs you )      two sparks once; stays until answered, never takes focus
                     Delete 3 duplicates?
                     ( Allow )  ( Skip )  ( Show )
 done                Moved 42 screenshots into 3 folders                  receipt line; dwell 8 s
                     ( Undo )  ( Details )
 failed              Could not finish: Pictures is read-only              what happened and what to do next
                     ( Try again )  ( Details )
```

  A second running task shows as a count badge on the left wing ("2"); expanding lists up to three, newest first (existing tray rows). Stop is always the first chip while anything runs.
- **Changes vs today:** dark Lumen tokens replace `HUDTheme` (still pure black, no glass); typeset numerals with units; chips replace the grey rounded buttons; level strip becomes the beam; breathing glyph removed.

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
- **First-use permission card (product audit item 7).** A `QNotice` variant shown at the moment an action first needs a permission, never at launch, never two at once: one sentence saying why, one button that opens the right System Settings pane, and "Not now". The action continues by itself once the permission is granted.

| Permission | Asked when | The sentence |
|---|---|---|
| Accessibility | First paste from Clipboard, first "Replace" in Fix my text, first window key | "To paste into the app you are using, macOS needs you to allow qalm under Accessibility. qalm uses it only when you ask for something." |
| Screen Recording | First "Copy text from screen" | "To read text from the screen, allow qalm to see it. It looks only when you ask." |
| Calendar | First time the "Next:" line or a calendar task is wanted | "To show your next event, allow qalm to use Calendar." |
| Claude key | First answer, Fix my text or background task | "This uses Claude. Add your Claude key to turn it on." One field, one "Where do I get a key?" link, one "Add" button; the action that needed it continues by itself. The key goes to the Keychain as today |

  Automation, Reminders, Contacts and folder access are asked by Background tasks at first use, in the same card style (other session).
- **Changes vs today:** one card component, voice rules applied (one sentence plus what to do); permissions move out of first run to first use.

### 5.5 Command bar [Full]

- **Job:** J1, and the one entry point for everything (2.5). Must feel instant, look unmistakably new, and make sense to someone who has never seen it.
- **First-minute content:** placeholder "Search, ask, or tell me what to do"; with no history the body shows the starters of 2.5; the footer band shows at most three capsules: the primary action, "Answer", and "More ⌘K". Advanced keys work as today but are not advertised.
- **One row for a sentence (owner decision 2).** When the text reads as a sentence (four or more words, or ends with a question mark, or starts with a verb the engine recognises), the top hit is the request itself, drawn as the hero plate with the user's words and one capsule, "Go ↩". There is no second row offering to do it in the background and nothing to choose. On Return the bar asks the registered handler what the request is and shows one of two states:
  - **Answer** (a question): the reply streams into the detail plate, as below.
  - **Acknowledgement** (something to do): the body collapses to a single plate with one plain line and a check that draws once, for example "On it. Tidying your screenshots; watch the notch." The bar then closes by itself after 1.2 s, or at once on any key or click. Focus returns to the app the user was in, exactly as when the bar is dismissed today; qalm takes focus at no point. While the handler is deciding (normally well under a second) the field band shows the beam; if it takes longer than 2 s the bar acknowledges with "On it." and closes anyway, and the notch carries the rest.
  - If a task cannot start: the plate says why and what to do ("Add your Claude key to run tasks", with the key card of 5.4), and the bar stays open.
- **The contract (in `QalmCore`, the only thing this branch needs from the task engine):**

```swift
public enum RequestOutcome: Sendable {
    case answer                      // the bar streams an answer in its detail plate
    case started(summary: String)    // one plain line for the acknowledgement; progress follows through ActivityPosting
    case unavailable(reason: String, fix: RequestFix?)
}
@MainActor public protocol RequestHandling: AnyObject {      // RequestAPI.version = 1; additive property on AppContext, default nil
    func handle(_ text: String, context: [RequestContextItem]) async -> RequestOutcome
}
```

  With no handler registered (tasks not set up, or that feature off) every sentence is an Answer. Registering the handler is the one coordinated change in `Sources/QalmAutopilotUI/AutopilotCommandProvider.swift`: it stops offering its own row and registers a `RequestHandling` instead. That edit is made by, or with the agreement of, the Autopilot session; nothing else under `QalmAutopilot*` is touched.
- **Answer in the bar (D6):** an answer streams into the detail plate (same markdown, code block and tool chip parts as the chat, 5.9), with a beam on the plate's top edge while it arrives and one capsule, "Continue in chat". One flag, `claude.answerInBar` (new, additive, default on), switches back to opening the chat panel.
- **Context chips (roadmap 14).** What the user is looking at rides along with the request as chips at the field's leading edge, each removable with Backspace and each passed to the handler marked as untrusted content: **selected text** ("Selected text, 312 characters"; read as in 2.5; when present the four Fix my text rows lead the list), **files selected in Finder** ("3 files"; only when Finder is the app in front and the read needs no new permission), and **the front window's text** (offered as a suggestion row "Use this window", never attached silently). Selected text is built first; the other two follow in the same phase and are the first things cut.
- **Geometry (changes `CommandBarLayout`; its tests are updated in the same PR):**

| Constant | Today | New |
|---|---|---|
| Width | 760 | 800 |
| Field band | 60, 22 pt text | 72, `field` 26 pt, on clear glass |
| Top hit | a normal 40 pt row | a 68 pt hero plate: 44 pt icon, `title` name, kind and path line, primary action as a glass-prominent capsule at the trailing edge |
| Rows | 40, icon 28 | 44, icon 32, radius 10 |
| Detail pane | 440, flat, divider | 360, one plate with `plateEdge`, 10 pt from the list |
| Action bar | 36 | 44 footer band: hints as glass capsules in one container |
| Max body | 420 | 452 (top hit + 8 rows + headers) |
| Radius | 24 | `frame` 26 |

```
░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
░                                                                          ░
░   ⌕   Search apps, files and commands                         ( > cmd )  ░  clear band, 72; 26 pt
░                                                                          ░
░━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━░  beam (glowing) while searching
│ ╔══════════════════════════════════════╗  ┌───────────────────────────┐ │  smoked body
│ ║ ▣▣  Calendar                ( Open ↩ )║  │ preview                   │ │  top hit: selection plate
│ ║ ▣▣  Application · /System/Apps        ║  │                           │ │
│ ╚══════════════════════════════════════╝  │ ───────────────────────── │ │
│  Suggestions                              │ Kind       Application    │ │
│  ▣  Notes                  Application    │ Version    15.0           │ │  detail plate (360)
│  ◧  Window: left half          ⌃ ⌥ ←      │ Last used  Today 14:02    │ │
│  ◒  Keep awake   Until off      (toggle)  │                           │ │
│  ▤  Budget 2027.numbers    ~/Documents    │                           │ │
│                                           └───────────────────────────┘ │
░──────────────────────────────────────────────────────────────────────────░
░   Calendar                        ( Open ↩ ) ( Answer ) ( More ⌘K )      ░  clear band, 44; glass capsules
░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░
```

- **Hierarchy:** the query; then the top hit, which is visibly the thing Return will open; then other rows; then the detail plate. Section headers are `label`, sentence case. A row's trailing accessory is one of: kind word (`label`, tertiary), keycaps, inline control, answer value.
- **Top hit:** the first result (or first suggestion on an empty query) is always drawn as the hero plate. When the selection moves down, the hero plate returns to a plain `plate` and the `selection` treatment glides to the chosen row. This is drawing only: result order, the "Top hit" section and every key are unchanged.
- **Hero answer** (calculator, units, currency, dates): replaces the top hit: result in `numeralL` with its unit, the interpreted input above in `caption`, source and age for currency in `micro`; Return copies and the value sparks.
- **Interactions and keys:** all of `CommandBarKeyMap`, unchanged. Highlight glides (`select` for keys, `glide` for pointer); no stagger. The detail plate appears after the existing 120 ms dwell with `settle`; under 720 pt of available width it is hidden, as today. A typed prefix shows as a chip at the field's trailing edge; the always-on prefix strip is removed (it is in the cheat sheet).
- **States:** empty query: top hit plus Suggestions (frecency, 5 in all). No results: the "Ask Claude" row as the top hit with "No matches" as its section header. Loading: the beam under the field band, only when a provider is still running after 150 ms. Provider error: one row with a caution glyph and the cause. Toasts in the footer band's leading slot. Emoji grid tiles use `selection`; the inline slider is the compact `QLevelSlider`. Action panel (Command-K): opaque popover anchored above the "Actions" capsule.
- **Changes vs today:** wider and taller field; smoked glass body instead of a grey slab; a hero top hit with its own action capsule; lit plates; glass capsule hints; a glowing beam for search; sentence-case labels and real keycaps.

### 5.6 Windows tool: snap ghost, picker, switcher [Skin; ghost Full]

- **Product audit:** keep the keys and the ghost; the picker, saved layouts and switcher leave the default UI (D5). No re-layout of the picker or switcher is planned; the target layouts below are for a later phase, for users who switch them on.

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

- **Switcher list (720 wide):** `QField` regular on glass; body with `QRow`s: app icon, window title, app name (secondary), trailing chips for display and Space when more than one; sections by app or recency as today. Grid mode: thumbnails in `QCard`s with the selected card edged in `accent`; title under each.
- **Keys:** unchanged, including the local monitor that exists only while the switcher is visible.
- **States:** no windows: `QEmptyState` "No windows match". Screen Recording not granted in grid mode: needs-permission empty state with a button to Settings; list mode keeps working. Accessibility not granted: needs-permission state.
- **Changes vs today:** shared rows, chips and tiles; the ghost becomes accent-tinted with a typeset size.

### 5.7 Quick controls [Not shown to new users (D3); panel re-layout H2 held, not built]

- **Resolved (D3):** a second Control Centre is not needed; "keep awake 1 hour", "mute", "switch to AirPods", "dark mode", "lock" are typed rows in the bar, with the inline level slider and toggle where they help (P4a draws them; P4i trims the provider to these plain rows and removes dimming from the default set). The panel stays in the build, reachable only if switched on under Advanced, with the shared skin. The layout below is kept as the target should the owner ever reverse this; it is not built in this branch.

- **Job:** J6: change sound device, volume, dimming, keep-awake or a system state in one step.
- **Layout:** 360 wide, height follows content, `frameCompact`, `.modules` variant (plates on the smoked body; the system tiles are a glass group in the footer band):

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
- **Changes vs today:** Control Centre-style level sliders; lit plates on smoked glass instead of grey boxes on a white slab; typeset values; system tiles become a merged glass group.

### 5.8 Clipboard timeline [Full]

- **Job:** J3. One of the five visible tools.
- **Default view (D9):** search field, type chips, the list, a preview, and three advertised actions (Paste, Pin, More). Search operators, edit and zoom modes and the single-key shortcuts keep working but are not shown in hints or placeholders; they are listed under "More ⌘K". Pinned items take the role of snippets.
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
- **Interactions and keys:** all of `ClipboardKeyMap`, unchanged. Tab and Shift-Tab move across filter chips. Hover or selection reveals row actions (pin, delete). Delete shows a `QToast` with Undo (Z) and a 5 s countdown beam.
- **States:** empty history: "Nothing copied yet. Copy something and it appears here." No results: "No clips match" plus the active operators as removable chips. Locked or paused monitor: a status line under the chips. Caps reached: toast (existing rule). Edit and zoom views replace the detail pane under `settle`.
- **Changes vs today:** filter chips with counts; one row component; meta as a typeset table; undo countdown visible.

### 5.9 Claude chat [Full]

- **Product audit:** a second chat app loses to the first-party one; the answer belongs in the bar (D6). The chat panel is therefore the continuation ("Continue in chat") and the fallback, not a front door: it is not a starter, and its own shortcut is unbound for new users (D6). Its transcript parts are shared with the bar's answer plate, so the work is not wasted under either answer. The chat's own tools (write clipboard, create note, read telemetry) are to merge into Background tasks later; no new tool UI is built here.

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
  - Streaming: text appears as it arrives; a `QStatusPill` ("working 0:04") sits above the prompt bar; send becomes stop; a beam runs on the prompt bar's top edge.
  - Cut off or failed: a status line with the cause and "Retry".
  - Usage popover: opaque popover with a four-row `Grid` (input, output, cache, cost) in `data` type.
- **Changes vs today:** prompt bar and header float on glass; tool cards collapse to chips; telemetry tiles become typeset stat tiles with state glyphs; the blue default accent and focus-ring-as-border are gone.

### 5.10 Fix my text (selection popover) [Full]

- **Job:** J4: improve or explain the text selected in any app, and put the result back. A headline tool: the diff view and the one-key flow are where qalm is ahead of Apple Writing Tools.
- **Actions, in this order:** Fix grammar, Rewrite, Summarise, Explain (number keys 1 to 4); anything else goes in the prompt field.
- **Layout:** 440 wide, 196 to 460 high, `frameCompact`, placed near the pointer.

```
░┌──────────────────────────────────────────────┐░   choosing
░│ "Glass frames, paper holds. Liquid Glass…"   │░   the selection, 2 lines, secondary
░└──────────────────────────────────────────────┘░
░ (✓ Fix grammar 1)(✎ Rewrite 2)(≡ Summarise 3)(? Explain 4)      ░  QSelectionToolbar
░ ( Ask about this…                          ↑ ) ░

░┌──────────────────────────────────────────────┐░   result
░│ (changes | result)                            │░   QDiffView
░│ Glass frames the controls; paper holds the…   │░
░└──────────────────────────────────────────────┘░
░  Replace ↩    Copy ⌘C    Retry ⌘R    esc        ░
```

- **Interactions:** number keys pick an action; typing goes to the prompt; Return replaces the selection in the target app (existing AX path, target app re-activated as today); Command-C copies.
- **States:** working: the selection card shows a beam and the status pill; no selection readable: "No selected text found. Copy it first, then press the shortcut." with the copy-fallback setting link; failure: status line with cause; long result scrolls inside the plate.
- **Changes vs today:** action chips with number keys replace the plain list; diff styling no longer relies on colour alone.

### 5.11 Plan & time [Skin]

- **Product audit:** people type "timer 20"; they do not open a dial. Timers are a bar command and a notch activity; the next meeting is one line in the empty bar. The panel, stopwatch and focus sessions are not shown to new users (D4); no re-layout is planned in this branch.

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

- **Hierarchy:** the dial's numeral (`numeralXL`) is the one hero; the ring is 8 pt accent on a `line` track with no minute numbers around it (ticks only at 5-minute marks); rows carry a 16 pt `QRing` each.
- **States:** no timers: the dial shows the setter with the placeholder duration; Schedule without Calendar permission: needs-permission empty state (opt-in, working "no"); focus running: ring plus "focus" label and the session count.
- **Interactions:** unchanged. Sweep layers keep `WindowActivity` gating, now through `qSurfaceVisible`.
- **Changes vs today:** quieter dial (numbers round the face removed), typeset numerals, shared rows, segmented control as glass in the header band.

### 5.12 Trackpad scale [Skin]

- **Job:** J12.
- **Target layout (580 x 520):** header on glass with `QSegmented` for modes (check, calibrate, sensor, history, about). Body: hero card (grams in `numeralXL`, unit `g`, state word and state glyph: "stable"), stability shown as a 96 pt `QGauge` beside it, confidence as a `QLevelBar` with ticks, then the pad diagram in a `QWell`. Inspector stays a separate 280-wide popover built from `QTable`.
- **States:** no contact (numeral is an en dash, hint "Rest the object on the trackpad"), over range (warning status line), relative fallback (caution line, "relative only"), calibrating (wizard steps as `QTaskRow`s), paused after 3 minutes (button "Resume").
- **Changes vs today:** one hero; shared gauge and bar; honest-limits copy unchanged.

### 5.13 Mac health: answer in the bar [Full, P4h]; dashboard overview [Full, P4c]; other pages, spec card, network test [Skin]

- **Resolved (D1):** the dashboard stays as part of Instruments, hidden for a new user and restored in one step (2.9). Two things are built:
  - **The Mac health answer (roadmap 22, P4h, engineer A).** Typing "Mac health", "why is my Mac warm", "why is my Mac slow" or "battery" shows one answer plate in the bar: a plain sentence as the title ("Your Mac is fine", "Your Mac is warm: Safari is working hard", "Battery is low: about 38 min left"), then at most four `QStatTile`s (Battery, Chip temperature, Memory in use, Free space) from documented readings in `QalmCore/Sensors` only, sampled while the plate is on screen and never otherwise. One capsule: "Open Mac health" when Instruments are shown, "Show instruments" when they are hidden. It works whether or not Instruments are hidden.
  - **The overview restyle below (P4c, engineer B).** Its header band's "More" menu carries "Hide instruments".
- **Job:** J8. Shown to users as "Mac health" (2.7).
- **Plain first line:** the header band opens with a sentence, not a status code: "Your Mac is fine", "Your Mac is warm: Safari is working hard", "Battery is low: about 38 min left". Tiles use the plain labels of 2.7. "More detail" in the sidebar reveals the 12 further pages; a new user sees Overview only.
- **Layout (1040 x 680 default, min 760 x 480):**

```
░ Telemetry  ● System normal          ( Instruments | Table )  ( ⌕ Filter )  ( ⏸ ) ( ⇪ ) ░  clear band: glass segmented, glass buttons
│ Overview  ▌ ╔ Power ═══════════════════════════════════╗ ┌ CPU ──────────┐│ Inspector    │
│ Power    ∿  ║  8.31 W          30 W adapter ▸ 83 %     ║ │  ◜◝  26 %     ││ CPU load     │
│ Thermal  ∿  ║  ∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿∿●     ║ │  P 2.57 GHz   ││ 26 %         │
│ Compute  ∿  ╚══════════════════════════════════════════╝ └───────────────┘│ Source · 1 Hz│
│ Memory   ∿  ┌ GPU ─────────┐ ┌ Memory ──────┐ ┌ Thermal ─────┐ ┌ Battery ┐│ Age 0.4 s    │
│ Storage     │ ◜◝  14 %     │ │ ◜◝  49 %     │ │ ◜◝ 44.7 °C   │ │ 83 %    ││ Thresholds   │
│ ...         │ ∿∿∿∿∿∿∿●     │ │ ∿∿∿∿∿∿∿●     │ │ ∿∿∿∿∿∿●      │ │ ▬▬▬▬▬▭  ││ ┌ chart ───┐ │
│ (sidebar    └──────────────┘ └──────────────┘ └──────────────┘ └─────────┘│ └──────────┘ │
│  column)    ┌ Network ─────────────────────┐ ┌ Storage ─────────────────┐ │              │
░ MacBook Air · M4 · up 3 d 04:12 · 91 metrics          Page ⌘1-9   Detail ↩   Copy ⌘C   ░  clear band
```

- **Overview bento (in scope):** a 4-column grid of plates. The power plate spans two columns and is the hero: system power in `numeralL`, the adapter-to-battery flow as one typeset line, and a wide sparkline whose live end is lit. Every other tile is a `QStatTile` (tall) with a 44 pt `QGauge` beside its `numeralM` value where the metric is bounded (CPU, GPU, memory, thermal) or a `QLevelBar` (battery, storage), and a sparkline along the bottom. Tiles appear with the one permitted `stagger`.
- **Hierarchy:** three depths: glance (tile value), look (hover shows range and state), study (inspector column, 300 pt, a plate with a `QWell` chart).
- **Sidebar (in scope):** `QSidebarNav` as a column of the body with a gliding selection; each row keeps its tiny trend.
- **States:** sensor unavailable: tile absent and listed under "Not readable on this Mac"; stale: value in tertiary with its age; frozen or scrubbing: a caution chip "Frozen 14:06" in the header band; threshold crossed: the value takes the state colour with its shape glyph and the tile sparks once.
- **Not in this branch:** the other 12 pages, table mode, the instrument kit beyond what the overview uses, the spec card and the network test. They keep the bridge skin and the new chrome; targets: same plates and tiles, `QTable` for table mode, opaque `plateSolid` for the exported spec card, a determinate beam per network test phase (which also removes that view's spinner).
- **Changes vs today:** smoked glass with lit plates instead of flat grey cards; a hero power plate; compact gauges with typeset numerals and lit sparklines in every tile instead of four large arc gauges; glass controls in the header band; no legacy `HUD*` tokens in the overview.

### 5.14 Autopilot task panel [Follow-up, other owner]

- **Ownership:** another session owns `Sources/QalmAutopilot*`. This branch makes no edits there; these panels still change colour, type and chrome through the bridge and `QPanelHost`. The layout below is the target for that session, built from existing kit parts so nothing new is invented: `QTaskRow`, `QApprovalCard`, `QStatusPill`, `QChip`, `QDisclosure`, and `QTable` (added in P7). The same parts cover the other surfaces in `docs/AUTOPILOT-V3-PRD.md` section 9: history and replay timeline (`QTable` plus `QTaskRow`), schedules and skills (`QRow` lists with `QToggle`), takeover and hand-back (`QStatusPill` plus `QNotice`), and the Autopilot settings pane (grouped `Form` with kit rows).
- **Simplified target (product audit items 10, 11; this is tool 5, "Background tasks").** A mainstream user needs one card and a receipt, not a task manager: (1) before: nothing for ordinary requests, which simply start (owner decision 2); a card, "Here is what I will do", with "Show me first", "Go" and "Cancel", appears only when the task will send, buy or delete something, or when the user asked to see it first; (2) during: the notch shows progress and "needs you"; a "Your turn" card appears only for sign-in, payment or a puzzle; (3) after: one receipt card in plain words ("Moved 42 screenshots into 3 folders") with **Undo**. Cost and token clocks, the step log and the three-group list are under "More". Safety is three plain choices under "How often to ask me": ask before anything is sent, bought or deleted (default); ask before every step; ask only for payments. Grants ("Always allow this"), budgets, price table and app access are Advanced. The fuller layout below remains the "More" view.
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
- **States:** no tasks: empty state with the command bar hint ("Type Autopilot in the command bar"); running: status pill with elapsed, cost and tokens on the 1 Hz clock while visible; waiting: two sparks once and the approval card focused; finished: result card with receipt lines and Undo where the tool supports it; failed or stopped: status line and the last step expanded.
- **Changes vs today (when its owner does the work):** steps become task rows with metrics; requests become approval cards; one status pill; no `HUDTheme` use and no spinners.

### 5.15 Autopilot quiet panels: plan card, request, first run, grant sheet [Follow-up, other owner]

- **Job:** J9 and J13: approve a plan or request without the panel taking the keyboard; understand what leaves the Mac; grant access deliberately.
- **Layout:** `frameCompact` panels shown with `orderFrontRegardless`, never key until clicked (unchanged). Plan card 520 x 520: title, numbered `QTaskRow`s (pending), estimated cost numeral, autonomy level chip, "Run" primary and "Edit" quiet. Request 480 x 440: one `QApprovalCard` with pager. First run 480 x 400: three plain statements with symbols (what is sent, what is never sent, how to stop) and one primary button. Grant body: the app or folder, the access level as a `QSegmented`, the duration, and the exact consequence sentence.
- **States:** expired request (collapses to a receipt), several queued (pager), screenshots disabled by setting (statement shown).
- **Changes vs today:** shared approval card and task rows; identical wording and button order across all four.

### 5.16 Capture tools: OCR overlay, colour picker, snippets [Skin]

- **Product audit:** "Copy text from screen" stays as one bar command with the result on the clipboard; the colour picker leaves the default product (D10); snippets fold into pinned clipboard items (D8).

- **Job:** J10.
- **OCR overlay:** full-screen frozen frame as today; the selection rectangle uses the ghost style (accent 16% fill, 1.5 pt stroke) with a size capsule; the instruction is one glass capsule at the top centre ("Drag to select text · esc to cancel"). Result goes to the clipboard with an Island capture activity or a toast.
- **Colour picker:** the system `NSColorSampler` loupe (no qalm UI); the result appears as a clipboard colour item (5.8) and an Island peek showing the swatch and hex in `value` type.
- **Snippets:** rows in the command bar (5.5) with the expansion preview in the detail pane; the editor is in Settings.
- **States:** Screen Recording not granted: a notice with a button to Settings; nothing recognised: toast "No text found".
- **Changes vs today:** shared selection rectangle and capsule.

### 5.17 Automations (in Settings) [Skin]

- **Product audit:** mainstream users will not author trigger rules; "every Monday..." becomes a background task. The pane moves under Advanced and is off by default (D11); no re-layout is planned.

- **Job:** J11.
- **Target layout:** a Settings pane. Rules as `QCard` rows: a sentence built from chips, "when (lid closes) then (mute output)", a `QToggle`, last run time and result glyph. Editor: three stacked cards (when, only if, then), each a list of chips with a "+" menu; a live sentence preview at the top; a "Test" secondary button. Templates as a grid of `QCard`s. Run log as a `QTable`.
- **States:** no rules: empty state with "Start from a template"; untrusted rule: caution status line with "Review"; paused: header chip "paused".
- **Changes vs today:** removes `HUDTheme` use; rules read as sentences.

### 5.18 Settings window [Shell regrouping and two new sections Full; existing panes Skin]

- **Job:** J13.
- **Layout:** unchanged normal `NSWindow` (the one intentional activation path), 820 x 580, `NavigationSplitView`. Background `base`; panes are `Form` with `.formStyle(.grouped)` restyled with kit rows; standard controls throughout.
- **Sidebar: four panes plus Advanced** (product audit 4.5). **General** (open at login, appearance: theme swatches and light or dark, haptics). **Shortcut** (the one shortcut with "Change", Clipboard's shortcut, and "All shortcuts" under More options). **Privacy & permissions** (each permission with its one-line why and state; what is sent to Claude; clipboard exclusions; data folder and complete removal). **Tasks** (the existing Autopilot pane shown under this name; its simplification to "How often to ask me" is the other session's work). A collapsed **Advanced** group holds every other existing pane unchanged (Claude key and model, Clipboard, Windows, Notch, Timers, Copy text from screen, Day ring, Mac health, Menu bar stats, Sound and display, Automations, Extra sensors, Scale) minus any hidden by a confirmed decision in 2.8, then About. Building this is a regrouping of existing panes in the shell, not a rewrite of them.
- **Appearance (inside General) [Full]:** theme (three swatches labelled Violet, Sage, Match macOS), appearance (follow the system, always dark, always light), haptics (moved from General).
- **Day ring pane [Full]:** section 6.10 (under Advanced).
- **States:** permission rows show the state glyph with granted, not granted or not asked, and one button; a feature that is off shows its pane with the toggle and a one-line description only.
- **About:** `QMark`, version, data folder, complete-removal instructions, and the Acknowledgements list (section 13).
- **Changes vs today:** grouped sidebar; two new panes; all panes on one row style. Per-pane re-layout of existing feature panes is follow-up work.

### 5.19 First run [Full, small: P4g]

- **Job:** J13, measured by the first-minute test (1.5). Three screens, no permission prompts, no key, no settings (product audit 4.3).
- **Layout (normal window, 520 x 400, `Sources/qalm/OnboardingView.swift`):**

```
┌──────────────────────────────────────────────────────┐
│                                                      │
│     Press  ( ⌃ ) ( ⌥ ) ( Space )                     │  display type; large keycaps
│                                                      │
│     Tell your Mac what you need.                     │  body, secondary
│                                                      │
│     ● ○ ○                                  Change    │  "Change" opens the shortcut recorder
└──────────────────────────────────────────────────────┘
```

| Screen | Shows | Completes when |
|---|---|---|
| 1 Press the key | Only the shortcut and one line. Pressing it opens the real bar over the window. "Change" lets the user pick another key, checked by the existing conflict detector | The bar has opened once |
| 2 Try one thing | The bar is open with three chips: "Paste something I copied earlier", "Fix the grammar in this sentence" (sample text supplied), and "Set a timer for 5 minutes". When background tasks are set up, the third chip is "Tidy the screenshots on my Desktop" instead | One chip has been run, or the bar is closed |
| 3 Done | "qalm lives in the menu bar and around the notch. It asks before anything is sent or deleted." One switch: Open at login. One button: Done | Done |

- **What left first run:** the Accessibility, Screen Recording and key steps, the shortcut list, the "Your cockpit" step, the day ring. Each permission is asked by a first-use card (5.4).
- **The key (owner decision 3):** first run never asks for it. The "Fix the grammar" chip, like any feature that needs Claude, shows the one-step "Add your Claude key" card (5.4) the first time; paste, timer and search need nothing, and the first-minute test counts any of them as success.
- **States:** closing by any route completes first run (unchanged key `onboardingCompleted`). The window never asks twice.
- **Changes vs today:** seven steps become three screens; nothing is requested; the first thing the user does is use the product.

### 5.20 Cheat sheet [Skin]

- **Product audit:** needed only because there are 21 shortcuts; with one taught shortcut it is an Advanced item (D12). No new work.

- **Job:** J13: recall shortcuts.
- **Target layout (520 x 420):** bands and body; two columns of `QRow` compact with keycaps trailing; the arrow cluster as `MiniScreen` tiles; unbound commands in a collapsed `QDisclosure`; a filter `QField` (type to filter).

### 5.21 What's-new notice [deleted] and Diagnostics [Skin]

- **Resolved (D12):** there are no v1 users, so the "what changed" notice is deleted in P3: `Sources/qalm/V2Notice.swift`, its `v2NoticePending` trigger in `AppDelegate` and its tests. The `SurfaceID` list has no entry for it. The target layout line below is void.

- **What's new (640 x 600, was "v2 notice"):** normal window shown only after the user's own first menu open (unchanged): `display` headline and up to 5 rows (symbol, one sentence, optional "Show me"). Reused for this redesign's release, including a row for the desktop element with a "Turn on" button.
- **Diagnostics (DEBUG, 420 x 420):** a plain `Grid` of counters; gains the footprint counters in section 8.4.

### 5.22 Script output panels and live query windows [Skin]

- **Product audit:** developer and inherited features; off for new users (D8). No work beyond the shared skin.

- **Job:** J1: read the result of a script or a live query started from the command bar.
- **Target layout:** bands and body; output in a `QCodeBlock` without height cap (560 x 380); live queries (520 x 420) as a `QSelectionList` with a count in the header and a beam while the query gathers. Exit status as a status line (normal or warning) with duration.

---

## 6. Desktop element: the day lens [Full]

### 6.1 Job and requirement

- **Job:** J5 and J7: when the desktop is in view (between tasks, after Show Desktop, on a second display), see where the day stands and what is next, without opening anything.
- **Owner requirement:** qalm is visible on the desktop itself, with no branding at all, as a single dynamic element.
- **Constraint:** real desktop widgets need a WidgetKit app extension, which needs Xcode. This is an ordinary window at desktop level, owned by the app.

### 6.2 Which single element, and why

Chosen: **the day lens**, a glass disc holding a 24-hour ring (noon at the top, so "now" travels over the top like the sun) with a dot at now, arcs for what is scheduled, and one typeset line in the centre saying how long until the next thing.

| Candidate | Useful at a desktop glance? | Why not chosen |
|---|---|---|
| **Day ring with the next thing and time left** | Yes: "what is next and how long do I have" is the question between tasks; the menu bar clock does not answer it | Chosen |
| System pressure glyph (CPU, memory, heat) | Rarely; the Island, readout and Telemetry cover it | Redundant; irregular sensor wakes; not actionable from a click-through element |
| Battery or power alone | Sometimes | Duplicates the menu bar; kept as one line of the default face on battery |
| Clock digits or date only | No | Duplicates the menu bar clock; therefore never the lens's main content (6.3) |
| Text-only "next up" line | Yes | Small text on arbitrary wallpaper is hardest to keep legible; kept as the centre line |
| Now playing | Sometimes | The Island owns it; changes too often for a minute cadence |
| Weather | Yes | Needs network and location; outside qalm's rules |

### 6.3 Faces and content

The host always has a face. There are two, and exactly one rule for which shows:

- **Default face (`DayFace`, in the host, `QalmCore`)**: uses only data qalm already owns without any permission: the clock, the user's day-end time and the power state.
- **Day lens face (`DayLensFace`, in `QalmTime`)**: registered while Plan & time is running; it adds qalm timers, focus blocks and, with Calendar access, events. When Plan & time is off or stops, the host returns to the default face. The lens never disappears because another feature is off.

Centre content, first match wins. Lines: 1 = `label`, 2 = numeral with unit, 3 = `label`.

| # | Face | Condition | Line 1 / 2 / 3 | Ring extra |
|---|---|---|---|---|
| 1 | Day lens | A qalm timer or focus block is running | Timer name or "Focus" / remaining "24 min" (under a minute: "<1 min"; never seconds) / "until 15:30" | Accent arc from now to its end |
| 2 | Day lens | A calendar event is in progress | "Now" / "18 min" left / title, or "until 15:00" when titles are off | That event's arc in accent |
| 3 | Day lens | The next event today starts within 10 h | "Next" / "12 min" or "1 h 20" / title, or "at 14:30" when titles are off | That event's arc in accent |
| 4 | Both | On battery with a time estimate under 3 h | "Battery" / "1 h 40" / "82% left" | None |
| 5 | Both | Before the day-end time (`desktop.dayEnd`, default 18:00) | "Today" / "3 h 20" / "until 18:00" (Day lens adds "· 1 h 30 focus" when today's focus total is above zero) | Accent arc from now to day end |
| 6 | Both | After day end | "Tomorrow" / the next morning's first qalm timer or event time if known, else the weekday / date | None |

Rows 4 to 6 are the default face; none of them is a clock or a bare date during the working day. All-day events are skipped; declined events are already filtered by `TimeServices`. Events come from all calendars the user has in macOS Calendar (qalm has no calendar picker; adding one is out of scope).

Durations are formatted with `Duration.formatted(.units(allowed: [.hours, .minutes], width: .narrow))` in the user's locale, never by string concatenation.

No wordmark, no logo, no "qalm" text, no tooltip.

### 6.4 Anatomy

Drawn at a reference diameter of 160 pt; everything scales by `diameter / 160` (text never below 11 pt). One `Canvas` plus three `Text`s.

```
              ╭──────── noon ────────╮
          ╭───╯   ▂▂▂ (event arc)    ╰───╮
        ╭─╯                             ●╰─╮      ● now-dot
       ╱             Next                   ╲
 06 ─ │             12 min                   │ ─ 18
       ╲           at 14:30                 ╱
        ╰─╮                             ╭─╯
          ╰───╮                     ╭───╯
              ╰───── midnight ──────╯
```

| Part | Spec at 160 pt | Colour (solid tokens only, no alpha-blended ink) |
|---|---|---|
| Disc | 160 pt circle: glass plus `lensScrim` | |
| Ring track | Radius 66, 4 pt stroke | `line` |
| Elapsed arc (midnight to now) | 4 pt | `textPrimary` |
| Event arcs | 6 pt, outside edge aligned to the track | Upcoming `textSecondary`; past events are not drawn (the elapsed arc covers them) |
| Next or current arc | 6 pt | `accentGraphic`, with `glow` in dark |
| Now-dot | 10 pt, with a 2 pt gap ring in the scrim colour | `textPrimary` |
| Ticks at 0, 6, 12, 18 h | 1.5 x 5 pt inside the track | `line` |
| Line 1, line 3 | `label` 11 pt; line 3 max 92 pt wide, tail-truncated | `textSecondary` |
| Line 2 | `numeralL` 32 pt with `label` unit ("1 h 20" at 26 pt) | `textPrimary` |

### 6.5 Legibility on any wallpaper

- **Glass disc:** `NSGlassEffectView` style `.regular` through `GlassBackground.make(shape: .circle, bodyScrim: lensScrim)`.
- **Scrim and the math.** `lensScrim` = `base` at 84% (dark) or 86% (light). Worst case ignores the glass: dark over pure white, light over pure black. For `ion` dark: 0.84 x `#0B0D14` + 0.16 x `#FFFFFF` = `#32343A`. For `ion` light: 0.86 x `#F3F4F8` + 0.14 x `#000000` = `#D1D2D5`. Ratios against those:

| Token (role on the lens) | Needs | `ion` dark `#32343A` | `ion` light `#D1D2D5` | `sage` dark / light | `system` dark / light |
|---|---|---|---|---|---|
| `textPrimary` (numeral, elapsed arc, now-dot) | 4.5 | 11.47 | 12.55 | 11.06 / 12.34 | 11.32 / 12.47 |
| `textSecondary` (lines 1 and 3, event arcs) | 4.5 | 7.63 | 7.38 | 7.47 / 7.19 | 7.40 / 7.47 |
| `accentGraphic` (next arc) | 3.0 | 5.60 | 4.94 | 6.27 / 5.36 | derived, at least 3.0 by construction |
| `line` (track, ticks) | 3.0 | 3.92 | 3.27 | 3.83 / 3.29 | 3.69 / 3.44 |

  `LensContrastTests` recomputes this table for every theme and fails below the "needs" column. The opacities are floors.
- **Trade-off, stated plainly:** at 84 to 86% the disc is smoked or frosted rather than clear; the wallpaper shows as colour, not detail. That is the price of guaranteed legibility; it is judged on the `busy` backdrop render and on device.
- **Reduce Transparency or Increase Contrast:** opaque `base` disc with a 1 pt `line` edge.

### 6.6 Window

`DesktopPanel: NSPanel` in `Sources/QalmCore/UI/Desktop/` (the only place desktop-level windows may be created; isolation rule, 9.2).

| Property | Value | Why |
|---|---|---|
| Style | `[.borderless, .nonactivatingPanel]`; `canBecomeKey` and `canBecomeMain` false | Never takes focus |
| Level | `CGWindowLevelForKey(.desktopWindow) + 1` | Above the wallpaper, below desktop icons and every app window |
| Mouse | `ignoresMouseEvents = true` always, except in positioning mode (6.9) | Clicks reach Finder's desktop: reveal-desktop clicks, icon drags and context menus work as if the lens were absent |
| Collection behaviour | `[.canJoinAllSpaces, .stationary, .ignoresCycle]`, and deliberately not `.fullScreenAuxiliary` | On every desktop Space; does not slide with Spaces or tile in Mission Control or Exposé; not in window cycling. It is absent from full-screen Spaces because it is at desktop level and lacks `.fullScreenAuxiliary` |
| Other | `isExcludedFromWindowsMenu = true`, `hidesOnDeactivate = false`, `hasShadow = false`, `isOpaque = false`, clear background, `animationBehavior = .none`, `isReleasedWhenClosed = false` | Invisible to window management |
| Capture | `sharingType = .none` unless `desktop.showInCaptures` is on (default off) | Best effort only: some capture paths ignore it, which is why titles default to off (6.10) |
| Accessibility | One static AX element: "Day lens. Next: 12 minutes, at 14:30." | No interaction needed; the same facts are in Plan & time |

### 6.7 Placement, sizing, displays

- **Size:** S, M (default), L = 13%, 17%, 22% of the shorter side of the display's `visibleFrame`, clamped to 120...280 pt, rounded to 4 pt. On the reference 13-inch Air (visible height about 900 pt) M is about 152 pt. Size S drops line 3 before any text would go under 11 pt.
- **Default position:** bottom-left of the `visibleFrame`, inset 48 pt (icons fill from the top-right, Apple's widgets usually sit top-left, the Dock is excluded by `visibleFrame`). If Stage Manager is on (read-only read of `com.apple.WindowManager` `GloballyEnabled`; any failure means "off"), the default is bottom-right, because the Stage Manager strip uses the left edge.
- **Stored position:** a unit point within the `visibleFrame` per display, keyed by `CGDisplayCreateUUIDFromDisplayID`. Always clamped fully inside the `visibleFrame`.
- **Displays:** "Show on": menu-bar display (default; `NSScreen.screens.first`, never `NSScreen.main`, which follows the key window), all displays, or a named display. One panel per shown display; rebuilt on `NSApplication.didChangeScreenParametersNotification`.

### 6.8 Update cadence and idle cost

Event-driven, with one coarse one-shot timer. Nothing below one minute ever happens.

| Trigger | Action |
|---|---|
| One-shot timer to the next wall-clock minute (leeway 5 s) when line 2 shows under 60 min; to the next 5-minute mark otherwise and always in Low Power Mode | Redraw; reschedule |
| `EKEventStoreChanged` (through `CalendarProviding.observeChanges`), debounced 2 s | Refetch today's events once (at most 50 kept); redraw |
| qalm timer or focus block starts, changes or ends; power source changes | Redraw; reschedule |
| `NSCalendarDayChanged`, `NSSystemClockDidChange`, time zone change, wake | Refetch; redraw; reschedule |
| `occlusionState` loses `.visible`, screen locked, display asleep, session resigned, setting off | Cancel the timer; do nothing until visible again |
| Becomes visible again | Redraw immediately; reschedule |

- The now-dot moves about 0.3 pt a minute, so the ring is never animated. Line 2 uses `contentTransition(.numericText(countsDown: true))`, one shot per change, skipped under Reduce Motion.
- EventKit is never queried on a tick.
- Budgets (section 8): at most 1 wake a minute while visible and 0 while hidden; zero cost when the setting is off (no window, no observers).
- Assumes a still wallpaper. With a video or live wallpaper the window server recomposites the glass whenever the wallpaper changes (12.1); Reduce Transparency removes that cost.

### 6.9 Positioning without ever taking clicks in normal use

One route only: **Settings > Desktop**. (The command bar row "Move desktop element" just opens that pane with positioning switched on.)

- **The position pad.** The pane has a focusable control, a 3 x 3 grid drawn as a miniature display. It is the accessible route and the keyboard route: with the pad focused, arrows nudge the lens 8 pt (Shift: 1 pt), keys 1 to 9 jump to the nine anchors, Return finishes, Esc reverts. Arrow keys belong to the pad only while it has focus, so they never fight other form controls.
- **Drag.** Switching on "Reposition" puts the panel in positioning mode: `ignoresMouseEvents = false`, level `.floating`, a dashed 1.5 pt accent outline and a hint capsule ("Drag to move"). The panel's content view returns true from `acceptsFirstMouse(for:)` and starts `window.performDrag(with:)` in `mouseDown`, so it drags without ever becoming key. On drag end (`windowDidMove`, settled for one run-loop turn) the position is clamped to the `visibleFrame` and snaps to an anchor only if it was released within 12 pt of one; keyboard nudges never snap.
- **Exit:** the "Done" button, Return or Esc in the pad, switching pane, closing Settings, or 60 s without input (one-shot). On exit: `ignoresMouseEvents = true`, level back to desktop, position saved.
- **Guarantee (tested):** `ignoresMouseEvents` is true whenever the mode is not `.positioning`; the mode cannot outlive the Desktop pane or 60 s of inactivity; nothing but the pane can start it.

### 6.10 Settings > Advanced > Day ring

| Control | Key (new, additive) | Default |
|---|---|---|
| Show the day ring on the desktop | `desktop.enabled` | off |
| Show on (menu-bar display, all, a display) | `desktop.display` | `menubar` |
| Size (S, M, L) | `desktop.size` | `m` |
| Position pad, "Reposition", "Reset" | `desktop.position.<displayUUID>` | by rule in 6.7 |
| Day ends at | `desktop.dayEnd` | 18:00 |
| Show event titles | `desktop.showTitles` | **off** (start times are shown instead) |
| Show in screenshots and screen sharing (under "More options") | `desktop.showInCaptures` | off |
| Calendar access row (shared with Plan & time) | existing permission flow | not asked until the user asks for events |

Under "Show event titles" the pane says: "Titles appear on your desktop. Hiding the lens from screen sharing is not reliable on every Mac, so leave this off if you share your screen." The pane shows a live miniature of the lens. If Plan & time is off it says: "Turn on Plan & time to add timers, focus and events."

### 6.11 Code placement and the face seam

- `Sources/QalmCore/UI/Desktop/`: `DesktopPanel`, `DesktopHost` (displays, visibility, scheduling, positioning mode, face registry), `DesktopScheduler` (pure, clock-injected), `DayFace` (the default face), `DayRingView` (the shared ring drawing) and the versioned protocol:

```swift
@MainActor public protocol DesktopFace: AnyObject {     // DesktopFaceAPI.version = 1
    var id: String { get }
    func nextRefresh(after now: Date, lowPower: Bool) -> Date   // host clamps to 60 s or later
    func makeView(diameter: CGFloat) -> AnyView
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken   // public in QalmCore
}
```

- The host is owned by the shell (`Sources/qalm`), created when `desktop.enabled` turns on and torn down when it turns off (C8), independent of any feature.
- `Sources/QalmTime/Desktop/DayLensFace.swift`: `TimeFeature.start()` calls `context.desktop.register(face)`; `stop()` unregisters it and the host shows `DayFace` again. `AppContext` gains one additive property, `desktop: any DesktopFaceRegistering` (default no-op), set by the shell like `navigator`.
- One face at a time; the "single element" rule lives in the host.

### 6.12 The day ring against the product bar

| Test | Verdict | Why |
|---|---|---|
| Broad | Partly | Everyone has a day; fewer people look at their desktop or keep a calendar in macOS |
| Real problem | Yes, mild | "How long until my next thing" is a real question; nobody is blocked without it |
| Understood without explanation | The centre line yes, the ring no | "Next, 12 min, at 14:30" and "Today, 3 h 20, until 18:00" read by themselves. A 24-hour ring with noon at the top does not explain itself |
| Premier | Yes | No comparable product puts a calm, branding-free, zero-cost element on the desktop |

**Decisions that follow.** (1) It stays opt-in and off by default, is not part of first run, and lives under Settings > Advanced as "Day ring". (2) The centre line must carry the whole meaning: the ring is supporting art, and the lens passes its check if a person can read the centre line and say what it means. (3) The first time it is switched on, one notice explains the ring in a sentence: "The ring is your day. The dot is now. The number is the time until your next thing." (4) Its pane shows four controls (on or off, display, size, position); day-end time, titles and capture visibility are under "More options". (5) Owner check in P5: show the ring to someone unprepared; if they cannot say what the centre line means within ten seconds, the centre copy is reworded before release; if the ring itself confuses, question 2 in 12.2 (a simpler waking-hours ring) is taken.

---

## 7. Accessibility and localisation

### 7.1 Accessibility

| Area | Requirement | Checked by |
|---|---|---|
| Contrast on token surfaces | Text 4.5:1, meaning-carrying graphics 3:1, every theme, both appearances, worst-case backdrop (3.2.4, 6.5) | `ThemeContrastTests`, `LensContrastTests` (always on) |
| Text on clear glass bands | System vibrant styles, 11 pt medium or heavier; not computable offscreen | On-device RELEASE-CHECK over three wallpapers; Increase Contrast makes bands opaque |
| Colour independence | State = shape plus word; series 2 dashed; diff uses strike and underline; selection has an edge, not only a tint | `StateGlyphTests` (greyscale) |
| Reduce Motion | Every token becomes `fade`; no spark, roll, stagger or scale | `ReduceMotionTests` |
| Reduce Transparency, Increase Contrast | Opaque `base`, `line` edges, tertiary becomes secondary, no glow, 3 pt focus ring (3.5) | Render variants; `QRenderingTests` |
| Differentiate Without Colour | Already met by shape glyphs; the menu bar readout gains a glyph | Render variant |
| Keyboard | Every action reachable without the pointer; focus ring 2 pt `accent`, offset 2; Esc unwinds one level | Key-map tests; manual pass |
| VoiceOver | One element per instrument (label, value, unit, state); decorative layers hidden; live regions polite and rate-limited | Component tests assert labels |
| Pointer targets | Minimum 24 x 24 pt hit area | Component tests |
| Text size | Settings, onboarding and the Claude transcript follow the system text size up to 1.5x | Render at 1.5x |
| Non-activating panels | Operable with Full Keyboard Access and VoiceOver; focus never taken without the user's hotkey | `FloatingPanelChromeTests` |

### 7.2 Localisation

- Strings stay in code (no resource bundles). Every new or changed UI string goes through one new helper, `QStrings` (`Sources/QalmCore/UI/Kit/Tokens/QStrings.swift`: static functions returning `String(localized:)` values with a key and comment), so a later catalogue is mechanical. English only in this release.
- Layout must survive 40% longer strings: no fixed-width text containers except numerals; chips and buttons grow; rows truncate the subtitle before the title; the lens truncates line 3.
- Numbers, dates, durations and units use `FormatStyle` with the user's locale, through `QFormat`.
- Right-to-left: rows, chips and bars mirror via layout direction; rings, gauges, the day lens and sparklines (time flows left to right) do not.

---

## 8. Performance and footprint budgets

All budgets in `docs/V2-SPEC.md` section 12 stand. Every test below runs in the normal `scripts/test.sh` run and in CI unless marked "render run" or "manual".

### 8.1 Budgets

| # | Budget | How it is tested |
|---|---|---|
| B1 | Idle (no qalm window visible, lens off): unchanged from today: under 0.5% CPU, under 165 MB resident, no timer under 5 s | Existing structural tests stay green (always on). The `ps` measurement is a manual RELEASE-CHECK item (11.4) |
| B2 | The kit starts no timers and no observers by itself | `KitIdleTests`: build every kit component offscreen with `qSurfaceVisible = false`; the injected scheduler and clock receive zero requests |
| B3 | No endless animation | `noEndlessAnimationAnywhere` (replaces `noRepeatForeverAnywhere`, scans all of `Sources/`, comment lines ignored). Forbidden patterns: `repeatForever`; `TimelineView(.animation`; `.repeatCount(.infinity`; `repeatCount = .infinity`; `.repeating` without a count; `.symbolEffect(` on the same statement as `isActive:` for pulse, variableColor, breathe, rotate, wiggle or bounce; `ProgressView()` and `ProgressView {` without `value:`. A checked-in allow-list `Tests/QalmCoreTests/EndlessAnimationAllowList.txt` (path:line pattern, reason) starts with today's uses in files this branch does not rewrite: `QalmTelemetry/Views/PanelCards.swift` (network test spinner) and any in Autopilot targets. The P4 surfaces must remove theirs: `QalmClaude/Chat/ChatHeader.swift` (spinner and `variableColor`), `Chat/MessageViews.swift`, `Chat/ToolCardView.swift`, `QalmClipboard/Previews/ImagePreview.swift`. The list is empty by P10 |
| B4 | Periodic view drivers: only `TimelineView(.periodic` at 1 s or slower and `TimelineView(.everyMinute)`, behind `qSurfaceVisible` | `timelineAllowList` test: every `TimelineView(` in `Sources/` must appear in `Tests/QalmCoreTests/TimelineAllowList.txt` with its interval. Initial entries: `QalmTime/UI/StopwatchFace.swift` (`.everyMinute`), `QalmTime/UI/ScheduleTab.swift` (`.everyMinute`), `qalm/Diagnostics.swift` (`.periodic`, DEBUG only, exempt from the visibility gate), plus the kit's shared clock. `SurfaceVisibilityTests` checks the kit clock stops when the window is occluded, hidden or the screen sleeps (fake notifications) |
| B5 | Glass: 1 frame, at most 2 containers, at most 8 depth-1 shapes per surface; no glass over body, plate, well or popover; no glass inside depth-1 glass (3.5) | `GlassBudgetTests`: lays out each registered surface in an offscreen `NSHostingView` (no PNG, no render directory needed) and reads a `QGlassCensus` preference key that every `QGlass` contributes to (depth, container id, parent kind). `glassOnlyThroughQGlass` scans `Sources/` for the four glass API names outside the two allowed files |
| B6 | Command bar: `surfaceIn` never delays typing | `CommandBarAppearTests`: the field is the panel's first responder when `show()` returns |
| B7 | Panel trees are released on close | Existing per-feature tests; new `PanelHostTests.contentIsReleasedOnClose` (weak reference) |
| B8 | Day lens: at most 1 wake per minute while visible, 0 when occluded, locked, asleep or off; EventKit never queried on a tick | `DesktopSchedulerTests` with an injected clock: `ticksAlignToTheMinute`, `fiveMinuteCadenceWhenNoCountdown`, `noTimerWhileOccluded`, `noTimerWhileLockedOrAsleep`, `offMeansNoWindowsNoObservers`, `tickDoesNotFetchEvents` |
| B9 | Day lens redraw is cheap | `DayRingViewTests.redrawIsCheap`: 100 offscreen layouts and draws of `DayRingView`, median under 8 ms (one number; runs everywhere because it writes no PNG). Resident memory (at most 4 MB per display) is manual |
| B10 | Sparkline and chart: at most 60 points drawn; redraw only on a new sample while visible | `QSparklineTests` (decimation); existing passive-subscription tests |
| B11 | Each rendered PNG under 300 KB; whole render run under 180 s | Render run only (asserted by the render kit) |
| B12 | Binary size growth under 1.5 MB | Manual: `scripts/build-app.sh` output compared in the P6 PR |

### 8.2 Design rules that keep the budgets

- Glass is composited by the window server; a still panel over a still desktop costs nothing between frames. Nothing animates continuously behind or inside glass. `glow` is a static shadow.
- `Canvas` for rings, sparklines and the lens. No `.drawingGroup()` unless measured.
- One selection highlight per list (moved, not re-created). Lists stay lazy.
- Hover effects only on interactive rows and plates.
- The render kit, its wallpapers and its simulated-glass renderer are test-only code in `QalmRenderKit` and are never linked into the app (3.10).

### 8.3 Contract tests (new or replaced; all always on)

`ThemeContrastTests`, `ThemeSchemaTests` (decode v1, unknown keys ignored, a failing-contrast or malformed theme falls back to the default), `ThemeBridgeTests` (every legacy token forwards to a Lumen token), `KitUsageTests` (a compile-time usage file, `Tests/QalmCoreTests/KitUsage.swift`, constructs every public kit component with its full initialiser labels; a removed or relabelled API breaks the build; `KitSurface.md` beside it is documentation only), `KitRenderSmokeTests` (every component and state lays out non-empty in dark and light), `LegacyTokenUseTests` (no `HUDColor`, `HUDFont`, `NativeMetrics`, `NativeType` outside the bridge files and an allow-list of not-yet-migrated directories that shrinks to empty by P10), `ReduceMotionTests`, `StateGlyphTests`, `QRenderingTests`, `DesktopPanelTests` (level, behaviour flags, `.fullScreenAuxiliary` absent, never key, click-through invariant, positioning timeout), `LensContrastTests`, and per-target `RenderCompletenessTests` (10.2).

### 8.4 Diagnostics counters (DEBUG window)

Live panels, live glass shapes, active timelines, desktop panels, next lens tick, theme id and schema version.

---

## 9. Coexistence compliance

### 9.1 Rule by rule

| Rule | How the redesign honours it | Evidence |
|---|---|---|
| No event taps, no global monitors (C5) | Nothing new listens outside qalm's windows. Lens positioning uses its own window's mouse events and the Settings pane's focused pad. Hover uses tracking areas in qalm's own views | Isolation script, unchanged rules, no new exceptions |
| No system-setting writes (C3, C11) | The UI writes only qalm's `settings.json`. `appearance.mode` sets `NSWindow.appearance` on qalm's own windows. The lens reads the display list, power state, calendar and one Stage Manager preference; it writes nothing | Isolation script (`CFPreferencesSet` stays forbidden) |
| No focus stealing | Panels stay `.nonactivatingPanel`; `QPanelHost` does not change `FloatingPanel` activation; the lens and ghost can never be key. The only activation paths remain Settings, onboarding, what's new and system alerts | `FloatingPanelChromeTests` extended; `DesktopPanelTests.neverKeyNeverMain` |
| Private APIs read-only and only in `QalmSensors` (C4) | Kit, lens and render kit use public AppKit, SwiftUI, EventKit and CoreGraphics only | Isolation script |
| Menu bar clicks never blocked (C13) | Status item and readout stay native with a native `NSMenu`; Island hit area unchanged; no new window at or above the menu bar | `IslandGeometryTests` |
| Desktop clicks never blocked (new, same spirit) | The lens is click-through outside positioning mode, below icons, absent from full-screen Spaces | `DesktopPanelTests.clickThroughUnlessPositioning`, `.positioningEndsAfterSixtySeconds`, `.onlyThePaneStartsPositioning` |
| Add, never replace (C2) | No system UI is replaced or covered | Design review |
| Opt-in permissions with a working "no" (C14) | The lens is useful with no permission (default face); grid switcher, OCR and Schedule keep needs-permission states | Empty-state renders |
| Independent switches, clean stop (C8) | `desktop.enabled` off closes lens windows and observers; Plan & time off only removes its face; theme and mode changes need no restart | `offMeansNoWindowsNoObservers`; `FeatureRunnerTests` |
| Fail visibly (C10) | Every [Full] surface has an explicit failed state | Render completeness (10.2) |
| Agents never get the last word (C16, C17) | `QApprovalCard` shows exact content and never defaults to a destructive option | Claude tests |

### 9.2 Isolation script additions (made by P0 and P5, each with a `--self-test` case, as the script's convention requires)

- `desktopWindow`, `desktopIconWindow` and `kCGDesktop` may appear only under `Sources/QalmCore/UI/Desktop/`.
- `ignoresMouseEvents = false` may appear only in `Sources/QalmCore/UI/Desktop/DesktopHost.swift` and `Sources/QalmIsland/Island/Windows/IslandPanels.swift` (the existing use).
- `import QalmRenderKit` only in test targets (same rule as `QalmAutopilotTestKit`).
- `Sources/QalmCore/UI/Kit/` may not import or name a feature target.
- `com.apple.WindowManager` may be named only in `DesktopHost.swift`, and only with read calls.

---

## 10. Rendering and screenshot plan

### 10.1 Goal and command

One command renders every in-scope surface, in every required theme and variant, to PNG, with no app launch, no Xcode and no permissions.

```
scripts/render.sh                      # wraps: QALM_RENDER_DIR="$PWD/docs/screenshots/redesign" scripts/test.sh --filter Renders, then the manifest check
```

Optional: `QALM_RENDER_ONLY=commandbar,claude` (surface ids), `QALM_RENDER_THEMES=ion`, `QALM_RENDER_VARIANTS=dark,light`. With `QALM_RENDER_DIR` unset the render suites skip, as today. The seven existing variables keep working until P10: `QALM_COMMANDBAR_SNAPSHOTS`, `QALM_ISLAND_SNAPSHOTS`, `QALM_CLAUDE_SNAPSHOTS`, `QALM_SCALE_SNAPSHOTS`, `QALM_TELEMETRY_SNAPSHOTS`, `QALM_TIME_SNAPSHOTS`, `QALM_PREVIEW_DIR`.

### 10.2 The kit

- New test-only target `QalmRenderKit` (`Sources/QalmRenderKit/`, depends on `QalmCore`; not a dependency of the `qalm` executable).
- One technique, the one already used in `Tests/QalmControlTests/ControlSnapshotRenders.swift` and `Tests/QalmScaleTests/TestSupport.swift`: offscreen borderless `NSWindow` + `NSHostingView` + `layoutSubtreeIfNeeded` + a short run-loop spin + `cacheDisplay(in:to:)` at 2x. It draws real AppKit-backed controls. The P0 baseline ports the two `ImageRenderer` suites (`Tests/QalmCoreTests/CommandBarSnapshotRenders.swift`, `HUDPreviewTests.swift`) to it; per-feature offscreen flags and look-alike drawings are deleted as surfaces migrate.
- API:

```swift
public enum Render {
    public static func png<V: View>(_ view: V, id: SurfaceID, state: String, size: CGSize,
                                    themes: [String] = ThemeRegistry.builtInIDs,
                                    variants: Set<Variant> = [.dark, .light],
                                    backdrop: Backdrop = .dusk) throws
}
public enum Variant { case dark, light, increaseContrast, reduceTransparency }
public enum Backdrop { case dusk, noon, busy, flat }   // drawn in code, no image files
```

- `SurfaceID` (in `QalmRenderKit`) is a `CaseIterable` enum of every surface in section 5 plus `desktopLens` and `kit`, each with its owning test target and its required states.
- **Completeness, two mechanisms.** (a) Always on: each feature test target has `RenderCompletenessTests`, which checks that the target's own registration list covers the required states of the `SurfaceID`s it owns (pure data, no rendering). (b) Render run: `scripts/render.sh` ends by comparing the output directory with the full `SurfaceID x state x theme x variant` manifest and fails on a missing file.

### 10.3 Simulating glass

Real glass cannot be captured offscreen. `QalmRenderKit` installs a `QGlassRenderer` through `\.qGlassRenderer` (3.10) that draws: the backdrop cropped to the shape and blurred once (Core Image Gaussian, radius 30), saturation +20%, a 1 pt inner highlight (white 30% at the top fading to 0) and a 0.5 pt outer edge (black 12%). The body scrim, plates and controls are drawn by the real kit on top, so everything that is token-governed is exact; only the clear glass is approximate. Wallpapers are code-drawn: `dusk` (blue to rose), `noon` (bright sky), `busy` (high-contrast stripes and noise), `flat` (grey).

### 10.4 Matrix, and the pairs the owner judges

| Set | Themes | Variants | Backdrops |
|---|---|---|---|
| **Review set:** the after image of each pair below | `ion`, `sage`, `system` | dark, light | dusk |
| Every [Full] surface, every state | default theme | dark, light | dusk |
| Every [Full] surface, main state | default theme | increase contrast, reduce transparency (dark) | dusk |
| Every [Skin] surface registered in this branch, main state | default theme | dark, light | dusk |
| Component kit sheets | all three | dark, light, increase contrast | flat |
| Desktop lens: every row of 6.3, sizes S, M, L | all three | dark, light, reduce transparency | dusk, noon, busy |

Before-and-after pairs (before = the existing file under `docs/screenshots/`; after = the new render of the same state and size):

| # | Before | After (id / state) |
|---|---|---|
| 1 | `commandbar/commandbar-suggestions-dark.png`, `commandbar-suggestions.png` | `commandbar` / `suggestions` |
| 2 | `commandbar/commandbar-answer-units.png` | `commandbar` / `answer` |
| 3 | `commandbar/commandbar-sections-file-preview.png` | `commandbar` / `results-detail` |
| 4 | `claude/chat-conversation.png`, `chat-conversation-dark.png` | `claude` / `conversation` |
| 5 | `claude/chat-streaming.png` | `claude` / `streaming` |
| 6 | `claude/selection-changes.png` | `selection` / `changes` |
| 7 | `telemetry/telemetry-overview-dark.png`, `telemetry-overview-light.png` | `telemetry` / `overview`; plus, with no before, `commandbar` / `mac-health-answer` and `commandbar` / `acknowledgement` |
| 8 | `island/island-idle-expanded.png`, `island-volume-peek.png` | `island` / `idle-expanded`, `volume-peek` |
| 9 | `commandbar/clipboard-text.png`, `clipboard-image.png` | `clipboard` / `text`, `image` |
| 10 | `commandbar/commandbar-inline-slider.png` | `commandbar` / `inline-controls` (the Sound and display panel is not re-laid-out, D3) |
| 11 | none (new) | `desktopLens` / `next-event` and `default-day` over dusk, noon, busy |
| 12 | none (no existing render) | `menu` / `open` |

Output: `docs/screenshots/redesign/<theme>/<surface>/<surface>-<state>-<variant>.png`, opaque, 2x, under 300 KB each, plus a generated `docs/screenshots/redesign/index.html` (plain HTML, no scripts) that shows each pair as before, then the three themes side by side.

### 10.5 What the renders assert

Not golden images. Each render asserts: non-blank, expected pixel size, a minimum count of distinct colours, file size. Token contrast and the glass budget are tested elsewhere, always on (8.1, 8.3), and do not depend on the render run.

### 10.6 Limits

Needs a logged-in GUI session; over plain SSH or on CI the render suites skip. Motion, symbol effects and real glass refraction are not captured; they are owner checks (11.4).

---

## 11. Implementation plan

### 11.1 Scope

**IN SCOPE: P0, P1, P2a, P2b, P3, and P4 in this order: a the bar, g first run, b answers and Fix my text (with context chips), d notch, e clipboard, c Mac health overview; the small items P4h (Mac health answer) and P4i (kept-tool simplifications) ride with their owners' main work; then P5 day ring and P6.**

**Held, not built in this branch:** H2, the Sound and display panel re-layout (5.7), because D3 hides that panel.

**Not in this branch:** P7 to P10, and everything under `Sources/QalmAutopilot*` or `Tests/QalmAutopilot*` except the one coordinated edit to `AutopilotCommandProvider.swift` (5.5). The Background tasks UI of 5.14 and 5.15 is specified here and built by its owning session; those panels still pick up the new tokens and chrome through `QalmCore`. Apart from deleting the v2 notice, no code is removed: every "not shown" in 2.6 is a fresh-install default or the `instruments.hidden` key, all applied from `Sources/qalm/FreshInstallDefaults.swift`.

### 11.2 Sequence

```
P0 render kit + Package.swift ─► P1 tokens, themes, bridge, QGlass, QPanelFrame ─┬─► P2a kit: controls, lists ──────┐
                                                                                 ├─► P2b kit: data, agent, feedback ├─► P4a,g,b,d,e (+ held) ─► P6 gates
                                                                                 └─► P3 panel host + shell ─────────┘        P5 day ring ──┘
```

- P0 merges first (it captures the baseline), then P1. **P1 now includes `QGlass`, `QGlassCensus` and `QPanelFrame`** (engineer A), so P3 can wire `QPanelHost` without waiting for P2a. P2a, P2b and P3 run in parallel after P1. P4 and P5 start when P2a, P2b and P3 have merged. P6 is last.
- **Early look for the owner:** as soon as P1's renders and the P2 kit sheets exist, they are sent to the owner in all three themes, so an objection to the structure arrives before P4, not at P6. This does not block work.
- **`Package.swift` has one owner (engineer C) and one edit (P0):** it adds `QalmRenderKit` and its dependency to every non-Autopilot test target up front. Nobody else touches it.
- P2 builds only what P3 to P5 use (4.0).

### 11.3 File ownership (three engineers; no directory has two owners in the same phase)

| Engineer | Phases | Owns (sources and their tests) |
|---|---|---|
| **A** | P1 (with `QGlass`, `QPanelFrame`); P2a; P4a the bar; P4g first run; P4e clipboard; P4h Mac health answer | `Sources/QalmCore/UI/Kit/Tokens`, `UI/HUD` and `UI/Native` (bridge only), `Kit/Containers`, `Kit/Controls`, `Kit/Lists`; `Sources/QalmCore/CommandBar`, `Sources/QalmLauncher` (views, starters, the request row, the Mac health answer provider); `Sources/qalm/OnboardingView.swift` (this one file, P4g only); `Sources/QalmClipboard`; `Tests/QalmCoreTests` (token, kit, bar, first-run and plain-language files), `Tests/QalmLauncherTests`, `Tests/QalmClipboardTests` |
| **B** | P2b; P4b Answer plate, chat and Fix my text, context chips; first-use card call site in `SelectionReader`; P4c Mac health overview; P4i control rows (`QalmControl/Panel/ControlPanelProvider.swift` only) | `Kit/Data`, `Kit/Agent`, `Kit/Feedback`; `Sources/QalmClaude`; `Sources/QalmTelemetry` (`Views/TelemetryRootView`, `SidebarView`, the overview in `PageViews`, `MetricCard`, `Views/Kit/Sparkline`, `Complication`, `ScaleBar`; other files untouched); `Sources/QalmControl/Panel/ControlPanelProvider.swift`; `Tests/QalmClaudeTests`, `Tests/QalmTelemetryTests`, `Tests/QalmControlTests`, kit test files for its groups |
| **C** | P0; P3; P4d notch alerts; P5; P6 | `Package.swift`, `Sources/QalmRenderKit`, `scripts/render.sh`, `scripts/check-isolation.sh`, the allow-list files; `Sources/QalmCore/UI/FloatingPanel.swift`, `Native/GlassBackground.swift`, `UI/Notices.swift` and `Permissions/` (first-use permission card), the one permission call site in `Sources/QalmWindows/WindowsFeature.swift`, `Kit/Host/` (`QPanelHost`); `Sources/qalm` except `OnboardingView.swift` (menu, Settings shell with the Advanced group, four panes plus Advanced, appearance and Day ring sections, `FreshInstallDefaults.swift`, the status item click, Instruments hide and restore (2.9), deletion of `V2Notice.swift`, the `RequestHandling` protocol and `AppContext` property in `Sources/QalmCore/Feature.swift`; `Sources/QalmTime/TimeCommands.swift` (P4i timers as a command)); `Sources/QalmIsland`; `Sources/QalmWindows/Ghost`; `Sources/QalmCore/UI/Desktop`, `Sources/QalmTime/Desktop` and the one registration line in `TimeFeature.swift`; `Sources/QalmCore/Feature.swift` (the additive `desktop` property); matching test directories; `docs/screenshots/redesign` |

In P0, C also creates an empty `RedesignRenders.swift` and `RenderCompletenessTests.swift` in every non-Autopilot test target; from then on each file belongs to the engineer who owns that target. Renames of user-visible strings (2.7) are made by the owner of each directory, through `QStrings`.

**Final cut order** (if time runs out, cut from the bottom): a the bar; g first run; b answers and Fix my text (inside b, the first things to drop are the Finder and window context chips, then the chat panel re-layout); d notch; e clipboard; c Mac health overview. P4a and P4g are never cut. P4h and P4i are small and are cut only with their parent (a, and c or e). A cut surface keeps the bridge skin and the new chrome and moves to P9.

### 11.4 Phases and acceptance

"Agent gate" items are automated and must pass before the phase is called done. "Owner check" items need a person at the reference Mac; they are collected into `docs/RELEASE-CHECK.md` by P6 and do not block merging earlier phases.

| Phase | Work | Agent gate | Owner check |
|---|---|---|---|
| **P0 Render kit** | `QalmRenderKit`, `Render.png`, backdrops, simulated-glass renderer, `SurfaceID`, `scripts/render.sh`, `index.html`; `Package.swift` (render kit dependencies, and the platform raised to `.macOS(.v26)`); isolation rule for the kit with self-test; baseline renders of today's surfaces (ports the `ImageRenderer` suites) | `scripts/test.sh` green; render suites skip when the variable is unset; `scripts/render.sh` writes a baseline PNG per non-Autopilot surface into `docs/screenshots/redesign/baseline/`; isolation self-test passes | None |
| **P1 Tokens, themes, bridge, glass** | `Kit/Tokens/*`; `QGlass`, `QGlassCensus`, `QPanelFrame` and the `glassOnlyThroughQGlass` scan; `accentGraphic` derivation; `QalmTheme` v1; `ion`, `sage`, `system`; `ResolvedTheme`; `QRendering`; `qSurfaceVisible`; `QFormat`; `QStrings`; legacy tokens forward to Lumen; keys `appearance.theme`, `appearance.mode`; `noEndlessAnimationAnywhere` and `timelineAllowList` with their initial allow-lists | `ThemeContrastTests`, `ThemeSchemaTests`, `ThemeBridgeTests`, `ReduceMotionTests`, B3 and B4 tests pass; still-relevant `HUDTokenTests` assertions are ported, not deleted; all existing layout and key-map tests green; `scripts/render.sh` produces a P1 set beside the baseline | Skim baseline against P1 renders for broken surfaces |
| **P2a Kit: cards, controls, lists** | `QCard`, `QWell`, `QActionBar`, `QActionPanel`, `QButton`, `QSegmented`, `QToggle`, `QLevelSlider`, `QField`, `QPromptBar`, `QChip`, `QKeycap`, `QRow`, `QSelectionList`, `QSectionHeader`, `QSidebarNav` | `KitUsageTests`, `KitRenderSmokeTests`, `KitIdleTests`, `GlassBudgetTests` (on kit fixtures) pass; kit sheets render in three themes | None |
| **P2b Kit: data, agent, feedback** | `QNumeral`, `QStatTile`, `QSparkline`, `QRing`, `QGauge`, `QLevelBar`, `QStatusGlyph`, `QDisclosure`, `QApprovalCard`, `QStatusPill`, `QTaskRow`, `QCodeBlock`, `QDiffView`, `QSelectionToolbar`, `QToast`, `QNotice`, `QBeam`, `QEmptyState` | Same tests for its groups; `StateGlyphTests`, `QSparklineTests` pass | None |
| **P3 Panel host and shell** | `QPanelHost` (`Kit/Host/`) wired into `FloatingPanel`, registering the AppKit frame as depth 0; `FreshInstallDefaults.swift` (2.6); Instruments hide and restore with `instruments.hidden` and `InstrumentsVisibilityTests` (2.9); status item click opens the bar; `V2Notice.swift` deleted; `RequestHandling` protocol added to `QalmCore`; Settings as four panes plus Advanced; first-use permission card; `GlassBackground.make` parameters (3.5); menu bar glyph and menu (5.1); readout colours (5.2); notices (5.4); snap ghost (5.6); Settings sidebar groups and Appearance pane (5.18) | `FloatingPanelChromeTests` extended and green (activation unchanged); `SurfaceVisibilityTests`, `PanelHostTests`, `GlassBudgetTests` over every registered surface pass; theme and mode switch live in tests | Menu bar glyph at 1x and 2x, light and dark menu bars. **Glass on glass:** on the reference Mac, check the glass capsules in the bands of the bar and the chat over three wallpapers; if they look muddy or double-tinted, switch on `QRendering.bandUnderlay` (4.1) and re-check |
| **P4a Command bar** (5.5) | New geometry and layout; placeholder, starters, the request row with its answer and acknowledgement states against a fake `RequestHandling` (2.5, 5.5), bar rows for control actions; `CommandBarLayout` constants and their tests updated together | `CommandBarLayoutTests` (new constants), `CommandBarKeyMapTests` (unchanged) and `CommandBarAppearTests` and `FirstRunTests.emptyBarShowsStarters`, `.everySurfaceIsReachableFromTheBar` green; states `starters`, `request`, `acknowledgement`, `request-unavailable`, `inline-controls` registered; `RequestRowTests`: no handler means answer; acknowledgement closes the bar within 1.2 s and never activates qalm; states `suggestions`, `results-detail`, `answer`, `no-results`, `loading`, `provider-error`, `action-panel`, `emoji` registered; no legacy tokens in the owned directories; pairs 1 to 3 rendered | Feel of hotkey-to-type on device |
| **P4b Answer, chat, Fix my text** (5.5, 5.9, 5.10) | Answer in the bar's detail plate behind `claude.answerInBar`; Fix my text with its four actions; chat panel; context chips (selected text, then Finder files and "Use this window"); spinners and `variableColor` removed | `QalmClaudeTests` green; bar states `answer-streaming`, `answer-done` registered; `PermissionCardTests` green for the selection call site; B3 allow-list has no Claude entries; states `empty`, `no-key`, `conversation`, `streaming`, `approval`, `cut-off`, `usage`, and selection `choosing`, `working`, `changes`, `failed` registered; pairs 4 to 6 rendered | Streaming feel; replace-in-app on a real selection |
| **P4c Mac health overview** (5.13) | "Hide instruments" in the header band's More menu; sidebar, overview bento, gauges and sparklines on kit parts; other pages untouched | `QalmTelemetryTests` green, including passive-subscription tests; no legacy tokens in the listed files; states `overview`, `overview-stale`, `overview-frozen`, `sensor-missing` registered; pair 7 rendered | Overview CPU budget (under 2% on AC) by `ps` |
| **P4d Island** (5.3) | Content restyle on dark tokens; background task progress, needs-you, done and failed states; "Open qalm" chip; fresh-install activity defaults (D7) | `QalmIslandTests` green (geometry, idle cost); states `task-peek`, `task-expanded`, `task-needs-you`, `task-done`, `task-failed` and states for power, volume peek and expanded, timer, agent, idle-expanded registered; pair 8 rendered | Notch alignment and wing fit on the built-in display |
| **P4e Clipboard** (5.8) | Re-layout; image preview spinner removed | `QalmClipboardTests` green; states `text`, `image`, `empty`, `no-results`, `paused`, `undo-toast` registered; pair 9 rendered | None |
| **H2 Sound and display panel** (5.7). **HELD, not built (D3)** | Re-layout, only if the owner reverses D3 | `QalmControlTests` green; states `main`, `failure`, `single-display` registered | Slider drag feel |
| **P4h Mac health answer** (5.13, roadmap 22) | One answer plate in the bar from documented readings; small | `QalmLauncherTests` green; no sensor subscription unless the plate is visible (passive-subscription test); works with Instruments hidden; state `mac-health-answer` registered | Wording of the sentence on a warm Mac |
| **P4i Kept-tool simplifications** (roadmap 24) | Timers as a command (`TimeCommands.swift`, C); control actions as plain bar rows without dimming (`ControlPanelProvider.swift`, B); notch activity defaults (C, with P4d); clipboard default view (A, with P4e) | Each owner's feature tests green; `FirstRunTests.visibleToolsAreReachableFromTheBar` green; "timer 20", "keep awake 1 hour", "mute" each resolve to one row | None |
| **P4g First run** (5.19) | Three screens in `OnboardingView.swift`; small (about a day) | `FirstRunTests.onboardingIsThreeScreensWithNoPrompts` green; states `press-key`, `try-one-thing`, `done` registered | Part of the first-minute test |
| **P5 Desktop element** (6) | `UI/Desktop/*`, `DayFace`, `DayLensFace`, Desktop pane with position pad, command bar row that opens the pane, isolation rules with self-tests | `DesktopSchedulerTests`, `DesktopPanelTests`, `LensContrastTests`, `DayRingViewTests` pass; off by default; lens matrix rendered (pair 11) | Clicks pass through to icons and wallpaper; absent from Mission Control tiles and full-screen Spaces; pauses when covered and when locked; Stage Manager on and off; positioning exits on every route; `sharingType` behaviour in a screen share |
| **P6 Gates and review set** | Full `scripts/render.sh` run committed; `index.html`; RELEASE-CHECK section "UI redesign" listing every owner check above plus real-glass legibility over three wallpapers, the motion checklist, idle `ps`, lens memory; Acknowledgements in About with licence texts re-read (13); the resolved decisions of 2.8 checked against `FreshInstallDefaults.swift` line by line | Manifest check passes; `scripts/test.sh` and `scripts/build-app.sh` green with warnings as errors; `LegacyTokenUseTests` allow-list matches 11.5; `PlainLanguageTests`, `FirstRunTests` and `SettingsDisclosureTests` green | **The first-minute test (1.5) with two non-technical people.** **Owner picks the default theme** from the review set; owner sign-off on the pairs; all RELEASE-CHECK items |

Rough effort: P0 to P3 about 45%, P4 about 40% (first run and the plain-language pass are about 3 points of that), P5 about 10%, P6 about 5%.

### 11.7 Product-audit roadmap items owned by this branch

| Roadmap item | Phase | Owner | Files |
|---|---|---|---|
| 4 Essentials by default; Instruments one-step hide and restore | P3 | C | `Sources/qalm/FreshInstallDefaults.swift` (new), `AppDelegate.swift`, `ShellEnvironment.swift`, `SettingsViews.swift`; `Sources/QalmCore/Settings/SharedSettingKeys.swift` (the `instruments.hidden` key). No `Package.swift` optional targets: the suite stays in the build |
| 6 Onboarding in three screens | P4g | A | `Sources/qalm/OnboardingView.swift` (and the step enum it owns) |
| 7 Lazy permission cards | P3 for the card; call sites in P4b, P4e | C; B; A | `Sources/QalmCore/Permissions/PermissionCenter.swift`, `UI/Notices.swift`; `QalmClaude/Selection/SelectionReader.swift`; `QalmClipboard/ClipboardPanelController.swift`; one line in `QalmWindows/WindowsFeature.swift` (C) |
| 8 One bar: search, ask, do | P4a; P3 for the status item and protocol; P4d for the notch chip | A; C | `Sources/QalmCore/CommandBar/CommandBarView.swift`, `CommandSectioning.swift`, `CommandBarController.swift`; `Sources/QalmClaude/ClaudeAsk.swift` (B, the Answer side); `Sources/qalm/AppDelegate.swift`; `Sources/QalmIsland/Island/IslandController.swift`; **`Sources/QalmAutopilotUI/AutopilotCommandProvider.swift`: one coordinated change, by or with the Autopilot session** |
| 14 Context chips | P4b | B (chip drawing in the bar by A) | `Sources/QalmCore/CommandBar/` (chip), `QalmClaude/Selection/SelectionReader.swift` |
| 22 Mac health in one answer | P4h | A | New provider in `Sources/QalmLauncher/Providers.swift` reading `Sources/QalmCore/Sensors/` |
| 24 Simplify the kept tools | P4i, P4d, P4e | A, B, C | `QalmClipboard/ClipboardPanelView.swift`, `ClipboardKeyMap.swift` (hints only; the map is unchanged); `QalmIsland/Island/IslandSettings.swift`; `QalmTime/TimeCommands.swift`; `QalmControl/Panel/ControlPanelProvider.swift` |
| 23 (part) Delete the v2 notice | P3 | C | `Sources/qalm/V2Notice.swift`, its trigger in `AppDelegate.swift`, its tests |

Roadmap items 10 and 11 (receipt and Undo; three safety choices) are specified in 5.14 and belong to the Autopilot session.

### 11.5 Follow-up (not this branch)

| Phase | Work | Done when |
|---|---|---|
| P7 Telemetry (rest) and Autopilot | Remaining Telemetry pages and instruments on kit parts; Autopilot panels (5.14, 5.15) by their owning session, with `QTable` added to the kit | No legacy tokens in `QalmTelemetry` or Autopilot UI; B3 allow-list has no entries for them |
| P8 Time and Scale | Re-layout to 5.11, 5.12 | Sweep layers gated by `qSurfaceVisible` |
| P9 Remaining surfaces | Windows picker and switcher, Capture, Automations, Settings feature panes, Onboarding, cheat sheet, what's new, Diagnostics, script and live panels, any surface cut from P4 | Catalogue complete for every `SurfaceID` |
| P10 Clean-up | Delete the bridges, old snapshot suites and variables; empty all allow-lists; update BRAND.md sections 9 and 10 and V2-SPEC section 5 to point here | No deprecated symbol left |

### 11.6 Definition of done for any phase

Agent gate green; isolation check green; no new warning; renders for touched surfaces attached; new strings in `QStrings` and following the voice rules; no settings key renamed or removed; no budget in section 8 exceeded; no file outside the engineer's ownership edited.

---

## 12. Risks and open questions

### 12.1 Risks

| Risk | Likelihood | Effect | Mitigation |
|---|---|---|---|
| The owner dislikes the new direction too | Medium | Rework | Three themes rendered for the review; palette, type and case are tokens; the structure (bands, smoked body, plates) is what the kit hard-codes, and it is theme-neutral |
| Real Liquid Glass looks different from the simulation | High | Bands look heavier or lighter than the renders | Contrast never depends on glass; owner check over three wallpapers in P6; only band treatment may need tuning |
| Smoked body at 80 to 86% still reads as a slab on some wallpapers | Medium | Less "glassy" than hoped | Dark-first default helps most; the opacities are floors for these palettes, so more translucency needs higher-contrast text tokens (possible in a later theme), not a lower opacity |
| Vibrant text on clear bands is weak on some wallpapers | Medium | Hard-to-read hints | Bands carry only short, medium-weight text; controls carry their own fill; Increase Contrast makes bands opaque |
| Desktop-level window interacts badly with Apple's widgets, Stage Manager or click-to-reveal-desktop | Medium | Lens overlapped or hidden | Below icons; user-set position; Stage Manager default; owner matrix in P5 |
| `sharingType = .none` not honoured by every capture path | Medium | Lens visible in a share | Titles are off by default; the Settings text says so |
| `occlusionState` unreliable at desktop level | Medium | A tick while covered, or late resume | Wake, unlock, Space and screen-parameter notifications also redraw; worst case one wake a minute |
| Video or live wallpaper makes the lens's glass recomposite continuously | Low | GPU cost while the desktop is visible | Noted in the pane; Reduce Transparency or switching the lens off removes it |
| The bridge shifts metrics on [Skin] surfaces in P1 | Medium | A surface looks off until its follow-up | Baseline against P1 renders reviewed; layout tests must stay green |
| Scope | Medium | Not all of P4 lands | Cut order; a cut surface still has the new skin and frame |
| Engineers collide | Low | Merge conflicts | One `Package.swift` edit; directory ownership (11.3) |

### 12.2 Open questions for the owner (none blocks the build)

0. **D14:** does the word "Autopilot" appear to users anywhere, or only "Tasks"?
0. **Known gap, accepted for now (owner decision 3):** answers, Fix my text and tasks need the user's own Claude key. The one-step card is the plainest form of that; the first-minute test passes on paste, search or a timer without it.
1. **Default theme:** `ion`, `sage` or `system`, chosen from the review set in P6.
2. **Lens dial:** 24-hour ring with noon at the top (built) or a waking-hours ring with more room per event?
4. **`appearance.mode`:** should the default stay "follow the system", or be "always dark" to match the dark-first design?

---

## 13. Acknowledgements and licences

Policy: ideas only. No code, CSS, markup, assets or text were or will be copied from any source below; every component is written from scratch in SwiftUI and AppKit. Re-implementing an idea does not trigger these licences' notice requirements; the list is a courtesy, shown in Settings > About > Acknowledgements.

### 13.1 Sources used, and why these

| Source | Licence and holder | What it inspired here | Why chosen |
|---|---|---|---|
| Apple Human Interface Guidelines, Liquid Glass guidance, SF Symbols, SF fonts (developer.apple.com/design) | Apple's developer terms; symbols and fonts used through system APIs only | Glass as the control layer, glass controls that merge, Control Centre-style sliders, iconography | The platform; the redesign must be native first |
| beautifului.dev, "Crafted primitives for AI-native interfaces" | MIT, Copyright (c) 2026 Shane Levine. Verified 2026-12-02 at https://www.beautifului.dev/license; every component cited here exists on its home page | Approval card, tool chips, task rows, thinking disclosure, prompt bar, status pill with elapsed time, filter chips with counts, gliding sidebar highlight, insight cards, code block, selection actions, search empty state | The only source in the set designed for agent interfaces, which is Claude, the command bar and the selection popover here (and Autopilot later); its pill-and-card restraint suits a utility. Not used wholesale: its looping loader and shimmer break the footprint rules, and it has no instrument, notch or desktop vocabulary |
| Magic UI (https://magicui.design, github.com/magicuidesign/magicui) | MIT; `LICENSE.md` verified in the sources research | Number ticker (as numeric content transitions), bento grid for the Telemetry overview | Best reference for the data roll; its endless effects are excluded |
| Cult UI (https://www.cult-ui.com, github.com/nolly-studio/cult-ui) | MIT, Copyright (c) 2023 Jordan-Gilliam (verified) | Sliding segmented pill, dynamic-island morph reference | Closest reference for the Island and merging capsules |
| HyperUI (https://www.hyperui.dev, github.com/markmead/hyperui) | MIT, Copyright (c) Mark Mead (verified) | Stat tile density, hover row actions | Restrained, accessibility-checked layouts |
| Animata (https://animata.design, github.com/codse/animata) | MIT, Copyright (c) Animata (verified) | Progress ring and timer proportions | Simple, bounded animations |
| uiverse.io (github.com/uiverse-io/galaxy) | MIT per the repository `LICENSE` (verified through the repository) | Toggle thumb feel, toast countdown bar | Small single-purpose ideas |
| shadcn/ui (https://ui.shadcn.com) and cmdk (github.com/pacocoursey/cmdk) | Reported MIT; **not yet verified** | Command palette structure, action menu, key hints | The usual command palette reference |

P6 agent gate: before the About list ships, open each `LICENSE` above, record holder, URL and date in the list, and drop any entry that cannot be verified (the two "not yet verified" entries first).

### 13.2 Considered and not used

| Source | Reason |
|---|---|
| Aceternity UI | Licence is per-item and not clearly MIT; style is showy and continuous |
| React Bits | MIT plus Commons Clause; mostly animated backgrounds and text effects with no job here |
| 21st.dev | Per-author licences that cannot be verified as a set |
| beUI | Overlaps the sources above without adding a pattern qalm needs |
| qalm's own BRAND.md sections 9 and 10 as the default look | Removed once already by PR #20 and not shown to be liked; it survives only as the `sage` theme's accent |

### 13.3 Trademarks

"Claude" is Anthropic's name and is written as they write it. Apple, macOS, SF Symbols and Liquid Glass are Apple's. The desktop element carries no marks of any kind, including qalm's.

---

## Appendix A. Audit response

Findings are from `docs/UI-REDESIGN-AUDIT.md`. "Accepted" means the PRD now does what the finding requires.

| Finding | Severity | Resolution |
|---|---|---|
| F1 | Blocker | Accepted in substance, with one rebuttal. The BRAND.md look is no longer the default: new direction (3.1), new palette and type (3.2, 3.3), history paragraph (1.1). **Rebuttal:** no owner gate before P2. By the manager's decision the seam ships three themes and the review set is rendered in all three, so the owner chooses at P6 without stopping the build (3.2.5, 10.4) |
| F2 | Major | Accepted. Smoked full-panel glass instead of a 94% sheet; command bar geometry changes (5.5); Telemetry overview in scope instead of Autopilot (5.13, P4c); before-and-after pairs listed (10.4) |
| F3 | Minor | Accepted. Sentence case as written; acronyms never altered; `labelCase` defaults to nil (3.3) |
| F4 | Minor | Accepted. The accent is part of the theme choice at review; `system` follows the macOS accent (3.2.2) |
| F5 | Major | Accepted. Glass depth rule defined (3.5); popovers are opaque, not glass; B5 tests exactly that rule |
| F6 | Major | Accepted. One rule: the host always shows a face; Plan & time off only removes its face (6.3, 6.11, 9.1) |
| F7 | Minor | Superseded in revision 3 (first run is rewritten in scope as P4g and no longer carries a day ring toggle). Originally accepted: Onboarding toggle and what's-new rows are stated as small additions to existing views (P5, P6) |
| F8 | Minor | Accepted. `.everyMinute` allowed; the three existing files named in the B4 allow-list |
| F9 | Minor | Accepted. Size by formula; anatomy at a 160 pt reference (6.4, 6.7) |
| F10 | Minor | Accepted. `QGlassRenderer` seam; simulation code lives in `QalmRenderKit` (3.10, 10.3) |
| F11 | Minor | Accepted. One mapping line in 5.14 |
| F12 | Minor | Accepted. Wording fixed: all calendars; no picker in scope (6.3) |
| F13 | Minor | Accepted. Chips, keycaps and buttons carry their own fill (3.2.3, 4.9) |
| F14 | Major | Accepted. Default face uses qalm-owned data: time left today, battery time, never a bare clock in the working day (6.3) |
| F15 | Minor | Accepted. Menu header row is omitted when the menu bar readout is on (5.1) |
| F16 | Minor | Accepted. P2 builds only consumed parts; `QTable` deferred; `QSidebarNav`, `QGauge`, `QLevelBar`, `QSparkline` now have a consumer (Telemetry overview) |
| F17 | Minor | Accepted. Stagger forbidden on speed surfaces (3.7.1) |
| F18 | Major | Accepted. B3 covers indeterminate `ProgressView` and `isActive:` symbol effects, with a shrinking allow-list and named removals |
| F19 | Minor | Accepted. Self-test cases required; `IslandPanels.swift` named (9.2) |
| F20 | Minor | Accepted. `.fullScreenNone` removed; rationale corrected; test asserts `.fullScreenAuxiliary` is absent (6.6) |
| F21 | Major | Accepted. `desktop.showTitles` defaults to off; honest Settings text (6.10) |
| F22 | Blocker | Accepted. Scrim 84% / 86%; arcs in solid tokens; computation shown; trade-off stated (6.5). Figures are for the new palettes |
| F23 | Major | Accepted. One route through Settings; focusable position pad owns the arrows; snap only on drag release; `acceptsFirstMouse` plus `performDrag` (6.9) |
| F24 | Minor | Accepted. Menu-bar display, `NSScreen.screens.first` (6.7) |
| F25 | Minor | Accepted. Stage Manager read-only check for the default corner; in the P5 owner matrix |
| F26 | Minor | Accepted. Noted in 6.8 and 12.1 |
| F27 | Major | Accepted. P2 trimmed; "no layout change" replaced; Autopilot removed from scope. The owner gate is replaced by the three-theme review (see F1) |
| F28 | Major | Accepted. Dependency graph, single `Package.swift` owner, directory ownership (11.2, 11.3) |
| F29 | Major | Accepted. Both mechanisms: per-target completeness tests and a post-run manifest check (10.2) |
| F30 | Minor | Accepted. `reduceMotion` variant dropped; `ImageRenderer` suites ported in P0; seven variables named |
| F31 | Minor | Accepted. `@MainActor public protocol`; `ObservationToken` noted as public in `QalmCore` (6.11) |
| F32 | Minor | Accepted. `GlassBackground.make` parameters listed in 3.5 and P3 |
| F33 | Major | Accepted. Selection is composited over the worst-case plate and tested; selected chip text is `textPrimary` (3.2.3, 3.2.4) |
| F34 | Minor | Superseded. The old palette's table is gone; the new table comes from the same script method and is recomputed by the test |
| F35 | Minor | Accepted. Stated in 3.2.3, G4 and 7.1 |
| F36 | Minor | Accepted. `QStrings` named and placed (7.2) |
| F37 | Minor | Accepted. `Duration.formatted(.units(...))` (6.3) |
| F38 | Minor | Accepted. Row updated with holder, URL and date (13.1) |
| F39 | Minor | Partly accepted. URLs and verified holders added where the sources research verified them; shadcn/ui and cmdk are marked not yet verified, with a P6 gate to verify or drop them. I did not re-fetch licence files while writing this revision |
| F40 | Major | Accepted. `GlassBudgetTests` and completeness tests are always on and write no PNG (8.1, 10.2) |
| F41 | Major | Accepted. Every phase splits "agent gate" from "owner check" (11.4) |
| F42 | Minor | Accepted. Per-surface state lists replace "matches the wireframe"; first responder on `show()` return; one number for B9; compile-time `KitUsage.swift` |

### A.2 Re-check items (revision 3)

| Item | Resolution |
|---|---|
| N1 | Accepted. `QGlass`, `QGlassCensus` and `QPanelFrame` move into P1 (engineer A); `QPanelHost` lives in its own directory `Kit/Host/` (engineer C, P3); no directory has two owners in a phase (11.2, 11.3) |
| N2 | Accepted. New derived token `accentGraphic`, at least 3:1 per theme and appearance, tested for every theme and for a sample of macOS accents (3.2.1, 3.2.2, 3.2.4) |
| N3 | Accepted. Selection edge is a solid 1 pt `accentGraphic` line (3.2.1) |
| N4 | Accepted. Glass APIs allowed in two files only, enforced by a source scan; the AppKit frame registers depth 0 through `QPanelHost` (3.5, B5) |
| N5 | Accepted. P3 owner check for glass on glass, with the named fallback `QRendering.bandUnderlay` (4.1, 11.4) |
| N6 | Accepted. P4f moves to engineer B (11.3) |
| R1 | Accepted. Early look for the owner after P1 and the kit sheets (11.2) |

### A.3 Product-bar changes (revision 3)

Added: principle 0 and the first-minute test (1.4, 1.5); each job judged against the bar (2.4); the single entry point and starters (2.5); fresh-install defaults and progressive disclosure (2.6); plain names (2.7); a three-step first run in scope as P4g (5.19); the day ring judged against the bar (6.12). Cut or hidden because they fail the bar: the menu's tool list and pinned-stats header row (5.1); the onboarding "cockpit" step and the day ring toggle in first run; Scale, Automations and extra sensors moved under Advanced and off by default; menu bar stats off by default; advanced key hints removed from the bar's footer.

### A.4 Product audit (`qalm-product-audit.md`) to PRD

Rows that said "pending" in the first draft of revision 4 are resolved by the owner decisions in 2.8.

| Audit item | PRD resolution |
|---|---|
| 3.1 Command bar as the one entry point; answer cards kept | Adopted (2.5, 5.5) |
| 3.1 Currency, emoji grid, quicklinks, scripts, live queries, snippets | Adopted (D8); no dedicated work in this branch (5.22, 5.16) |
| 3.1 Window keys kept; picker, layouts, switcher out of the default UI | Adopted (D5); ghost restyled; no picker or switcher re-layout planned (5.6) |
| 3.1 Clipboard: keep, simplify | Adopted as a visibility change, D9 (5.8) |
| 3.1 Chat panel merged into the bar | Adopted (D6): answer plate in the bar; chat kept as "Continue in chat" |
| 3.1 Selection actions promoted to a headline | Adopted: "Fix my text", four actions (2.4, 5.10) |
| 3.1 Chat tools merged into Autopilot | Noted; no new tool UI here (5.9); other session |
| 3.1 Island: keep, simplify, status light | Adopted for role and design; activity defaults adopted (D7) (5.3) |
| 3.1 Menu bar readout off | Part of Instruments, hidden by default (2.9) |
| 3.1 Telemetry dashboard out; "Mac health" answer | Owner decision 1: the suite stays, hidden by default, one step to hide or restore (2.9); overview restyled (P4c); the answer is built (P4h) |
| 3.1 Sensors off by default | Part of Instruments, hidden by default (2.9) |
| 3.1 Scale cut | Not cut (owner decision 1): part of Instruments, hidden by default |
| 3.1 Timers as command and notch activity; stopwatch, focus cut; schedule as one line | Command path and "Next:" line adopted; panel visibility adopted (D4) (2.5, 5.11) |
| 3.1 Control panel merged into bar rows; dimming cut | Adopted (D3): bar rows (P4a, P4i); panel not shown; its re-layout H2 held and not built |
| 3.1 OCR kept; colour picker out | OCR adopted as "Copy text from screen"; colour picker adopted (D10) (5.16) |
| 3.1 Automations rule editor cut | Adopted (D11); under Advanced (5.17) |
| 3.1 Autopilot UI simplified; autonomy and grants hidden | Specified as the target (5.14, 5.15); built by the session that owns those files |
| 3.1 Onboarding simplified | Adopted (5.19, P4g) |
| 3.1 Settings to four panes plus Advanced | Adopted (5.18, P3) |
| 3.1 Cheat sheet hidden; v2 notice cut | Adopted (D12): cheat sheet under Advanced; v2 notice deleted in P3 |
| 3.1 Menu bar icon click opens the bar | Adopted (D13, 5.1) |
| 4.1 Sentence, placeholder, three ways in, one shortcut taught | Adopted (2.4, 2.5), with one change by owner decision 2: no "Do this in the background" row; a request just runs (5.5). The notch way in is an "Open qalm" chip |
| 4.2 Installer; no API key in the default path | Installer is outside a UI PRD. Keyless path declined for now (owner decision 3): key asked at first use by one card (5.4) |
| 4.3 Three screens, no prompts | Adopted (5.19); default shortcut stays Control-Option-Space with "Change" |
| 4.4 Permissions at first use with one sentence | Adopted (5.4, `PermissionCardTests`) |
| 4.5 Defaults table | Adopted as fresh-install defaults; resolved in 2.6 and 2.8 |
| 4.6 Glossary and copy rules | Adopted (2.7); "Autopilot" as a user-facing word is the one open question (D14) |
| Roadmap 4 Essentials by default | Owned: P3, engineer C (11.7); Instruments hide and restore (2.9) |
| Roadmap 6 Onboarding in three screens | Owned: P4g, engineer A (5.19) |
| Roadmap 7 Lazy permission cards | Owned: P3 card (C), call sites P4b (B), P4e (A) (5.4) |
| Roadmap 8 One bar: search, ask, do | Owned: P4a (A), P3 (C), P4d (C); request contract in `QalmCore`; one coordinated edit to `AutopilotCommandProvider.swift` (5.5, 11.7) |
| Roadmap 10 Receipt and Undo | Specified in 5.14; other session |
| Roadmap 11 Three safety choices and plain copy | Specified in 5.14 and 2.7; other session |
| Roadmap 14 "Do it with what I'm looking at" | Owned: P4b, engineer B: selected text, Finder files, "Use this window" (5.5) |
| Roadmap 15 Eight starter tasks | Bar draws provider suggestions; five non-task starters in this branch; task starters from the other session (2.5) |
| Roadmap 22 "Mac health" in one answer | Owned: P4h, engineer A (5.13) |
| Roadmap 24 Simplify the kept tools | Owned: P4i, P4d, P4e (11.7) |
| Roadmap 23, v2 notice only | Owned: deleted in P3, engineer C (5.21) |
| Decisions 1 to 4 for the owner | 1: key for now (D15). 2: Instruments stay, hide and restore (D1, D2). 3: macOS 26 and later (D16). 4: naming still open (D14) |
