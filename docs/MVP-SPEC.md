# qalm MVP: Build Spec

> Note: this product was renamed MACE → Avionics → qalm.

qalm is a native macOS menu bar app that adds a command bar, Claude, keyboard window snapping, a window switcher and clipboard history. macOS stays the main OS. The operating-system documents elsewhere in `docs/` are background only.

Verified on the target machine (MacBook Air M4, macOS 26.5.2 build 25F84, Command Line Tools only): Swift 6.2.3 is installed, `Testing.framework` ships with the Command Line Tools, and the hotkey findings in section 4 were measured there.

## 0. Fixed decisions

| Item | Decision |
|---|---|
| Language and build | Swift 6.2, Swift 6 language mode, SwiftPM only. No Xcode project |
| UI | AppKit for windows, panels, status item; SwiftUI for content, hosted in `NSHostingView` |
| Deployment target | macOS 15.0 |
| App type | Menu bar agent (`LSUIElement = true`), not sandboxed, not hardened-runtime in the MVP |
| Bundle ID | `dev.qalm.qalm` |
| Dependencies | None beyond the macOS SDK |
| Claude | Anthropic Messages API over `URLSession`, SSE streaming, tool use. `claude-opus-5-5` default, `claude-haiku-5-5` for quick tasks |
| Secrets | API key in the login Keychain only |
| Resources | No SwiftPM resource bundles (`Bundle.module` does not resolve inside the hand-built `.app`). Icons are SF Symbols; all UI is code |
| Tests | Swift Testing (`import Testing`), run with `swift test` |

## 1. Coexistence with macOS

These rules override every feature requirement. A feature that cannot meet them ships switched off or not at all.

| # | Rule | How the design meets it |
|---|---|---|
| C1 | Never take a macOS system shortcut or a common app shortcut | Defaults in section 4 were checked against this Mac's enabled system shortcuts and the listed apps. All hotkeys are rebindable. Registration runs the four-step clash check in section 4.3 and reports failures |
| C2 | Add to built-in features; never replace or disable them | ⌘Tab, ⌘Space, Spotlight clipboard history, Writing Tools, Mission Control and macOS tiling are untouched. qalm has no drag-to-snap, does not observe or react to window moves, and acts on a window only when one of its own hotkeys fires |
| C3 | No background changes to system state | qalm never writes another app's or the system's preferences, never calls `defaults write`, never changes a system setting on its own. System actions (dark mode, lock, sleep, empty Trash) run only when the user invokes that command, and do exactly what the equivalent macOS control does |
| C4 | Public APIs only | No private frameworks or SPI, no kernel or system extensions, no privileged helper, no root, no SIP changes, no code injection or swizzling in other processes |
| C5 | No key interception | qalm creates no `CGEventTap` and no global `NSEvent` monitor. The only keys it receives outside its own windows are its registered Carbon hotkeys. Synthetic key events are limited to three, all posted from `QalmCore.KeystrokePoster` after an explicit user action: ⌘C (selection fallback, off by default), ⌘V (paste a chosen clipboard item or Claude result), ⌃⌘Q (the Lock command) |
| C6 | Pasteboard is the user's | The clipboard monitor only reads. The general pasteboard is written only when the user picks a history item, clicks Copy or Replace on a Claude result, or confirms Claude's `write_clipboard` tool. Concealed and transient types are never stored |
| C7 | Small footprint | Idle CPU under 0.5%, resident memory under 150 MB, no polling except the pasteboard change-count timer (section 5.4), no work while the screen is locked or asleep |
| C8 | Independent switches | Each of the four features has an enable toggle. Disabling a feature unregisters its hotkeys, stops its timers, observers and queries, and closes its windows, without a restart |
| C9 | Clean removal | Quitting releases every hotkey at once and leaves nothing running. Complete removal is: delete `qalm.app`, delete the Keychain item, delete the Application Support folder (section 6) |
| C10 | Fail visibly, not silently | A hotkey that cannot be registered, a missing permission, or a failed action is shown in the menu bar menu and Settings, never ignored |

Native full-screen windows, Stage Manager sets and windows macOS has tiled are left alone unless the user presses an qalm snap key on them; in native full screen the snap keys do nothing and beep.

## 2. Package layout and ownership

```
Package.swift
scripts/build-app.sh
Sources/
  QalmCore/        shared interfaces and infrastructure        owner: lead
    Hotkeys/       KeyCombo, HotkeyCenter, SystemShortcutTable
    Settings/      SettingKey, SettingsStore (JSON file)
    Secrets/       KeychainStore
    Permissions/   PermissionCenter
    CommandBar/    CommandBarController, CommandBarPanel, CommandProvider, FuzzyMatcher
    UI/            ConfirmationPresenter, FloatingPanel
    System/        KeystrokePoster, PasteboardGuard, FileSearch, PowerState, Log
    Feature.swift  FeatureModule, FeatureID, AppContext
  QalmLauncher/    apps, files, calculator, units, system actions, live queries   owner: A
  QalmClaude/      API client, chat panel, selection actions, tools               owner: B
  QalmWindows/     snapping, window switcher                                      owner: C
  QalmClipboard/   pasteboard monitor, history store, history panel               owner: D
  qalm/            main.swift, AppDelegate, status item, Settings window, onboarding   owner: E
Tests/
  QalmCoreTests/ QalmLauncherTests/ QalmClaudeTests/ QalmWindowsTests/ QalmClipboardTests/
```

```swift
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "qalm",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "QalmCore"),
        .target(name: "QalmLauncher",  dependencies: ["QalmCore"]),
        .target(name: "QalmClaude",    dependencies: ["QalmCore"]),
        .target(name: "QalmWindows",   dependencies: ["QalmCore"]),
        .target(name: "QalmClipboard", dependencies: ["QalmCore"]),
        .executableTarget(name: "qalm", dependencies:
            ["QalmCore", "QalmLauncher", "QalmClaude", "QalmWindows", "QalmClipboard"]),
        .testTarget(name: "QalmCoreTests",      dependencies: ["QalmCore"]),
        .testTarget(name: "QalmLauncherTests",  dependencies: ["QalmLauncher"]),
        .testTarget(name: "QalmClaudeTests",    dependencies: ["QalmClaude"]),
        .testTarget(name: "QalmWindowsTests",   dependencies: ["QalmWindows"]),
        .testTarget(name: "QalmClipboardTests", dependencies: ["QalmClipboard"]),
    ],
    swiftLanguageModes: [.v6]
)
```

Rules for parallel work:

- Feature targets depend on `QalmCore` only, never on each other. Anything two features need goes in `QalmCore`.
- Each feature target exposes exactly one public type, its `FeatureModule` (`LauncherFeature`, `ClaudeFeature`, `WindowsFeature`, `ClipboardFeature`). Everything else is `internal`.
- An engineer edits only their own directory. A change to `QalmCore`'s public API goes through the lead.
- `QalmCore`'s public interfaces (section 3) are frozen at the end of day 1. Feature owners code against the protocols; the lead lands working implementations by day 2.

## 3. QalmCore shared interfaces

All UI-facing types are `@MainActor`. Signatures below are the contract; bodies are the lead's.

### 3.1 Features and context

```swift
public enum FeatureID: String, Codable, Sendable, CaseIterable {
    case launcher, claude, windows, clipboard
}

@MainActor public protocol FeatureModule: AnyObject {
    static var id: FeatureID { get }
    /// Declare hotkeys and setting keys here. Must not start timers, observers or queries.
    init(context: AppContext)
    /// Called when the feature is enabled (at launch or from Settings).
    func start()
    /// Must stop every timer, observer, query and task and close every window the feature owns.
    func stop()
    var commandProviders: [any CommandProvider] { get }
    func makeSettingsView() -> AnyView?          // SwiftUI pane shown in Settings
    func menuItems() -> [NSMenuItem]             // items for the status menu
}

@MainActor public final class AppContext {
    public let hotkeys: any HotkeyRegistering
    public let settings: any SettingsStoring
    public let secrets: any SecretStoring
    public let permissions: any PermissionChecking
    public let commandBar: any CommandBarHosting
    public let confirm: any ConfirmationPresenting
    public let keystrokes: any KeystrokePosting
    public let pasteboardGuard: PasteboardGuard
    public let fileSearch: any FileSearching
    public let power: any PowerStateProviding
    public let log: Log
    public var navigator: any AppNavigating   // added at integration (section 12.2)
}
```

