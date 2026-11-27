pragma Singleton

// Power management: the power profile and the idle timers (screen off,
// suspend, shutdown), each timer set separately for AC and battery.
//
// The timers used to be swayidle's, fixed in niri/config.kdl; they are
// ext-idle-notify monitors here so the battery panel can change them
// without a rebuild. swayidle stays for the lock and before-sleep hooks,
// which are logind events and not timers. A timeout of 0 means never.
//
// The profile is power-profiles-daemon's (modules/nixos/hardware/laptop.nix).
// With `auto` on it follows the power source, as auto-cpufreq did: power
// saver on battery, performance on AC.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.UPower

Singleton {
    id: root

    readonly property var kinds: ["screen", "suspend", "shutdown"]
    // Seconds the steppers move through; 0 is "never".
    readonly property var steps: [0, 60, 120, 300, 600, 900, 1800, 3600, 7200, 10800]
    readonly property string source: UPower.onBattery ? "battery" : "ac"
    readonly property bool hasProfiles: Battery.has

    property bool auto: true
    property var timers: ({
            ac: {
                screen: 300,
                suspend: 1800,
                shutdown: 0
            },
            battery: {
                screen: 300,
                suspend: 1800,
                shutdown: 0
            }
        })

    // Battery charge threshold / conservation mode compatibility & state.
    // `thresholdMode`: "none" | "threshold" | "conservation"
    property bool thresholdProbed: false
    property string thresholdMode: "none"
    readonly property bool hasThreshold: thresholdMode !== "none"
    readonly property bool hasCustomThreshold: thresholdMode === "threshold"
    readonly property bool hasStartThreshold: thresholdStartPath !== ""
    property string thresholdEndPath: ""
    property string thresholdStartPath: ""
    property string thresholdConsPath: ""
    property bool thresholdConsViaTypes: false
    property bool thresholdEnabled: false
    property int thresholdValue: 80
    property int thresholdStartValue: 0
    property bool thresholdBusy: false
    property string thresholdError: ""
    property bool _storeReady: false
    property bool _hadSavedThreshold: false
    property bool _hwThresholdEnabled: false
    property int _hwThresholdValue: 100
    property int _hwThresholdStartValue: 0
    property bool _writePending: false

    function label(s) {
        return s <= 0 ? "Never" : s < 3600 ? s / 60 + " min" : s / 3600 + " h";
    }

    function setTimer(src, kind, secs) {
        const t = JSON.parse(JSON.stringify(timers));
        t[src][kind] = secs;
        timers = t;
        save();
    }

    // Moves a timer one step along `steps`, from the nearest step.
    function step(src, kind, dir) {
        const cur = timers[src][kind];
        let i = 0;
        for (let k = 0; k < steps.length; k++)
            if (Math.abs(steps[k] - cur) < Math.abs(steps[i] - cur))
                i = k;
        setTimer(src, kind, steps[Math.max(0, Math.min(steps.length - 1, i + dir))]);
    }

    function setAuto(on) {
        auto = on;
        applyAuto();
        save();
    }

    function setProfile(p) {
        auto = false;
        PowerProfiles.profile = p;
        save();
    }

    function applyAuto() {
        if (!auto || !hasProfiles)
            return;
        PowerProfiles.profile = UPower.onBattery ? PowerProfile.PowerSaver : PowerProfiles.hasPerformanceProfile ? PowerProfile.Performance : PowerProfile.Balanced;
    }

    function save() {
        store.save({
            auto,
            timers,
            threshold: {
                enabled: thresholdEnabled,
                value: thresholdValue,
                startValue: thresholdStartValue
            }
        });
    }

    function probeThreshold() {
        if (!Battery.has) {
            thresholdProbed = true;
            thresholdMode = "none";
            return;
        }
        if (!probeProc.running)
            probeProc.running = true;
    }

    function setThresholdEnabled(on) {
        if (!hasThreshold)
            return;
        thresholdEnabled = on;
        thresholdError = "";
        applyThreshold();
        save();
    }

    function setThresholdValue(val) {
        const clamped = Math.max(50, Math.min(95, Math.round(val)));
        thresholdValue = clamped;
        if (hasStartThreshold && thresholdStartValue >= clamped)
            thresholdStartValue = Math.max(0, clamped - 5);
        thresholdError = "";
        if (thresholdEnabled)
            applyThreshold();
        save();
    }

    function setThresholdStartValue(val) {
        if (!hasStartThreshold)
            return;
        const maxStart = Math.max(0, thresholdValue - 5);
        thresholdStartValue = val <= 0 ? 0 : Math.max(5, Math.min(maxStart, Math.round(val)));
        thresholdError = "";
        if (thresholdEnabled)
            applyThreshold();
        save();
    }

    function applyThreshold() {
        if (!hasThreshold)
            return;
        if (writeProc.running) {
            _writePending = true;
            return;
        }
        thresholdBusy = true;
        if (thresholdMode === "threshold") {
            const targetEnd = thresholdEnabled ? thresholdValue : 100;
            const targetStart = thresholdEnabled ? thresholdStartValue : 0;
            writeProc.command = ["sh", "-c", "w() { printf '%s' \"$1\" > \"$2\" 2>/dev/null; }; " +
                "apply() { " +
                "  if [ -n \"$4\" ]; then w 0 \"$4\" || return 1; fi; " +
                "  w \"$2\" \"$1\" || return 1; " +
                "  if [ -n \"$4\" ] && [ \"$3\" != \"0\" ]; then w \"$3\" \"$4\" || return 1; fi; " +
                "}; " +
                "apply \"$1\" \"$2\" \"$3\" \"$4\" || pkexec sh -c 'set -e; " +
                "  if [ -n \"$4\" ]; then printf \"%s\" 0 > \"$4\"; fi; " +
                "  printf \"%s\" \"$2\" > \"$1\"; " +
                "  if [ -n \"$4\" ] && [ \"$3\" != \"0\" ]; then printf \"%s\" \"$3\" > \"$4\"; fi' _ \"$1\" \"$2\" \"$3\" \"$4\"",
                "_", thresholdEndPath, String(targetEnd), String(targetStart), thresholdStartPath];
        } else {
            const val = thresholdConsViaTypes ? (thresholdEnabled ? "Long_Life" : "Standard") : (thresholdEnabled ? "1" : "0");
            writeProc.command = ["sh", "-c", "printf '%s' \"$2\" > \"$1\" 2>/dev/null || pkexec sh -c 'printf \"%s\" \"$2\" > \"$1\"' _ \"$1\" \"$2\"",
                "_", thresholdConsPath, val];
        }
        writeProc.running = true;
    }

    function _syncThresholdOnReady() {
        if (!_storeReady || !thresholdProbed || !hasThreshold)
            return;
        if (!_hadSavedThreshold) {
            thresholdEnabled = _hwThresholdEnabled;
            if (thresholdMode === "threshold" && _hwThresholdValue > 0 && _hwThresholdValue < 100)
                thresholdValue = _hwThresholdValue;
            if (hasStartThreshold)
                thresholdStartValue = _hwThresholdStartValue;
            return;
        }
        const needsSync = thresholdEnabled !== _hwThresholdEnabled
            || (thresholdMode === "threshold" && thresholdEnabled && (thresholdValue !== _hwThresholdValue || (hasStartThreshold && thresholdStartValue !== _hwThresholdStartValue)));
        if (needsSync)
            applyThreshold();
    }

    Connections {
        target: UPower
        function onOnBatteryChanged() {
            root.applyAuto();
        }
    }

    Connections {
        target: Battery
        function onHasChanged() {
            root.probeThreshold();
        }
    }

    Component.onCompleted: probeThreshold()

    Process {
        id: probeProc
        command: ["sh", "-c", "bat=''; for d in /sys/class/power_supply/*; do [ -f \"$d/type\" ] && [ \"$(cat \"$d/type\" 2>/dev/null)\" = 'Battery' ] && { bat=\"$d\"; break; }; done; " +
            "if [ -n \"$bat\" ] && [ -f \"$bat/charge_control_end_threshold\" ]; then " +
            "  end=\"$(cat \"$bat/charge_control_end_threshold\" 2>/dev/null || echo 100)\"; " +
            "  sp=''; sv=''; " +
            "  if [ -f \"$bat/charge_control_start_threshold\" ]; then sp=\"$bat/charge_control_start_threshold\"; sv=\"$(cat \"$sp\" 2>/dev/null || echo 0)\"; fi; " +
            "  printf 'threshold\\t%s\\t%s\\t%s\\t%s\\n' \"$bat/charge_control_end_threshold\" \"$end\" \"$sp\" \"$sv\"; exit 0; " +
            "fi; " +
            "for f in /sys/bus/platform/drivers/ideapad_acpi/*/conservation_mode; do " +
            "  if [ -f \"$f\" ]; then printf 'conservation\\t%s\\t%s\\t\\t\\n' \"$f\" \"$(cat \"$f\" 2>/dev/null || echo 0)\"; exit 0; fi; " +
            "done; " +
            "if [ -n \"$bat\" ] && [ -f \"$bat/charge_types\" ] && grep -qw 'Long_Life' \"$bat/charge_types\" 2>/dev/null; then " +
            "  a=0; grep -q '\\[Long_Life\\]' \"$bat/charge_types\" 2>/dev/null && a=1; " +
            "  printf 'conservation_types\\t%s\\t%s\\t\\t\\n' \"$bat/charge_types\" \"$a\"; exit 0; " +
            "fi; " +
            "printf 'none\\t\\t\\t\\t\\n'"]
        stdout: StdioCollector {
            onStreamFinished: {
                const parts = text.trim().split("\t");
                const kind = parts[0] ?? "none";
                if (kind === "threshold") {
                    root.thresholdMode = "threshold";
                    root.thresholdEndPath = parts[1] ?? "";
                    const endVal = parseInt(parts[2] ?? "100", 10);
                    root._hwThresholdValue = Number.isFinite(endVal) ? endVal : 100;
                    root._hwThresholdEnabled = root._hwThresholdValue > 0 && root._hwThresholdValue < 100;
                    root.thresholdStartPath = parts[3] ?? "";
                    const startVal = parseInt(parts[4] ?? "0", 10);
                    root._hwThresholdStartValue = Number.isFinite(startVal) ? startVal : 0;
                    root.thresholdConsPath = "";
                    root.thresholdConsViaTypes = false;
                } else if (kind === "conservation" || kind === "conservation_types") {
                    root.thresholdMode = "conservation";
                    root.thresholdConsPath = parts[1] ?? "";
                    root.thresholdConsViaTypes = kind === "conservation_types";
                    root._hwThresholdEnabled = (parts[2] ?? "0").trim() === "1";
                    root.thresholdEndPath = "";
                    root.thresholdStartPath = "";
                } else {
                    root.thresholdMode = "none";
                    root.thresholdEndPath = "";
                    root.thresholdStartPath = "";
                    root.thresholdConsPath = "";
                    root.thresholdConsViaTypes = false;
                }
                root.thresholdProbed = true;
                root._syncThresholdOnReady();
            }
        }
    }

    Process {
        id: writeProc
        onExited: code => {
            root.thresholdBusy = false;
            if (root._writePending) {
                root._writePending = false;
                root.applyThreshold();
                return;
            }
            if (code !== 0) {
                root.thresholdError = "Could not apply charge limit (permission denied or unsupported).";
                root._hadSavedThreshold = false;
                root.probeThreshold();
            } else {
                root.thresholdError = "";
                root._hwThresholdEnabled = root.thresholdEnabled;
                if (root.thresholdMode === "threshold") {
                    root._hwThresholdValue = root.thresholdEnabled ? root.thresholdValue : 100;
                    root._hwThresholdStartValue = root.thresholdEnabled ? root.thresholdStartValue : 0;
                }
            }
        }
    }

    // Anything idle-inhibiting (a video, the keep-awake toggle) holds all
    // three off, as it did swayidle's.
    IdleMonitor {
        enabled: root.timers[root.source].screen > 0 && !Panels.keepAwake
        timeout: root.timers[root.source].screen
        onIsIdleChanged: Niri.action(isIdle ? "power-off-monitors" : "power-on-monitors")
    }
    IdleMonitor {
        enabled: root.timers[root.source].suspend > 0 && !Panels.keepAwake
        timeout: root.timers[root.source].suspend
        onIsIdleChanged: if (isIdle)
            Quickshell.execDetached(["systemctl", "suspend"])
    }
    IdleMonitor {
        enabled: root.timers[root.source].shutdown > 0 && !Panels.keepAwake
        timeout: root.timers[root.source].shutdown
        onIsIdleChanged: if (isIdle)
            Quickshell.execDetached(["systemctl", "poweroff"])
    }

    StateFile {
        id: store
        name: "power.json"
        defaults: ({
                auto: true,
                timers: root.timers
            })
        onReady: {
            root.auto = data.auto !== false;
            const t = data.timers ?? {};
            const next = JSON.parse(JSON.stringify(root.timers));
            for (const src of ["ac", "battery"])
                for (const k of root.kinds)
                    if (Number.isFinite(t[src]?.[k]) && t[src][k] >= 0)
                        next[src][k] = t[src][k];
            root.timers = next;
            if (data.threshold && typeof data.threshold === "object") {
                root._hadSavedThreshold = true;
                root.thresholdEnabled = data.threshold.enabled === true;
                if (Number.isFinite(data.threshold.value))
                    root.thresholdValue = Math.max(50, Math.min(95, Math.round(data.threshold.value)));
                if (Number.isFinite(data.threshold.startValue))
                    root.thresholdStartValue = Math.max(0, Math.min(root.thresholdValue - 5, Math.round(data.threshold.startValue)));
            }
            root._storeReady = true;
            root.applyAuto();
            root._syncThresholdOnReady();
        }
    }
}
