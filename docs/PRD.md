# Avionics: Product Requirements Document

Status: draft 1. Scope: product definition. Technical detail lives in `docs/specs/`; sequencing lives in `docs/ROADMAP.md`.

## 1. Vision

Avionics is a from-scratch operating system for one kind of user: a developer and student who lives in a terminal, an editor, a browser and a file manager, and who wants the machine to be fast, inspectable and under their control.

Three ideas define it:

1. **No ambient authority.** Every program, including the Claude agent, can touch only what it has been handed a capability for. This replaces permission pop-ups, antivirus, app-store gatekeeping and "run as administrator" with one mechanism.
2. **The filesystem is a database and every app is scriptable.** Files carry typed, indexed attributes with live queries. Every app exposes typed verbs on a system-wide bus ("Ports"). The same two mechanisms serve the user's scripts, the shell's UI, and Claude's tools.
3. **Claude is a system service, not an app.** It acts through the same capabilities and Ports as everything else, with a deterministic local policy layer deciding what needs confirmation.

## 2. Target user

| Attribute | Assumption |
|---|---|
| Role | Software developer and university student |
| Hardware | MacBook Air M4 (arm64, 16K pages, fanless, notch display). QEMU `virt` during development |
| Daily work | Terminal, compilers, git, SSH, a code editor, a browser, PDFs and lecture notes, course files, video calls |
| Skills | Comfortable with a shell, config files, and recovering a broken system |
| Tolerance | Accepts missing commercial apps. Does not accept data loss, a slow UI, or being locked out of their own system |

Avionics is not designed for non-technical users, shared family machines, or managed enterprise fleets.

## 3. What "independent" means, and where it stops

The user asked for an OS independent of other operating systems. The definition Avionics commits to:

| Commitment | Meaning |
|---|---|
| Own kernel and base system | Kernel, drivers, filesystem, compositor, shell and core services are written for Avionics. No Linux, BSD or XNU code in the trusted base |
| Runs without another OS day to day | Boot, work, update and recover Avionics without booting macOS |
| No design-by-imitation | Avionics does not present itself as a macOS or Linux clone, and its native APIs are not POSIX |

Hard limits that no design can remove on Apple hardware:

| Limit | Consequence for Avionics |
|---|---|
| Apple publishes no M4 hardware documentation | Every driver depends on reverse engineering. Avionics studies Asahi Linux's published findings as documentation. As of this writing that work covers M1 and M2 well, M3 partially, and M4 poorly. This must be re-verified before any hardware work starts |
| Boot chain is Apple's | SecureROM and iBoot always run first. A third-party kernel needs a one-time setup from recoveryOS: set that OS's security policy to Permissive and register a custom boot object (as Asahi does with m1n1) |
| Firmware updates ship only inside macOS | macOS must stay installed (about 60 to 80 GB realistic minimum) and be booted occasionally to update system firmware |
| Coprocessor firmware is Apple's | Storage (ANS), display (DCP), input (MTP), SMC, Wi-Fi and SEP run Apple blobs. Avionics talks to them; it cannot replace them |
| Secure Enclave is closed | No Touch ID matching, no hardware-bound disk keys, no Apple Pay. The Touch ID key works as a button only |
| Bootloader | m1n1 (MIT licensed) is the practical stage-1/stage-2 loader. Writing a replacement is possible later but buys little |
| Build host | Until Avionics is self-hosting (a late milestone), it is built on macOS or Linux |

Third-party code policy: commodity algorithms where a rewrite adds risk and no value (TLS and cryptographic primitives, Unicode tables, font shaping, compression, image and media codecs) may come from vetted, permissively licensed libraries. Everything that defines system behaviour is Avionics' own. Each import is listed in a registry with its version and audit status.

## 4. Pain points and fixes

### 4.1 Windows