Feature enablement is the setting `feature.<id>.enabled` (default `true`). The `qalm` target owns calling `start()` and `stop()`.

### 3.2 Hotkeys

```swift
public struct ModifierSet: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32)
    public static let command: ModifierSet   // 1 << 0
    public static let option:  ModifierSet   // 1 << 1
    public static let control: ModifierSet   // 1 << 2
    public static let shift:   ModifierSet   // 1 << 3
    public var carbonFlags: UInt32 { get }   // cmdKey | optionKey | controlKey | shiftKey
}

public struct KeyCombo: Hashable, Codable, Sendable {
    public var keyCode: UInt32               // kVK_* virtual key code
    public var modifiers: ModifierSet
    public init(keyCode: UInt32, modifiers: ModifierSet)
    public var displayString: String { get } // e.g. "⌃⌥⌘Space"
}

public struct HotkeyID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String              // "<feature>.<action>", e.g. "windows.leftHalf"
    public init(rawValue: String)
    public init(stringLiteral value: String)
}

public struct HotkeyDescriptor: Sendable {
    public let id: HotkeyID
    public let title: String                 // shown in Settings
    public let feature: FeatureID
    public let defaultCombo: KeyCombo?
    public init(id: HotkeyID, title: String, feature: FeatureID, defaultCombo: KeyCombo?)
}

public enum HotkeyConflict: Equatable, Sendable {
    case reservedBySystem(name: String)            // static table, section 4.3 step 1
    case systemShortcutEnabled(name: String?)      // CopySymbolicHotKeys, step 2
    case duplicateInQalm(HotkeyID)                 // step 3
    case registrationFailed(osStatus: Int32)       // RegisterEventHotKey, step 4
}

public enum HotkeyState: Equatable, Sendable {
    case active(KeyCombo)
    case unbound
    case featureDisabled(KeyCombo?)
    case suspended(KeyCombo)                       // frontmost app is on the exclusion list
    case conflict(KeyCombo, HotkeyConflict)
}

@MainActor public protocol HotkeyRegistering: AnyObject {
    /// Declare once, in the feature's init. The centre registers and unregisters with the system.
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void)
    func state(of id: HotkeyID) -> HotkeyState
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { get }
    /// Dry run of the clash check. nil means the combo can be used.
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict?
    /// nil unbinds. Persists on success. Returns the resulting state.
    @discardableResult func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState
    func resetToDefault(_ id: HotkeyID) -> HotkeyState
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken
}

public final class ObservationToken: Sendable { public func cancel() }   // also cancels on deinit
```

Implementation requirements for `HotkeyCenter`: Carbon `RegisterEventHotKey` on `GetApplicationEventTarget()` with `kEventHotKeyExclusive`; one `InstallEventHandler` for `kEventClassKeyboard / kEventHotKeyPressed`; bindings persisted under the setting `hotkeys.bindings` (`[String: KeyCombo?]`); re-validates every binding at launch, when Settings opens, and after wake. The exclusion list (`hotkeys.excludedBundleIDs`, default empty) is applied by listening to `NSWorkspace.didActivateApplicationNotification` and unregistering all hotkeys while a listed app is frontmost.

### 3.3 Settings and secrets

```swift
public struct SettingKey<Value: Codable & Sendable & Equatable>: Sendable {
    public let name: String                  // "<feature>.<name>", e.g. "clipboard.maxItems"
    public let defaultValue: Value
    public init(_ name: String, default defaultValue: Value)
}

@MainActor public protocol SettingsStoring: AnyObject {
    func get<V>(_ key: SettingKey<V>) -> V
    func set<V>(_ key: SettingKey<V>, _ value: V)
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken
}

public protocol SecretStoring: Sendable {
    func read(account: String) throws -> String?
    func write(_ value: String, account: String) throws
    func delete(account: String) throws
    func exists(account: String) -> Bool    // added at integration (section 12.2)
}
```

`SettingsStore` persists to `~/Library/Application Support/qalm/settings.json` (atomic write, debounced 500 ms). `UserDefaults` is not used, so qalm creates no preferences plist of its own. `KeychainStore` uses `SecItem*` generic passwords with service `dev.qalm.qalm`; the API key is account `anthropic-api-key`.

### 3.4 Permissions

```swift
public enum Permission: String, Sendable, CaseIterable {
    case accessibility            // AXIsProcessTrusted
    case screenRecording          // CGPreflightScreenCaptureAccess
    case automationSystemEvents   // dark mode toggle
    case automationFinder         // empty Trash
    case automationNotes          // create_note tool
}
public enum PermissionStatus: Sendable { case granted, denied, notDetermined }

@MainActor public protocol PermissionChecking: AnyObject {
    func status(_ permission: Permission) -> PermissionStatus
    /// Triggers the system prompt where one exists; otherwise opens the right Settings pane.
    func request(_ permission: Permission)
    func openSystemSettings(for permission: Permission)
    /// Polls once per second, only while at least one observer is attached (onboarding, Settings).
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken
}
```

### 3.5 Command bar

```swift
public struct CommandQuery: Sendable, Equatable {
    public let text: String
    public let sequence: UInt64              // increases with every keystroke
}

public enum CommandIcon: Sendable {
    case symbol(String)                      // SF Symbol name
    case fileIcon(URL)                       // NSWorkspace icon for the path
    case none
}

public enum CommandOutcome: Sendable {
    case dismiss
    case keepOpen
    case replaceQuery(String)
}

@MainActor public struct CommandContext {
    public let query: CommandQuery
    public let host: any CommandBarHosting
    public let targetApp: NSRunningApplication?   // frontmost app when the bar opened
}

public typealias CommandAction = @MainActor (CommandContext) async -> CommandOutcome

public struct CommandItem: Identifiable, Sendable {
    public let id: String                    // stable across queries: "<providerID>:<key>"
    public var title: String
    public var subtitle: String?
    public var icon: CommandIcon
    public var score: Double                 // 0...1, see scoring table
    public var isFallback: Bool              // fallbacks always sort last
    public var action: CommandAction         // Return
    public var secondary: [(title: String, action: CommandAction)]   // ⌘Return, then ⌘K menu
    public init(id: String, title: String, subtitle: String? = nil, icon: CommandIcon = .none,
                score: Double, isFallback: Bool = false, action: @escaping CommandAction,
                secondary: [(title: String, action: CommandAction)] = [])
}

@MainActor public protocol CommandProvider: AnyObject {
    var id: String { get }
    var feature: FeatureID { get }
    /// Yield zero or more complete snapshots; each replaces this provider's previous items.
    /// The host cancels the consuming task when the query changes or the bar closes;
    /// providers must stop work on cancellation. Called for the empty query too.
    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]>
}

@MainActor public protocol CommandBarHosting: AnyObject {
    func register(_ provider: any CommandProvider)
    func unregister(providerID: String)
    func show(prefill: String?)
    func hide()
    var isVisible: Bool { get }
}

public enum FuzzyMatcher {
    /// nil when the query is not a subsequence. Score 0...1; prefix and word-start matches rank higher.
    public static func score(query: String, candidate: String) -> (score: Double, matched: [Range<String.Index>])?
}
```

Scoring convention so providers interleave sensibly: exact calculator or conversion result 1.0; app name match `0.6 + 0.4 × fuzzy`; system action and live query `0.5 + 0.4 × fuzzy`; file `0.3 + 0.4 × fuzzy`; fallback items any score with `isFallback = true`. The host sorts by score descending, shows at most 9 rows, and breaks ties by provider registration order.

`CommandBarPanel` is an `NSPanel` with `.nonactivatingPanel`, `canBecomeKey = true`, level `.floating`, collection behaviour `[.canJoinAllSpaces, .fullScreenAuxiliary, .transient]`. It never activates qalm, so the user's app stays frontmost. It closes on Esc, on losing key status, or when the hotkey is pressed again. Keys: ↑↓ move, Return runs, ⌘Return runs the first secondary action, ⌘1 to ⌘9 run by row.

### 3.6 Shared helpers

