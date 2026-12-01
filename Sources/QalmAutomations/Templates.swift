import Foundation
import QalmCore

/// The built-in templates of spec 10B.6. They ship disabled and untrusted; "needs" lists what
/// the user must supply or grant before the rule can be switched on. Empty parameters are the
/// missing pieces: switching on asks for them (`AutomationEngine.setupProblems`).
public struct RuleTemplate: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let summary: String
    /// What it needs, in words (spec 10B.6 "Needs").
    public let needs: String
    /// Leaves beyond the trigger's that must exist on this Mac.
    public let requiredLeaves: [MetricID]
    let build: @Sendable () -> Rule

    public func makeRule() -> Rule {
        var rule = build()
        rule.id = UUID().uuidString
        rule.enabled = false
        rule.trust = nil
        rule.createdBy = .template
        rule.template = id
        return rule
    }
}

public enum RuleTemplates {
    public static func template(_ id: String) -> RuleTemplate? { all.first { $0.id == id } }

    public static let all: [RuleTemplate] = [
        RuleTemplate(
            id: "lowBattery", title: "Low battery: dim and alert",
            summary: "Unplugged and battery below 20%: dim one step and show an Island alert.",
            needs: "Nothing", requiredLeaves: ["power.source"]) {
                Rule(name: "Low battery: dim and alert",
                     trigger: Trigger(type: "battery.below", params: ["percent": .number(20)]),
                     conditions: [.leaf("power.source", .equal, .string("battery"))],
                     actions: [ActionSpec(verb: "control.dim", params: ["step": .number(1)]),
                               ActionSpec(verb: "ambient.alert", params: ["text": .text("Battery at {battery.percent}")],
                                          continueOnError: true)])
            },
        RuleTemplate(
            id: "deskMode", title: "Desk mode",
            summary: "External display connects: apply a saved window layout.",
            needs: "A saved window layout", requiredLeaves: []) {
                Rule(name: "Desk mode",
                     trigger: Trigger(type: "display.externalConnected"),
                     actions: [ActionSpec(verb: "windows.applyLayout", params: ["layout": .text("")])])
            },
        RuleTemplate(
            id: "airpods", title: "AirPods: switch output",
            summary: "AirPods connect: switch the audio output to them.",
            needs: "The device", requiredLeaves: []) {
                Rule(name: "AirPods: switch output",
                     trigger: Trigger(type: "audio.airpodsConnected"),
                     actions: [ActionSpec(verb: "control.setAudioOutput", params: ["device": .text("")])])
            },
        RuleTemplate(
            id: "thermalWarning", title: "Thermal warning",
            summary: "Thermal state serious: show an Island warning naming the top CPU process.",
            needs: "The cpu.top reading to be available on this Mac", requiredLeaves: ["cpu.top"]) {
                Rule(name: "Thermal warning",
                     trigger: Trigger(type: "thermal.reaches", params: ["level": .string("serious")]),
                     actions: [ActionSpec(verb: "ambient.alert",
                                          params: ["text": .text("Mac is running hot. Top process: {cpu.top.name}")])])
            },
        RuleTemplate(
            id: "micInUse", title: "Microphone in use",
            summary: "Microphone starts being used: show an Island indicator and pause media.",
            needs: "Media pausing (control.pauseMedia), which ships only if it works on this Mac", requiredLeaves: []) {
                Rule(name: "Microphone in use",
                     trigger: Trigger(type: "mic.started"),
                     actions: [ActionSpec(verb: "ambient.alert", params: ["text": .text("Microphone in use")]),
                               ActionSpec(verb: "control.pauseMedia", continueOnError: true)])
            },
        RuleTemplate(
            id: "homeWiFi", title: "Home Wi-Fi: morning apps",
            summary: "Joined home Wi-Fi: open the morning apps.",
            needs: "Location permission; the network name; the apps", requiredLeaves: []) {
                Rule(name: "Home Wi-Fi: morning apps",
                     trigger: Trigger(type: "wifi.joined", params: ["ssid": .string("")]),
                     actions: [ActionSpec(verb: "launcher.open", params: ["target": .text("")])])
            },
        RuleTemplate(
            id: "idleKeepAwake", title: "Idle on battery: keep awake off",
            summary: "Idle for 30 minutes on battery: turn keep-awake off.",
            needs: "Nothing", requiredLeaves: ["power.source"]) {
                Rule(name: "Idle on battery: keep awake off",
                     trigger: Trigger(type: "idle.for", params: ["minutes": .number(30)]),
                     conditions: [.leaf("power.source", .equal, .string("battery"))],
                     actions: [ActionSpec(verb: "control.keepAwake", params: ["state": .choice("off")])])
            },
        RuleTemplate(
            id: "wrapUp", title: "Wrap up at 18:00",
            summary: "Weekdays at 18:00: show \"Wrap up\" and start a 10-minute timer.",
            needs: "Nothing", requiredLeaves: []) {
                Rule(name: "Wrap up at 18:00",
                     trigger: Trigger(type: "time.at", params: ["time": .string("18:00"), "weekdays": .string("2,3,4,5,6")]),
                     actions: [ActionSpec(verb: "ambient.alert", params: ["text": .text("Wrap up")]),
                               ActionSpec(verb: "time.startTimer", params: ["duration": .duration(seconds: 600)])])
            },
    ]
}