| # | Pain point | Avionics fix | Spec |
|---|---|---|---|
| W1 | Forced updates and surprise reboots | Updates are never applied without consent. A new system generation is written in the background and takes effect at the next boot the user chooses | 10 |
| W2 | Telemetry, ads, account nagging | No telemetry. No account. The only outbound traffic the base system originates is update checks (can be disabled) and Claude requests the user started | 07, 08 |
| W3 | Registry and installer leftovers; uninstall never really uninstalls | An app is one immutable bundle plus one data directory. Removing both removes everything. No global mutable registry | 09 |
| W4 | Any app can read any of the user's files | Apps start with no file access. Access comes from capabilities, usually via the system file picker | 07 |
| W5 | Two settings UIs, inconsistent dialogs | One settings store with a typed schema. Every setting is addressable by key, searchable, scriptable and diffable | 06 |
| W6 | Open files cannot be deleted, renamed or replaced | Names and objects are separate. Unlink and rename always succeed; the object lives until its last handle closes | 04 |
| W7 | Path limits, drive letters, case-folding surprises | One rooted namespace per process, no path length limit, case-sensitive with Unicode-normalised comparison | 04 |
| W8 | Third-party kernel drivers and security products destabilise the system | Drivers are user-space processes with only their device's capabilities. A crashed driver is restarted | 03 |
| W9 | UAC is all-or-nothing | There is no administrator bit. Authority is always a specific capability | 02, 07 |
| W10 | Blurry apps on mixed-DPI setups | Per-output fractional scale; clients always render at device pixels | 05 |

Kept from Windows because it is good: keyboard-driven window snapping, window-centric task switching, per-app volume control.

### 4.2 macOS