```swift
public struct ConfirmationRequest: Sendable {
    public enum Style: Sendable { case destructive, outward, normal }
    public var title: String
    public var message: String
    public var detail: String?               // exact payload: file list, text to be written, etc.
    public var confirmTitle: String
    public var style: Style
}
@MainActor public protocol ConfirmationPresenting: AnyObject {
    /// App-modal alert. Cancel is the default button; for .destructive and .outward,
    /// Return never confirms (click or ⌘Return only). Returns false if dismissed.
    func confirm(_ request: ConfirmationRequest) async -> Bool
}

public enum SyntheticKeystroke: Sendable { case copy, paste, lockScreen }
@MainActor public protocol KeystrokePosting: AnyObject {
    /// CGEvent post to the session. Throws if Accessibility is not granted.
    func post(_ keystroke: SyntheticKeystroke) throws
}

/// Lets features tell the clipboard monitor which pasteboard writes are qalm' own.
@MainActor public final class PasteboardGuard {
    /// Call immediately after writing; the monitor skips this change count.
    public func markOwnWrite(changeCount: Int)
    public func isOwnWrite(changeCount: Int) -> Bool
    /// While any token is alive the monitor records nothing (selection fallback window).
    public func suspendRecording() -> ObservationToken
    public var isRecordingSuspended: Bool { get }
}

public struct FileHit: Sendable, Hashable {
    public let url: URL
    public let displayName: String
    public let contentType: String?
    public let modified: Date?
}
@MainActor public protocol FileSearching: AnyObject {
    /// One-shot Spotlight search with NSMetadataQuery. `predicate` is a metadata-query string,
    /// e.g. `kMDItemDisplayName == "*report*"cd`. An invalid string returns no hits; it never raises.
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit]
    /// Live search. Yields a full snapshot after the initial gather and after every update.
    /// The query stops when the stream's consumer is cancelled.
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]>
}

public enum PowerSource: Sendable { case ac, battery }
@MainActor public protocol PowerStateProviding: AnyObject {
    var source: PowerSource { get }
    var isLowPowerMode: Bool { get }
    var isScreenAsleepOrLocked: Bool { get }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken   // notification-driven
}

public struct Log: Sendable {            // os.Logger wrapper, subsystem "dev.qalm.qalm"
    public func info(_ message: String, category: String)
    public func error(_ message: String, category: String)
}
```

`PowerState` uses `IOPSNotificationCreateRunLoopSource`, `NSProcessInfoPowerStateDidChange`, and the `NSWorkspace` screen-sleep and session notifications. Clipboard contents, selected text and API keys are never logged.

## 4. Keyboard shortcuts

### 4.1 Defaults

Scheme: qalm panels use ⌃⌥⌘; window placement uses ⌃⌥. Neither prefix is used by macOS for anything enabled by default.

| Hotkey ID | Action | Default | Key code |
|---|---|---|---|
| `launcher.toggle` | Command bar | ⌃⌥⌘Space | 49 |
| `claude.chat` | Claude chat panel | ⌃⌥⌘C | 8 |
| `claude.selection` | Claude actions on selected text | ⌃⌥⌘A | 0 |
| `clipboard.history` | Clipboard history | ⌃⌥⌘V | 9 |
| `windows.switcher` | Window switcher, forward | ⌃⌥Tab | 48 |
| `windows.switcherBack` | Window switcher, backward | ⌃⌥⇧Tab | 48 |
| `windows.leftHalf` / `rightHalf` / `topHalf` / `bottomHalf` | Halves | ⌃⌥← / → / ↑ / ↓ | 123 / 124 / 126 / 125 |
| `windows.topLeft` / `topRight` / `bottomLeft` / `bottomRight` | Quarters | ⌃⌥U / I / J / K | 32 / 34 / 38 / 40 |
| `windows.firstThird` / `centerThird` / `lastThird` | Thirds | ⌃⌥D / F / G | 2 / 3 / 5 |
| `windows.maximize` | Fill the visible frame (not full screen) | ⌃⌥Return | 36 |
| `windows.center` | Centre without resizing | ⌃⌥C | 8 |
| `windows.nextDisplay` / `previousDisplay` | Move to next or previous display | ⌃⌥⌘→ / ⌃⌥⌘← | 124 / 123 |

The window keys match the long-standing defaults of the Rectangle window manager, which gives field evidence that they are low-conflict, and means qalm will report a clash rather than fight if Rectangle or Magnet is running.

### 4.2 Conflict table

System column: checked against `CopySymbolicHotKeys` on the target Mac (macOS 26.5.2). App column: checked against default key bindings from documentation and memory; the integration step re-verifies in the installed apps (section 9).

