import QalmCore
import SwiftUI

/// The Plan & Time panel: a header with the tab picker, the visible tab (only that one exists)
/// and a footer with context and key hints (design spec 2.2).
struct TimePanelView: View {
    @Bindable var model: TimePanelModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let panelSize = CGSize(width: 760, height: 540)
    static let minimumSize = CGSize(width: 680, height: 500)
    static let instrumentWidth: CGFloat = 340

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .animation(reduceMotion ? nil : NativeMotion.fade, value: model.tab)
            PanelFooter(context: model.footerContext, keyHints: keyHints)
        }
        .environment(\.windowActivity, model.isActive)
        .environment(\.lowPowerMode, model.lowPower)
        .background(tabShortcuts)
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
        .onAppear { model.reduceMotion = reduceMotion }
        .onChange(of: reduceMotion) { _, new in model.reduceMotion = new }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Plan & Time")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Picker("Tab", selection: $model.tab) {
                ForEach(TimePanelTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 8)
            Button {
                model.openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Time settings")
            .accessibilityLabel("Time settings")
            PanelCloseButton { model.close() }
        }
        .padding(.horizontal, NativeMetrics.padding + 4)
        .frame(height: 52)
    }

    @ViewBuilder private var content: some View {
        switch model.tab {
        case .timers: TimersTab(model: model).id(TimePanelTab.timers)
        case .stopwatch: StopwatchTab(model: model).id(TimePanelTab.stopwatch)
        case .focus: FocusTab(model: model).id(TimePanelTab.focus)
        case .schedule: ScheduleTab(model: model).id(TimePanelTab.schedule)
        }
    }

    /// ⌘1…⌘4 switch tabs.
    private var tabShortcuts: some View {
        ZStack {
            ForEach(TimePanelTab.allCases) { tab in
                Button(tab.title) { model.tab = tab }
                    .keyboardShortcut(KeyEquivalent(tab.key), modifiers: .command)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private var keyHints: [KeyHint] {
        switch model.tab {
        case .timers:
            model.book.timers.isEmpty
                ? [KeyHint(keys: ["↩"], action: "Start"), KeyHint(keys: ["↑↓"], action: "Adjust")]
                : [KeyHint(keys: ["↩"], action: "Start"), KeyHint(keys: ["Space"], action: "Pause"),
                   KeyHint(keys: ["⌫"], action: "Cancel"), KeyHint(keys: ["+"], action: "Add a minute")]
        case .stopwatch:
            [KeyHint(keys: ["Space"], action: "Start or stop"), KeyHint(keys: ["L"], action: "Lap"),
             KeyHint(keys: ["⌘", "⌫"], action: "Reset")]
        case .focus:
            [KeyHint(keys: ["⌘", "1…4"], action: "Tabs")]
        case .schedule:
            [KeyHint(keys: ["⌘", "1…4"], action: "Tabs")]
        }
    }
}