| # | Pain point | Avionics fix | Spec |
|---|---|---|---|
| M1 | Weak built-in window management | Tiling and snapping are core compositor features with keyboard bindings and saved layouts | 06 |
| M2 | App-centric Cmd-Tab hides windows | Cmd-Tab switches windows in most-recently-used order; Cmd-` cycles windows of the current app | 06 |
| M3 | Finder: no editable path, no real cut, `.DS_Store` litter, weak search | Files app with editable path bar, cut and paste, view state stored as attributes (never as stray files), and live queries as first-class folders | 04, 06 |
| M4 | Spotlight is unreliable and opaque | Attribute indexes are part of the filesystem transaction, so they cannot be stale. Full-text indexing is a separate, inspectable service | 04 |
| M5 | Permission-prompt fatigue (TCC), Gatekeeper and notarisation friction | Picking a file grants access to that file; no separate prompt. Anything can be installed because nothing gets ambient authority | 07 |
| M6 | Sealed system limits customisation; disabling SIP is all-or-nothing | System image is read-only and verified, but the user can build and boot their own generation, and every policy is a visible file | 07, 10 |
| M7 | No first-party package manager | Built-in package manager for apps and CLI tools, with atomic install and rollback | 09 |
| M8 | Opaque "System Data" storage use | Every byte belongs to a named object, snapshot or app; storage accounting is exact and browsable | 04 |
| M9 | External display scaling is blurry at non-integer ratios | Same fix as W10 | 05 |
| M10 | Full-screen and Space-switch animations cost time | Workspace switches are instant by default; animations are opt-in and capped at 120 ms | 06 |
| M11 | Settings app regressions; many settings only reachable through `defaults write` | Same fix as W5 | 06 |
| M12 | Containers need a Linux VM that is bolted on | Per-process namespaces give native isolation for native software. A Linux environment is an explicit, optional package | 02, 09 |
| M13 | Backups (Time Machine) are slow and opaque | Snapshots are instant; backup is incremental snapshot send with verifiable contents | 04, 10 |
| M14 | No per-app network visibility or control | Network access is a capability per app; a built-in monitor shows and controls every flow | 07 |
| M15 | Cloud account upsell throughout the system | No vendor account exists | - |

Kept from macOS because it is good: Command as the GUI modifier with Control left free for the terminal, system-wide text editing shortcuts, a global menu and command model, trackpad quality as a target, Quick Look style preview on Space.

## 5. Feature list

### 5.1 Core

| Area | Requirement |
|---|---|
| Kernel | Capability-based microkernel in Rust, SMP, 16K pages, user-space drivers, restartable services |
| Filesystem (MFS) | Copy-on-write, checksummed, encrypted, snapshots, typed indexed attributes, live queries, stable object IDs |
| Graphics | Tear-free compositor, fractional HiDPI, software rendering first, GPU later when hardware support exists |
| Shell | Windowing with tiling, workspaces, command palette, Files app, terminal, settings, notifications |
| Scripting | Ports: every app exposes typed verbs; one CLI and one library reach all of them |
| Claude | System agent with capability-scoped tools, confirmation for destructive actions, full local audit |
| Security | Sandbox by default, per-app network control, signed packages, verified system image |
| Updates | Atomic generations with rollback; never forced |
| Apps | Native SDK (Rust first), web apps, optional Linux environment |

### 5.2 Revived features: what is in and why

| Source | Feature | Verdict | Justification |
|---|---|---|---|
| BeOS | Typed, indexed file attributes and live queries | **Adopt in full** | Turns "where did I put it" into a query that stays current. Coursework by course and due date, source files by project, downloads by origin: all without a separate indexer that drifts out of date. Also gives Claude a cheap, precise retrieval tool |
| Plan 9 | Per-process namespaces | **Adopt** | Falls out of the capability design at no extra cost. Gives sandboxing, per-project toolchain views and reproducible build environments without containers |
| Plan 9 | Everything is a file server (9P) | **Reject** | Untyped byte streams push parsing into every client. Typed IPC is safer. A read-only `/sys` view exists for shell convenience only |
| AmigaOS | ARexx ports | **Adopt as "Ports"** | One automation bus for every app. The lesson taken is the bus, not the language: any language can call Ports. Claude's tools are generated from the same definitions |
| NeXTSTEP | Services menu | **Adopt, merged into Ports** | A service is a Port verb that declares which content types it accepts. It appears in the context menu and command palette for matching selections |
| Classic Mac OS | Spatial Finder | **Adopt partially** | Each folder remembers its window geometry, view and icon positions as attributes. The strict one-window-per-folder rule is rejected: it does not scale to deep source trees |
| Classic Mac OS | Aliases that survive moves | **Adopt** | References are by object ID, so shortcuts, recent-file lists and Claude's references do not break on rename or move |
| OS/2 | Workplace Shell objects | **Adopt partially** | Templates (new object from a template), settings as object properties, and object identity. Rejected: in-process shell class extensions, which let one bad extension crash the desktop |
| Kali | Bundled offensive tooling | **Adopt the platform, not the bundle** | Built-in packet capture as a capability, per-app firewall and flow monitor, and disposable "lab" namespaces for security coursework. The tools themselves are installable packages. Wi-Fi monitor mode and injection are not possible on the Mac's FullMAC radio and are not promised |
| VMS / Apollo | File versions | **Adopt** | Nearly free on a copy-on-write filesystem. Per-file history and "undo this agent session" both use it |
| BeOS / Amiga | Translators / datatypes | **Adopt** | Install a codec once and every app can open that format. Codecs run sandboxed |
| BeOS | Pervasive UI responsiveness | **Adopt as a metric** | Interactive scheduling class, input-to-photon latency budget, no UI thread ever blocks on IPC |
| RISC OS | Drag-to-save | **Reject** | Conflicts with the file-picker-as-grant model and with keyboard-first work |
| Lisp machines / Smalltalk | Live system image | **Reject** | Incompatible with process isolation and a verified system image |

## 6. Claude integration (summary; see spec 08)

| Question | Answer |
|---|---|
| What is it | `agentd`, a local service that runs a tool-use loop against the Anthropic Messages API |
| Models | `claude-opus-5-5` by default; `claude-haiku-5-5` for fast, cheap tasks (routing, naming, summaries, inline suggestions) |
| What it can touch | Only what the user grants: directory capabilities, specific app Ports, specific settings keys. Grants are per session, visible and revocable |
| How it acts | Tools are generated from Port and filesystem interfaces. Each tool carries an effect class declared in code, not judged by the model |
| Confirmation | Read: automatic inside the grant. Reversible write: automatic, with a snapshot for undo. Destructive, irreversible or externally visible: explicit confirmation in a compositor-owned dialog that apps and the agent cannot draw over or click. Credentials and security policy: never |
| Runs locally | Policy, capability checks, tool execution, indexing, redaction, secret scanning, audit log, context assembly |
| Goes to the API | The prompt, tool definitions, the excerpts and tool results the session actually used. Nothing is sent in the background |
| Privacy controls | Never-send zones, a pre-send secret scanner, an outbox log of every request body, spend limits |
| API key | Held by `keyd`, encrypted under the login passphrase. Only `claude-gw`, the single process allowed to reach the API host, ever sees it |
| Without network | Everything else in the OS works. Claude features report unavailable |

## 7. App compatibility

A new OS has no apps. Avionics addresses this in tiers, in order of delivery:

| Tier | What | Covers | Cost |
|---|---|---|---|
| 1 | Native SDK and first-party apps | Terminal, Files, editor, viewer, settings, monitor | Largest effort; defines the platform |
| 2 | POSIX source-compatibility library | Compilers, git, SSH, Python, most CLI tooling | A libc-level port layer, not a kernel personality |
| 3 | Web apps via a ported browser engine | Mail, calendar, docs, chat, course portals, most of a student's SaaS | Porting an engine is years of work; writing one is out of the question |
| 4 | Optional Linux environment in a VM | Linux GUI and CLI apps that will never be ported | Conflicts with the independence wish; see below |

Trade-off, stated plainly: tier 4 contradicts "no references to other OSes". Avionics' position is that the base system contains no foreign OS code and works fully without tier 4; the Linux environment is a removable package, isolated in a VM, with no authority beyond the directories the user shares with it. The user decides whether to install it. Without tiers 3 and 4 the system cannot be a daily driver for this user; with tier 3 alone it can be for most work.

Not attempted: running macOS or Windows binaries natively.

## 8. Non-goals

- macOS, iOS or Windows binary compatibility.
- Touch ID, Apple Pay, iCloud, AirDrop, Handoff, Sidecar, or any Apple service integration.
- Hardware other than QEMU `virt` and the specific Apple laptops brought up. No x86.
- GPU acceleration on M4 in the first releases (no public driver knowledge yet).
- Multi-user and enterprise management. One owner per machine.
- Formal verification of the kernel.
- A new programming language or a new shell language.
- A local large language model in the first releases.
- Writing a browser engine.
- Wi-Fi monitor mode or packet injection on the internal radio.
- Real-time or safety-critical guarantees.

## 9. Success metrics

Measured on QEMU with hardware acceleration unless marked (M4).

| Metric | Target |
|---|---|
| Cold boot to login, (M4) | under 8 s after the bootloader hands off |
| IPC round trip, same core, small message | under 1.5 µs (M4); under 5 µs QEMU/HVF |
| Key press to pixel, terminal | under 20 ms at 60 Hz |
| Frame pacing | 99% of frames on time during window move and scroll |
| Live query update after an attribute write | under 50 ms |
| Attribute query over 1 million files, indexed predicate | under 20 ms |
| Idle memory after login | under 600 MB |
| Driver crash recovery | service restored in under 2 s without user action |
| Power-loss test | 10,000 injected crashes with no filesystem corruption and no acknowledged write lost |
| Update safety | interrupted update at any point leaves a bootable system |
| Claude safety | zero destructive tool executions without a logged confirmation, across the adversarial test suite |
| Claude transparency | 100% of API request bodies present in the local outbox log |
| Battery life, (M4) | at least 60% of macOS on the same workload. Parity is not expected without deep idle and GPU support |
| Daily-driver test | The user completes 30 consecutive days of coursework and development without booting macOS except for firmware updates |

## 10. Feasibility

### 10.1 Effort

Engineer-years (EY) for experienced systems engineers to reach daily-driver quality. Ranges are wide because the work is.

| Workstream | EY |
|---|---|
| Kernel: SMP, VM, IPC, capabilities, scheduler | 3 to 5 |
| Driver framework, virtio set, USB host stack | 3 to 5 |
| MFS including test infrastructure and repair tooling | 6 to 10 |
| Network stack | 2 to 4 |
| Renderer, text, compositor | 4 to 7 |
| UI toolkit and accessibility | 5 to 8 |
| Shell and first-party apps | 6 to 10 |
| Ports and Claude integration | 2 to 4 |
| Security, packaging, updates, recovery | 3 to 5 |
| SDK, Rust `std` port, POSIX layer, toolchain ports | 3 to 5 |
| Web engine port and browser shell | 4 to 8 |
| Linux environment (hypervisor, virtio devices, display bridge) | 2 to 4 |
| Audio and media | 2 to 3 |
| QA, CI, fuzzing, release engineering | 4 to 6 |
| **Software subtotal (QEMU)** | **49 to 84** |
| Apple M4 platform, assuming the hardware has been reverse engineered by others: boot/interrupts/SMP/power domains 2 to 3; storage 1 to 2; input 1 to 2; SMC, battery, thermal 1; USB-C 2 to 3; Wi-Fi and Bluetooth 3 to 5; display controller 2 to 4; audio 1 to 2; sleep and idle power 2 to 4; GPU 5 to 10 | 20 to 36 |
| **Total** | **about 70 to 120** |

If Avionics must do the M4 reverse engineering itself, multiply the hardware line by 1.5 to 3 and expect some items to stay blocked.

### 10.2 What that means for this project

- A smaller target is reachable: a terminal-centric development system in QEMU with MFS, live queries, a compositor and working Claude integration (roadmap M0 to M5) is roughly 10 to 16 EY of conventional effort.
- AI-assisted development changes the rate for well-specified software. It changes it far less for hardware bring-up, where progress is limited by physical experiments on one laptop, and for filesystem trustworthiness, which is limited by test time. No multiplier is assumed in these estimates.
- For comparison: Asahi Linux reuses the entire Linux kernel and userland, has had several skilled contributors for years, and does not yet support M4 well. Redox and SerenityOS have each taken many years with many contributors to reach hobby-usable desktops.
- Honest conclusion: replacing macOS as the daily OS on the M4 Air is a multi-year, multi-person outcome, and one part of it (M4 hardware knowledge) is outside Avionics' control. The roadmap is ordered so that every milestone produces something usable on its own, and so that hardware risk is tested early and cheaply.

### 10.3 Top risks

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| M4 remains poorly reverse engineered | High | Blocks the hardware goal | Gate hardware work on a status check (roadmap gate G1). Consider an M1 or M2 Air as the first hardware target, where public knowledge is good |
| No usable browser | High | Blocks daily use | Port an existing engine; start the Linux environment early as a stopgap |
| Filesystem data loss | Medium | Destroys trust | Crash-injection and fuzz gates before MFS holds real data; backups to a second format until then |
| Scope exceeds capacity | Certain | Stall | Milestones with exit criteria; a written cut list per milestone |
| Thermal or speaker damage on fanless hardware | Low | Physical damage | Conservative thermal governor before any heavy workload; speakers disabled until a protection model exists |
| Apple changes boot policy in a firmware update | Low | Could block boot | Pin a known-good firmware version; never update firmware without checking community reports |
| Prompt injection drives the agent | Medium | Data exfiltration or damage | Deterministic effect classes, taint tracking, trusted confirmation path, egress allow-list (spec 08) |

## 11. Decisions needed from the user

1. Accept the Linux environment as an optional package, or forbid it and accept a weaker app story?
2. Accept m1n1 as the bootloader, or require an Avionics-written one (adds roughly 1 to 2 EY)?
3. Buy an M1 or M2 Air as the first hardware target to reduce risk, or commit to M4 only?
4. Accept the third-party library policy in section 3, or require stricter from-scratch rules (adds several EY in crypto, text and codecs, with security risk)?