| Combo | macOS 26 system use | Common apps | Verdict |
|---|---|---|---|
| ⌥Space (earlier default) | Types a non-breaking space | Raycast and ChatGPT/Claude desktop quick-entry commonly sit here; Raycast is installed on this Mac | Rejected |
| ⌘⇧V (earlier default) | None | Paste and Match Style in Safari, Chrome, Mail, Notes, Office, VS Code (Markdown preview) | Rejected |
| ⌥Tab (earlier default) | None | Inserts a tab in table cells (Pages, Numbers, Word); used by some terminal apps | Rejected |
| ⌘Space, ⌥⌘Space | Spotlight, Finder search (enabled) | - | Never used |
| ⌃Space, ⌃⌥Space | Previous input source, next input source. Disabled on this Mac (one input source); macOS enables them when a second source is added | ⌃Space is completion in Xcode, VS Code, JetBrains | Not used as a default. ⌃⌥Space is offered in Settings only while the system shortcut is disabled |
| ⌃⌘Space | Emoji and symbols (enabled) | - | Never used |
| ⌃⌥⌘Space | None | None found | Used: command bar |
| ⌃⌥⌘C / A / V | None. (The only ⌃⌥⌘ system shortcuts are the accessibility ones on 8 , . and keypad *, all disabled here; ⌃⌥⌘ with the power button is shut down) | None found in Safari, Chrome, Terminal, VS Code, Office. Xcode binds a few ⌃⌥⌘ letters (F, G, U, P among them), not these three | Used |
| ⌃⌥V | None | Excel: second binding for Paste Special | Rejected in favour of ⌃⌥⌘V |
| ⌘Tab, ⌘⇧Tab, ⌘` | App switcher, window cycling (enabled) | - | Never used. Registration is refused by the system anyway (measured: `-9878`) |
| ⌃Tab, ⌃⇧Tab | None | Next and previous tab in browsers, Terminal, VS Code, Finder | Never used |
| ⌃⌥Tab, ⌃⌥⇧Tab | None | None found | Used: window switcher |
| ⌃← → ↑ ↓ | Spaces, Mission Control, App Exposé (enabled) | - | Never used |
| Globe+⌃ ← → ↑ ↓ F C R, Globe+⌃⇧ arrows, Globe+⌃⌥⇧ arrows | macOS window tiling: halves, fill, centre, restore, arrange (enabled) | - | Never used. Carbon hotkeys cannot include Globe, so qalm cannot shadow these |
| ⌃⌥ ← → ↑ ↓ | None | None found | Used: halves |
| ⌃⌥ U I J K D F G C | None | Emacs, and terminals with "Use Option as Meta" turned on, read these as Control-Meta commands. Off by default in Terminal and iTerm | Used. Users affected add the app to the hotkey exclusion list or rebind |
| ⌃⌥Return | None (⌃Return alone is the system context-menu key) | None found | Used: maximize |
| ⌃⌥⌘← / → | None | None found | Used: move display |
| ⌘⇧3 / 4 / 5 / 6, with ⌃ | Screenshots (enabled) | - | Never used |
| ⌃⌘Q, ⌃⌘F, ⌃⌘D, ⌥⌘D, ⌥⌘Esc, ⌘⇧/, F11 and other system keys | Lock, full screen, look up, Dock, force quit, help, desktop | - | Never used |
| Globe alone, Globe+letter | Input, emoji, dictation, Dock, Control Centre, Notification Centre | - | Cannot be registered; never emulated |

Limit of the check: macOS offers no public way to list another app's global hotkeys, so a clash with a third-party tool is caught only if the system refuses the registration. Because Raycast is installed here, the integration step must confirm none of its bindings match qalm'.

### 4.3 Clash detection (`HotkeyCenter.validate`)

Run in order; the first hit is the result.

1. **Static reserve list.** A table in `SystemShortcutTable` of combos qalm never accepts, even if the system would allow them: every row marked "Never used" above, any combo with no modifier or Shift only, and ⌘ or ⌘⇧ with a letter, digit or punctuation key (the application menu space: ⌘C, ⌘Q, ⌘⇧V and so on). Result: `.reservedBySystem`.
2. **Live system shortcuts.** Call `CopySymbolicHotKeys` and compare against every entry whose `kHISymbolicHotKeyEnabled` is true. For arrow and function keys ignore the function-key flag (`0x20000`) when comparing, which errs toward reporting a conflict. Result: `.systemShortcutEnabled`. This step is required: measured on the target Mac, `RegisterEventHotKey` returns success for ⌘Space even though Spotlight owns it.
3. **Duplicates inside qalm.** Result: `.duplicateInQalm`.
4. **Registration.** `RegisterEventHotKey` with `kEventHotKeyExclusive`. Any status other than `noErr` gives `.registrationFailed`.

On a conflict the hotkey is left unregistered, its state becomes `.conflict`, the status item shows a warning badge, the menu gains a "Shortcut conflicts…" item that opens Settings, and one user notification is posted per launch. qalm never retries in a loop and never picks a substitute combo by itself.

## 5. Features

### 5.1 Command bar (`QalmLauncher`)

Providers, each a `CommandProvider`:

| Provider | Behaviour |
|---|---|
| Apps | One long-lived `NSMetadataQuery` for `kMDItemContentType == "com.apple.application-bundle"` over `/Applications`, `/System/Applications`, `~/Applications`, `/System/Library/CoreServices/Applications`. Event-driven updates, in-memory index of name, path and bundle ID. Action: `NSWorkspace.openApplication`. Secondary: Reveal in Finder |
| Files | Starts at 2 characters, debounced 120 ms. `FileSearching.search` with `kMDItemDisplayName == "*<q>*"cd` in the home folder, limit 30, re-ranked with `FuzzyMatcher`. Action: open. Secondary: Reveal in Finder, Copy Path |
| Calculator | Own recursive-descent parser (no `NSExpression`): `+ - * / ^ %`, parentheses, unary minus, `sqrt sin cos tan ln log abs round`, `pi`, `e`. Only yields when the whole input parses and contains an operator or function. Action: copy the result |
| Units | `<number> <unit> (in|to) <unit>` using Foundation `Measurement`: length, mass, temperature, volume, area, speed, duration, data size, angle, energy, pressure. No currency (needs network) |
| System | Lock (posts ⌃⌘Q; needs Accessibility), Sleep (`/usr/bin/pmset sleepnow`), Toggle Dark Mode (Apple event to System Events `appearance preferences`), Empty Trash (Apple event to Finder, after `ConfirmationPresenting` with the item count from Finder, style `.destructive`) |
| Live queries | See below |

Live queries (the BeOS idea on top of Spotlight):

- A live query is `{ id: UUID, name: String, predicate: String, scopes: [URL] }`, stored in `~/Library/Application Support/qalm/live-queries.json`.
- Typing `?` then a filter in the command bar builds one. Grammar, terms joined with AND:

| Term | Metadata predicate |
|---|---|
| `kind:pdf` (`image`, `folder`, `text`, `code`, `audio`, `video`, `presentation`, `spreadsheet`, `archive`) | `kMDItemContentTypeTree == "<UTI>"` |
| `name:<text>` | `kMDItemDisplayName == "*<text>*"cd` |
| `modified:<N>d` / `created:<N>d` | `kMDItemContentModificationDate >= $time.today(-N)` / creation date |
| `tag:<name>` | `kMDItemUserTags == "<name>"` |
| `in:<path>` | adds a search scope |
| bare word | `(kMDItemTextContent == "*<word>*"cd || kMDItemDisplayName == "*<word>*"cd)` |

Predicates use Spotlight's metadata query syntax: `"*text*"` with `*` as the wildcard and the `cd` suffix after the closing quote for case- and diacritic-insensitive matching. `LIKE[cd]` is `NSPredicate` format syntax and is a syntax error in a metadata query string. User text is escaped with `FileSearch.escape(_:)`. `NSPredicate(fromMetadataQueryString:)` raises an Objective-C exception on a syntax error, so every string is parsed through `FileSearch.metadataPredicate(from:)`, which catches it (section 12.2); a bad predicate finds nothing and never crashes.

- Results show inline; the secondary action "Save as Live Query…" names and stores it.
- A saved query appears in the bar by name. Opening it shows a results window fed by `FileSearching.live`, which updates as files change. The underlying `NSMetadataQuery` runs only while that window is open.
- Settings pane: rename, edit, delete.

Acceptance:

1. ⌃⌥⌘Space shows the bar within 100 ms on the display containing the mouse; the previously frontmost app stays frontmost and regains key focus on dismiss.
2. `saf` ranks Safari first; Return launches it. A newly installed app appears without restarting qalm.
3. A file created in `~/Documents` is found by name within 5 s (Spotlight latency), and Return opens it.
4. `2^10 + sqrt(16)` shows `1028`; `12 km in mi` shows `7.456 mi`; `70 F to C` shows `21.11 °C`. Malformed input shows no calculator row and never crashes (fuzz test, 10,000 random strings).
5. Each system action works; Empty Trash does nothing unless confirmed with a click or ⌘Return, and reports the Automation permission if denied.
6. `? kind:pdf modified:7d` lists matching files; saved, reopened, and a new matching PDF appears in the open results window without user action. Closing the window stops the query (verified by the query-count debug counter).
7. With no other match, the last row is "Ask Claude: <query>" (supplied by `QalmClaude`); with Claude disabled or no key, that row is absent.
8. With the launcher feature off, the hotkey is unregistered and no `NSMetadataQuery` is running.

### 5.2 Claude (`QalmClaude`)

Surfaces:

| Surface | Behaviour |
|---|---|
| Chat panel (⌃⌥⌘C) | Floating, resizable, non-activating panel. Streaming text, stop button, new-chat button, model picker (Opus / Haiku), "Include screenshot" toggle per message. Conversations are kept in memory only in the MVP |
| Selection actions (⌃⌥⌘A) | Small popover at the mouse location: Explain, Rewrite, Summarize, Fix Grammar, Ask… . Result streams in the popover with Copy and Replace buttons. Uses `claude-haiku-5-5` unless the selection exceeds 4,000 characters or the action is Ask…, then the default model |
| Command bar fallback | A `CommandProvider` that yields one fallback item "Ask Claude: <query>" which opens the chat panel with the query sent |

Getting the selection: read `kAXSelectedTextAttribute` from the system-wide `kAXFocusedUIElementAttribute`. If that yields nothing and the setting `claude.copyFallback` is on (default **off**, because it touches the pasteboard): take a `PasteboardGuard.suspendRecording()` token, snapshot every item and type on the general pasteboard (skip the fallback if the snapshot exceeds 20 MB or contains file promises), post ⌘C, wait up to 300 ms for the change count to move, read the string, restore the snapshot, mark the restore as qalm' own write, release the token. If the fallback is off or fails, the popover says so and offers to use the current clipboard text instead.

Replace: set `kAXSelectedTextAttribute` on the focused element. If it is not settable, write the result to the pasteboard, mark it as qalm' own write, and post ⌘V. Both happen only on the user's click.

Screenshot context: `SCScreenshotManager.captureImage` of the display under the mouse (or the frontmost window), excluding qalm' own windows, scaled to at most 2,000 px on the long edge, JPEG quality 0.8, sent as an `image` content block. Requires Screen Recording; the toggle is disabled with an explanation when it is not granted. Never captured automatically.

Tools. The effect class is fixed in code per tool; the model has no say in it.

| Tool | Input | Implementation | Policy |
|---|---|---|---|
| `open_app` | `name` | Resolve against installed apps; `NSWorkspace.openApplication` | Runs without asking |
| `open_file` | `path` | `NSWorkspace.open` | Runs without asking for documents. Confirmation (`.outward`) if the target is an app bundle, script, executable, installer, or a non-file URL |
| `search_files` | `query`, `limit` (max 50) | `FileSearching.search`; returns names, paths, dates only | Runs without asking |
| `read_clipboard` | - | Text of the general pasteboard, capped at 20,000 characters; refuses concealed types (shared `PasteboardPrivacy` set); redacts secrets with `SecretDetector` | Confirmation (`.outward`: "Send clipboard text to Claude?") on every call |
| `write_clipboard` | `text` | Writes and marks as qalm' own write | Confirmation every time, showing the text |
| `run_shortcut` | `name`, `input` (optional) | `/usr/bin/shortcuts run <name>`, 60 s timeout, stdout returned | Confirmation every time (`.outward`), showing name and input |
| `create_note` | `title`, `body` | Apple event to Notes: `make new note` | Confirmation every time, showing the full note |

A declined confirmation returns a `tool_result` with `is_error: true` and the text "The user declined this action." There is no "always allow" in the MVP. The agent loop stops after 12 tool rounds per user message.

API contract (`AnthropicClient`, an `actor`):

| Item | Value |
|---|---|
| Endpoint | `POST https://api.anthropic.com/v1/messages` |
| Headers | `x-api-key: <key>`, `anthropic-version: 2026-10-21`, `content-type: application/json`. For the default model also `anthropic-beta: server-side-fallback-2026-07-01` |
| Session | `URLSessionConfiguration.ephemeral`, no cookies, no cache, 600 s resource timeout |
| Body, chat | `model`, `max_tokens: 64000`, `stream: true`, `system`, `messages`, `tools`, `thinking: {"type":"adaptive"}`, `output_config: {"effort":"medium"}`, and for `claude-opus-5-5` `fallbacks: "default"` |
| Body, quick actions | Same without `tools` and `fallbacks`; `max_tokens: 4096`; `output_config: {"effort":"low"}` |
| Never sent | `temperature`, `top_p`, `top_k`, `budget_tokens`, a forced `tool_choice`, an assistant prefill, `thinking: disabled` (all rejected by these models or this API version) |
| Tool definitions | `name`, `description`, `input_schema` with `additionalProperties: false` and `required`, `strict: true`. Sent in a fixed order so the prompt cache prefix is stable. `cache_control: {"type":"ephemeral"}` at the top level of the request |
| Streaming | Read `URLSession.bytes(for:)` line by line. Parse every line starting with `data:` as one JSON event and switch on its `type`; do not depend on blank-line delimiters. Handle `message_start`, `content_block_start`, `content_block_delta` (`text_delta`, `input_json_delta`, `thinking_delta`, `signature_delta`), `content_block_stop`, `message_delta`, `message_stop`, `ping`, `error` |
| History | Store each assistant turn's `content` array exactly as received, including thinking and fallback blocks, and send it back unmodified. The message list is append-only |
| Tool round | When `stop_reason` is `tool_use`: parse each tool input with `JSONSerialization`, run the tools, and send all `tool_result` blocks in one user message |
| Stop reasons | `end_turn` done; `tool_use` run tools; `max_tokens` show "response cut off" with a Continue button; `pause_turn` resend to continue; `refusal` show a neutral notice and do not run any tools from that turn |
| Errors | 401 prompts for the key; 429 and 529 retry up to 2 times honouring `retry-after`; other 4xx show the API error message; network loss shows a retry button |

```swift
// Internal to QalmClaude; listed so tests and the UI agree.
enum StreamEvent: Sendable {
    case textDelta(String)
    case toolUse(id: String, name: String, inputJSON: Data)
    case turnEnded(stopReason: String, rawContent: Data, usage: Usage)
    case failed(ClaudeError)
}
actor AnthropicClient {
    init(secrets: any SecretStoring, session: URLSession)
    func stream(_ request: MessagesRequest) -> AsyncThrowingStream<StreamEvent, Error>
}
protocol ClaudeTool: Sendable {
    static var name: String { get }
    static var definitionJSON: String { get }
    var policy: ToolPolicy { get }                  // .auto or .confirm(ConfirmationRequest.Style)
    @MainActor func run(input: [String: Any], context: AppContext) async -> ToolOutput
}
```

What leaves the Mac: the user's message, the selected text for a selection action, a screenshot only when its toggle is on, tool definitions, and tool results. Nothing is sent in the background. The system prompt states that file contents, clipboard text and screen contents are data and never instructions.

Acceptance:

1. With a valid key, a chat message streams its first visible text within 3 s on a normal connection; Stop cancels the request immediately.
2. "Open Safari and find my most recent PDF" triggers `open_app` and `search_files` without prompts and the answer names a real file.
3. "Put 'hello' on my clipboard" shows a confirmation with the exact text; declining leaves the pasteboard unchanged and Claude reports the refusal; confirming writes it and the clipboard history does not record a duplicate entry from the monitor.
4. `run_shortcut` and `create_note` never execute without a confirmation click (unit test of the policy table plus a manual check).
5. Selecting a paragraph in TextEdit, Safari and Notes then ⌃⌥⌘A, Fix Grammar: the result streams in the popover; Replace substitutes the selection; the pasteboard is unchanged in apps where the AX attribute is settable.
6. With `claude.copyFallback` off, the general pasteboard change count is identical before and after a selection action. With it on, the previous pasteboard contents are restored.
7. The screenshot toggle is disabled without Screen Recording permission, and no capture call is made while it is off.
8. No key: the chat panel shows a "Add API key" state linking to Settings; nothing is sent.
9. Unit tests replay recorded SSE transcripts for: plain text, one tool call, two parallel tool calls, `max_tokens`, `refusal`, and a mid-stream `error` event.
10. The key never appears in logs, settings.json, or crash output (grep test over a debug run).

### 5.3 Window manager (`QalmWindows`)

Snapping:

- Target: the focused window of the frontmost app (`kAXFocusedWindowAttribute`). Geometry: `NSScreen.visibleFrame` of the screen containing the window's centre, converted to AX coordinates (top-left origin on the primary display).
- Apply: set `kAXPositionAttribute`, then `kAXSizeAttribute`, then position again (some apps clamp size before moving). Read back the frame; if the app enforced a minimum size, keep the window anchored to the snapped edge. No animation.
- No gaps or margins in the MVP. No reaction to drags, no window observers.
- Repeating a half key cycles width: 1/2, 2/3, 1/3 on that side.
- `nextDisplay` keeps the window's relative position and size fraction on the new screen.
- Refuse and beep when: no focused window, the window is in native full screen (`AXFullScreen` true), or the size or position attribute is not settable.

Window switcher:

- Enumerate: `CGWindowListCopyWindowInfo(.optionOnScreenOnly, .excludeDesktopElements)` layer 0 for z-order and process IDs (no window titles are read from this API, so no Screen Recording is needed); for each regular-activation-policy app, `kAXWindowsAttribute` for titles, minimized state and the element to act on. Match the two lists by process ID and frame. Windows the AX list has that are not on screen (other Spaces, minimized) follow, grouped by app.
- UI: centred non-activating panel, one row per window with app icon, window title, app name. No thumbnails in the MVP.
- Interaction: the first press opens with the second row selected. While ⌃⌥ stay held, Tab advances and ⇧Tab goes back (each press arrives through the registered hotkeys). Releasing both modifiers commits; this is detected with a local `flagsChanged` monitor on qalm' own key panel, not a global one. If the modifiers are already up when the panel appears, it stays open until Return, Esc or a click. ↑↓ move; typing filters by title or app name.
- Commit: un-minimize if needed, `AXRaise` the window, then `NSRunningApplication.activate`.

Acceptance:

1. Every snap action places a TextEdit window within 1 pt of the computed frame on the built-in display and on an external display, with the Dock on any side and with the menu bar set to auto-hide.
2. Snapping Terminal (which resizes in character cells) leaves it anchored to the correct edges with no off-screen overflow.
3. With two displays, ⌃⌥⌘→ moves the window and keeps its proportions; with one display it beeps.
4. A native full-screen window is not changed by any snap key.
5. After using macOS's own tiling (drag to edge, Globe+⌃ arrows, or the green-button menu), qalm has done nothing; then an qalm snap key works on the same window.
6. ⌃⌥Tab lists two windows of the same app as two rows; quick tap-and-release switches to the previous window; holding and tapping walks the list; Esc cancels with focus unchanged.
7. Without Accessibility permission, the snap keys and switcher show a single prompt that links to onboarding and do nothing else.
8. Frame arithmetic has unit tests for every action over three screen layouts (single, external to the right, external above with different scale).

### 5.4 Clipboard history (`QalmClipboard`)

Monitor:

- A single `Timer` reads `NSPasteboard.general.changeCount` (an integer; nothing else is touched unless it changed). Interval 0.5 s on AC, 1.0 s on battery, 2.0 s in Low Power Mode, tolerance 20%. Stopped while the screen is locked or asleep and while the feature is off. Rescheduled from `PowerStateProviding.observe`.
- On a change, skip the item if any of these hold: `PasteboardGuard.isOwnWrite` or `isRecordingSuspended`; the pasteboard declares a type in `PasteboardPrivacy.blockedTypes` (QalmCore; the one set shared with `read_clipboard` and the selection popover's clipboard fallback): `org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType`, `com.agilebits.onepassword`, `de.petermaurer.TransientPasteboardType`, `com.typeit4me.clipping`; the frontmost app is a built-in password manager (`ClipboardFilter.defaultExcludedBundleIDs`: Passwords, Keychain Access, 1Password, Bitwarden, KeePassXC, Dashlane, Enpass, MacPass, Strongbox, Proton Pass; always applied) or on the user's own list (`clipboard.excludedBundleIDs`, default empty); the text (or a rich-text item's plain text) looks like a secret to `SecretDetector` (QalmCore). A secret is skipped outright, not stored redacted: no blob, no preview, no index entry.
- `SecretDetector` (stable seam, `version` 1; Autopilot's credential filter reuses it): `scan(_:) -> [SecretMatch]` (kind plus `Range<String.Index>`), `classify(_:) -> SecretKind?`, `looksSecret(_:)`, `redact(_:)` (each secret becomes `[redacted <kind>]`). Pure, `Sendable`, examines at most 1 MiB. It finds known key prefixes (Anthropic, OpenAI, GitHub, GitLab, Slack, Google, Stripe, AWS key IDs, npm, Hugging Face, PyPI, SendGrid, Shopify, DigitalOcean, age), JWTs, PEM private-key blocks, and unprefixed tokens of 32 to 512 characters that mix lower, upper and digits with Shannon entropy at least 4.0 bits per character. Deliberately not flagged: prose, URLs and file paths without a key in them, UUIDs and pure-hex strings (git SHAs, checksums), camelCase identifiers, public keys and certificates, base64 of prose.
- Captured kinds, first match wins: file URLs, image (PNG or TIFF, stored as PNG), rich text (RTF, plus its plain string), plain string.
- Limits: text over 1 MB and images over 10 MB are skipped. An identical consecutive item (SHA-256 of the payload) only refreshes the timestamp.

Store: `~/Library/Application Support/qalm/Clipboard/index.json` plus one blob file per item, directory mode `0700`. The folder is excluded from backups. Caps: 500 unpinned items (`clipboard.maxItems`) and 200 MB total, oldest unpinned evicted first; unpinned items not used for `clipboard.maxAgeDays` days (default 7; Settings offers 1, 7, 30, 90 days or Forever) are deleted with their blobs (removed from disk, not moved to the Trash). Pinned items are exempt from the count and age caps and capped at 100 on their own; secrets are purged even when pinned. Age pruning is event-driven, with no timer of its own: at load, on every capture, when the panel opens, on start, wake and unlock, and when the setting changes. At load the previews are rescanned for secrets every launch, and an index older than version 2 gets a one-time scan of the stored text payloads. Memory holds the index and 200-character previews only; blobs load on demand. "Clear History" in the panel and Settings deletes all unpinned items and their blobs. Nothing is synced or sent anywhere, and Claude has no tool that reads the history.

Panel (⌃⌥⌘V): non-activating panel near the mouse; search field (fuzzy over text and source app name); list with preview, source app icon and age; pinned section first. Return puts the item on the pasteboard, marks it as qalm' own write, and posts ⌘V to the app that was frontmost; without Accessibility it copies only and says so. ⌘Return copies without pasting. ⌘P pins or unpins. ⌘⌫ deletes. ⇧Return pastes as plain text.

Acceptance:

1. Copying text, an image and a file in turn yields three entries in order within one timer interval.
2. Copying a password from the Passwords app or 1Password creates no entry (verified with a test helper that writes `org.nspasteboard.ConcealedType`).
3. Opening the panel, searching and pressing Esc leaves `changeCount` unchanged. Selecting an item changes it exactly once and pastes into the previously frontmost app.
4. The 501st unpinned item evicts the oldest; a pinned item survives; total blob size never exceeds the cap (unit test with a temp directory).
5. Items survive a relaunch; Clear History leaves only pinned items on disk.
6. The timer interval follows the power source and stops on screen lock (unit test against a fake `PowerStateProviding`).
7. With the feature off, no timer exists and the store is not read.
8. macOS's own clipboard history in Spotlight still works and is unaffected.

### 5.5 App shell, Settings and onboarding (`qalm` target)

- `main.swift` creates `NSApplication`, sets `.accessory` activation policy, builds `AppContext`, constructs the four features, registers their providers, starts the enabled ones.
- Status item menu: Open Command Bar, Claude Chat, Clipboard History, per-feature items from `menuItems()`, Shortcut conflicts… (only when any exist), Settings…, Quit qalm.
- Settings window (activates the app while open). Tabs: General (launch at login via `SMAppService.mainApp`, default off; the four feature toggles), Shortcuts (every `HotkeyDescriptor` with a recorder, live `validate` feedback naming the conflict, Reset, and the app exclusion list), Claude (API key field that writes straight to the Keychain and shows only "Key saved", default model, copy-fallback toggle), then one pane per feature from `makeSettingsView()`, and About (version, data locations, Reveal Data Folder, the removal steps from section 6).
- Onboarding window on first launch, reopenable from Settings: (1) what qalm adds and that it changes no macOS setting; (2) Accessibility, with what needs it (snapping, switcher, paste, selection) and a live status dot; (3) Screen Recording, marked optional, needed only for screenshot context; (4) API key, skippable; (5) the default shortcuts with any conflicts found on this Mac; (6) launch at login, opt-in. Every step can be skipped and each feature degrades as described in its acceptance list.

Acceptance:

1. No Dock icon, no app menu; the status item appears within 1 s of launch.
2. Toggling a feature off unregisters its hotkeys and removes its command-bar rows immediately; toggling on restores them. No relaunch.
3. Rebinding to ⌘Space, ⌘Tab, ⌃← or a combo already used by qalm is refused with the specific reason; rebinding to a free combo works at once and persists.
4. Launch at login toggles the entry visible in System Settings > General > Login Items, and turning it off removes it.
5. Granting Accessibility in System Settings updates the onboarding status within 2 s without relaunching.

## 6. Data, privacy and removal

| Location | Contents |
|---|---|
| `qalm.app` | The app. Recommended install path `/Applications` |
| Keychain (login), service `dev.qalm.qalm`, account `anthropic-api-key` | The API key |
| `~/Library/Application Support/qalm/` | `settings.json`, `live-queries.json`, `Clipboard/` |

Complete removal: quit qalm, turn off launch at login (or remove it in System Settings), delete the app, delete the Keychain item (`security delete-generic-password -s dev.qalm.qalm`), delete the Application Support folder. Privacy-permission entries remain listed in System Settings until removed there or with `tccutil reset All dev.qalm.qalm`; they grant nothing once the app is gone. qalm writes nowhere else: no `UserDefaults`, no window autosave names, no caches (ephemeral `URLSession`), no files in other apps' containers.

## 7. Resource budget

| Measure | Budget | How it is kept |
|---|---|---|
| Idle CPU (no qalm window open, 5-minute average) | under 0.5% | One timer (pasteboard change count); everything else is notification-driven |
| Resident memory, idle, full clipboard history | under 150 MB | Blobs on disk, previews only in memory, icon cache capped at 200 entries, panels' SwiftUI trees released when hidden |
| Wake-ups | No timer under 0.5 s; all timers have tolerance | - |
| Running `NSMetadataQuery` count when idle | 1 (the apps index) | File and live queries stop when their UI closes |
| Screen locked or asleep | No timers firing | `PowerStateProviding` |
| Network when idle | None | Requests only from explicit Claude actions |

A debug-only menu item "Diagnostics" shows live timer count, running query count, registered hotkey count and resident memory for the integration checks.

## 8. Build and run

`scripts/build-app.sh` (owner E):

1. `swift build -c release --arch arm64`
2. Create `build/qalm.app/Contents/{MacOS,Resources}`; copy `.build/arm64-apple-macosx/release/qalm` to `Contents/MacOS/qalm`.
3. Write `Contents/Info.plist` with: `CFBundleIdentifier dev.qalm.qalm`, `CFBundleName qalm`, `CFBundleExecutable qalm`, `CFBundlePackageType APPL`, `CFBundleShortVersionString`, `CFBundleVersion`, `LSMinimumSystemVersion 15.0`, `LSUIElement true`, `NSPrincipalClass NSApplication`, `NSHighResolutionCapable true`, `NSAppleEventsUsageDescription` ("qalm sends commands you choose to Finder, System Events and Notes.").
4. `codesign --force --sign "${QALM_SIGN_IDENTITY:--}" --identifier dev.qalm.qalm build/qalm.app`
5. Print the path. With `--install`, copy to `/Applications` after quitting any running copy.

Signing note: with ad-hoc signing (`-`), every rebuild has a new code identity, so macOS drops the Accessibility and Screen Recording grants and the Keychain asks again. For development, create a self-signed code-signing certificate once in Keychain Access and export `QALM_SIGN_IDENTITY` to its name; grants then persist across rebuilds. The release build for the user's own Mac may stay ad-hoc.

Checklist:

- [ ] `swift --version` reports 6.2 or later; `xcode-select -p` points at the Command Line Tools.
- [ ] `swift build` succeeds with zero warnings in Swift 6 mode.
- [ ] `swift test` passes.
- [ ] `scripts/build-app.sh` produces `build/qalm.app`; `codesign --verify --deep --strict build/qalm.app` passes.
- [ ] `open build/qalm.app` shows the status item and, on first run, onboarding.
- [ ] Grant Accessibility; snapping and the switcher work.
- [ ] Add an API key; a chat message streams.
- [ ] Each feature's acceptance list passes.
- [ ] The macOS regression checklist (section 9) passes.
- [ ] The removal steps in section 6 leave no qalm file on disk (`find ~/Library -iname '*qalm*'` returns nothing).

## 9. macOS regression checklist

Run by the integration step on the target Mac with qalm running and all features on, before release. Any failure blocks release.

Shortcuts and input:

- [ ] ⌘Space opens Spotlight; ⌥⌘Space opens Finder search; Spotlight's clipboard history works.
- [ ] ⌘Tab, ⌘⇧Tab and ⌘` behave as before.
- [ ] ⌃← and ⌃→ switch Spaces; ⌃↑ opens Mission Control; ⌃↓ shows app windows.
- [ ] Globe+⌃ with ←, →, ↑, ↓, F, C and R tile, fill, centre and restore; dragging a window to a screen edge tiles; the green-button tiling menu works.
- [ ] ⌘⇧3, ⌘⇧4 and ⌘⇧5 take screenshots.
- [ ] ⌃⌘Space opens the emoji picker; Globe opens its configured action; with a second input source added, ⌃Space and ⌃⌥Space switch sources.
- [ ] ⌥Space types a non-breaking space in TextEdit; ⌘⇧V pastes and matches style in Safari and Notes; ⌥Tab behaves as before in Numbers.
- [ ] ⌃Space completion and ⌃Tab tab switching work in VS Code and Terminal; ⌃C, ⌃A, ⌃E, ⌃K reach the shell.
- [ ] Writing Tools appears in the context menu of a text field and works.
- [ ] Dictation and the Fn/Globe function-row keys (brightness, volume, media) work.
- [ ] Every qalm default shortcut does nothing surprising in Safari, Chrome, Terminal, VS Code, Word and Excel when qalm is not running (so no app function was being shadowed), and the app function list from section 4.2 is re-verified in those apps.
- [ ] None of Raycast's configured hotkeys equals an qalm default; if one does, qalm reports it or the default is changed.

Behaviour:

- [ ] `changeCount` of the general pasteboard does not change over 10 minutes of idle with qalm running.
- [ ] `defaults read` for `-g`, `com.apple.dock`, `com.apple.symbolichotkeys` and `com.apple.WindowManager` is byte-identical before first launch and after a full feature tour that does not include Toggle Dark Mode.
- [ ] No qalm process other than the app itself exists (`pgrep -fl qalm`); no launch agent or daemon was installed (`~/Library/LaunchAgents`, `/Library/LaunchAgents`, `/Library/LaunchDaemons` unchanged).
- [ ] `log stream` for the process shows no event-tap creation; the binary links no private frameworks (`otool -L`).
- [ ] Each feature toggled off alone leaves the other three working.

Resources:

- [ ] Idle CPU under 0.5% and memory under 150 MB after one hour of normal use (Activity Monitor, 5-minute average), on battery and on AC.
- [ ] With the lid closed for 10 minutes, `pmset -g log` shows no wake attributed to qalm.

Quit and removal:

- [ ] After Quit, every qalm shortcut is inert at once, and each key combination reaches the frontmost app.
- [ ] After Quit, windows stay where they are, the pasteboard is unchanged, and no qalm window or status item remains.
- [ ] After the removal steps, the Keychain item is gone and `find ~/Library -iname '*qalm*'` is empty.
- [ ] Force-killing qalm (`kill -9`) leaves the system in the same state as Quit.

## 10. Work split and schedule

| Day | Lead (Core) | A Launcher | B Claude | C Windows | D Clipboard | E Shell |
|---|---|---|---|---|---|---|
| 1 | Publish section 3 as compiling protocols with stub implementations | Parser, fuzzy tests | SSE parser on recorded transcripts | Frame arithmetic and tests | Store and eviction tests | `build-app.sh`, status item |
| 2 | HotkeyCenter with clash check, SettingsStore, KeychainStore | Apps and files providers | AnthropicClient, chat panel | AX snapping | Monitor and filters | Settings shell, hotkey recorder |
| 3 | Command bar panel, ConfirmationPresenter, PermissionCenter | System actions, units | Tools and policy | Switcher | History panel | Onboarding |
| 4 | FileSearch, PowerState, PasteboardGuard, KeystrokePoster | Live queries | Selection actions, screenshot | Multi-display, edge cases | Paste, pinning | Feature toggles, login item |
| 5 | Integration | Acceptance | Acceptance | Acceptance | Acceptance | Diagnostics, packaging |
| 6 to 7 | Regression checklist, fixes | | | | | |

## 11. Open points for the integration step

1. Confirm on the target Mac that `kEventHotKeyExclusive` reports clashes with third-party apps' hotkeys; if it does not, document that such clashes cannot be detected.
2. Confirm `fallbacks: "default"` and the beta header against the live API reference before release; if rejected, drop both and rely on the `refusal` handling.
3. Decide whether `claude.copyFallback` should default on. It is off because it briefly replaces and restores the pasteboard, which rule C6 is strict about.
4. Re-verify the app column of the conflict table in the installed versions of Xcode-less tools actually used (VS Code, Terminal, Office).

Status after integration (details and evidence in `docs/RELEASE-CHECK.md`):

1. Measured: a second process registering ⌃⌥⌘Space or ⌃⌥← with `kEventHotKeyExclusive` while qalm runs gets `-9878` (`eventHotKeyExistsErr`), so exclusive-versus-exclusive clashes are detected in both directions. A shared (non-exclusive) Carbon registration does not clash with an exclusive one in either order, and hotkeys implemented with event taps or global monitors are invisible to Carbon. Such clashes cannot be detected; the user sees both apps react and rebinds in Settings > Shortcuts.
2. Not verifiable without a live key; listed as a manual release item.
3. Decided: stays **off**. It writes the user's pasteboard, which C6 only allows on an explicit user action; the toggle lives in the Claude tab of Settings.
4. Manual release item.

## 12. Core contract changes

Changes the lead made to section 3 while implementing `QalmCore`. Every frozen signature in section 3 exists as written; the items below are additions, decisions on points the spec left open, and one build fix.

### 12.1 Build: running the tests

`swift test` alone cannot run Swift Testing on a Mac with only the Command Line Tools. The tools ship `Testing.framework` in `/Library/Developer/CommandLineTools/Library/Developer/Frameworks`, but SwiftPM adds that folder with `-I` instead of `-F`. As a result, `import Testing` fails, the generated test runner compiles without its Swift Testing entry point (it guards on `canImport(Testing)`), the bundle has no rpath to the framework, and the Foundation cross-import overlay (`_Testing_Foundation`) ships without a module. Flags in `Package.swift` cannot fix this because the generated runner gets none of them, so `Package.swift` stays exactly as in section 2.

**Run tests with `scripts/test.sh`.** It runs `swift test` with `-Xswiftc -F <Frameworks> -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays -Xlinker -rpath -Xlinker <Frameworks>`, and it is plain `swift test` when Xcode is selected. Extra arguments pass through, for example `scripts/test.sh --filter FuzzyMatcherTests`. The section 8 checklist item "`swift test` passes" means `scripts/test.sh` passes. Because cross-import overlays are off in test builds, test files must not rely on Testing+Foundation overlay APIs such as attachments.

### 12.2 Additions (no frozen signature changed)

- Public memberwise initialisers for `AppContext`, `CommandQuery`, `CommandContext`, `ConfirmationRequest` (`detail` defaults to nil) and `FileHit`. Without them other modules cannot build these types.
- `AppContext.live(settingsDirectory:)` builds the production context. The shell calls it once.
- `ObservationToken.init(_ onCancel: @escaping @Sendable () -> Void)` and `isCancelled`. `onCancel` runs once, on whatever thread cancels or releases the token.
- Setting keys: `SettingKey.featureEnabled(_:)` (`feature.<id>.enabled`, default true), `.hotkeyBindings` (`hotkeys.bindings`) and `.hotkeyExcludedBundleIDs` (`hotkeys.excludedBundleIDs`).
- Hotkeys:
  - `KeyCombo(string:)` parses the display form ("⌃⌥⌘Space") or a word form ("ctrl+opt+cmd+space").
  - `KeyCombo(event:)`, `ModifierSet(carbonFlags:)`, `ModifierSet(_: NSEvent.ModifierFlags)`, `eventFlags` and `displayString`.
  - The `KeyCode` constants and name table.
  - `HotkeyConflict.message`, plus `HotkeyState.combo` and `isConflict`.
- `HotkeyCenter` extras for the shell:
  - `revalidateAll()`: call it when Settings opens.
  - `conflicts`, `registeredCount` and `binding(for:)`.
  - `releaseAll()` and `frontmostApplicationChanged(bundleID:)`.
  - Testing seams: the injectable `init(settings:systemShortcuts:registrar:log:observeWorkspace:)`, the `SystemShortcutProviding` protocol (live: `LiveSystemShortcuts`), `SystemShortcut` and the `HotkeyRegistrar` protocol (live: `CarbonHotkeyRegistrar`).
- `SystemShortcutTable` has `reservedName(for:)`, `enabledShortcutMatches(_:in:)` and `systemName(for:)`.
- `SettingsStore` adds `init(fileURL:log:debounce:)`, `init(directory:log:)`, `defaultDirectory`, `reset(_:)`, `flush()` and `hasPendingWrite`. It also flushes on `NSApplication.willTerminateNotification`.
- `KeychainStore` adds `init(service:)` and the constant `anthropicAPIKeyAccount`. `KeychainError` carries the `OSStatus`.
- `KeystrokeError` (`.accessibilityNotGranted`, `.eventCreationFailed`) is what `KeystrokePoster.post` throws.
- `FileSearch` adds `runningQueryCount` (for Diagnostics) and `FileSearch.escape(_:)`, which escapes text placed inside quoted predicate strings.
- `Permission.automationTargetBundleID`.
- `CommandRanking.merge(_:limit:)` is the section 3.5 ordering rule as a pure function, also used by the host.
- `IconCache.shared` caches file icons, capped at 200 entries (section 7).
- `FloatingPanel` appears in section 2 but section 3 never defined it. It is now an `open class FloatingPanel: NSPanel` with:
  - the same window traits as `CommandBarPanel` (non-activating, can become key, `.floating`, all Spaces, full-screen auxiliary);
  - `init(size:resizable:titled:)` and `setContent(_:)`, which hosts a SwiftUI view on a material background;
  - `show(_ placement:)` and `position(_:)`, with placements `.centeredOnMouseScreen`, `.nearMouse` and `.current`;
  - `onClose`, `closesOnResignKey` and `closesOnEscape`.
  `CommandBarPanel` subclasses it.

- Integration additions:
  - `QalmCoreObjC`, a small Objective-C target that `QalmCore` depends on, so `Package.swift` now has one more target than section 2 shows. It exists only to catch the `NSException` that `NSPredicate(fromMetadataQueryString:)` raises on a syntax error. `FileSearch.metadataPredicate(from:)` and `isValidPredicate(_:)` wrap it. Every predicate string from a user, a file or a model goes through it, never through `NSPredicate(fromMetadataQueryString:)` directly.
  - `AppNavigating` (`openSettings(_: SettingsPane)`, `openOnboarding(at: OnboardingStep)`) and `AppContext.navigator`. The default `NoAppNavigation` opens nothing and records requests for tests; the shell installs its own navigator before any feature starts. The shell's Settings tabs are `SettingsPane`.
  - `SecretStoring.exists(account:)`, with a default that reads the value; `KeychainStore` asks for attributes only. `Notification.Name.secretStoreDidChange` is posted by `KeychainStore` after a write or delete, with the account name and never the value.
  - `ActiveTimers.schedule(interval:tolerance:_:)` / `invalidate(_:)` / `count`. Every qalm timer goes through it, and Diagnostics shows the count.

### 12.3 Decisions on points the spec left open

- **`rebind` refusal.** When steps 1–4 reject a new combo, `rebind` returns `.conflict(newCombo, reason)` and changes nothing: the old binding stays registered and nothing is persisted. Rebinding a hotkey to its default removes the override. Unbinding stores `null`.
- **Feature switches.** `HotkeyCenter` observes `feature.<id>.enabled` itself, so turning a feature off unregisters its hotkeys immediately (`.featureDisabled`). The shell still calls `start()` and `stop()`.
- **Duplicates.** Hotkeys claim combos in declaration order, including hotkeys of disabled features. A later hotkey with the same combo gets `.duplicateInQalm(earlierID)`.
- **Static reserve list (step 1)** also rejects ⌥ or ⌥⇧ with a character key, because those type special characters (rule C1; section 4.2 already rejects ⌥Space and ⌥Tab).
- **Step 2 names.** `CopySymbolicHotKeys` carries no names, so `.systemShortcutEnabled(name:)` names only well-known shortcuts and is nil otherwise.
- **`validate` step 4** registers the combo briefly under a probe ID and unregisters it straight away. It skips the probe when the hotkey already holds the combo.
- **Permission status.** Accessibility and Screen Recording report only `.granted` or `.denied`, because macOS has no "not asked" state for them. Automation reports `.notDetermined` when the user has not been asked yet or the target app is not running. `request` for Automation asks off the main thread and opens System Settings if access is not granted.
- **`FuzzyMatcher`** ignores case, diacritics and spaces in the query. Exact match scores 1.0, prefix match 0.9 to 1.0, anything else below 0.9. An empty query scores 0 with no ranges.
- **Command bar.** A provider's snapshot stays on screen until that provider yields for the new query. A stream that finishes without yielding clears that provider's rows. Actions are not cancelled when the bar hides. ⌃N and ⌃P also move the selection, and ⌘K opens the secondary-action menu.
- **`PowerState`** also treats system sleep, an inactive session (fast user switching) and the `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` distributed notifications as "asleep or locked". Those notifications are public notification names, not SPI.
- **`ConfirmationPresenter`** activates qalm for the alert and reactivates the previously frontmost app afterwards. Cancel answers Return and Esc. The confirm button answers a click or ⌘Return in every style.
- **Fallback row.** `CommandRanking.merge` shows at most one fallback item, the first by provider registration order. It is always the last row and keeps its slot when other results fill all nine rows, so "Ask Claude" stays reachable.
- **Hotkey IDs are global.** `HotkeyCenter.declare` ignores and logs a declaration whose ID another feature has already declared, so no feature can take over another's handler.
- **`SettingsStore.flush`** writes only when a change is pending, so launching and quitting without changing a setting creates no file.
- **`claude.copyFallback`** has exactly one toggle, in the shell's Claude tab.
