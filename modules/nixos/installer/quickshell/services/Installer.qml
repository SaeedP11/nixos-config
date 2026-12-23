pragma Singleton

// Installer singleton owning the InstallPlan, step state, backend process runner,
// and IPC interface (contracts/ui-state.md, contracts/install-plan.md).
import QtQuick
import Quickshell
import Quickshell.Io
import qs.config

Singleton {
    id: root

    // Step definitions
    readonly property var steps: [
        "welcome",
        "network",
        "profile",
        "disk",
        "apps",
        "review",
        "install",
        "finish"
    ]

    readonly property var stepMeta: [
        { id: "welcome", title: "Welcome & Locale", icon: Icons.earth },
        { id: "network", title: "Network", icon: Icons.wifi },
        { id: "profile", title: "Host Profile & User", icon: Icons.terminal },
        { id: "disk", title: "Partitioning", icon: Icons.disk },
        { id: "apps", title: "Optional Apps", icon: Icons.apps },
        { id: "review", title: "Review", icon: Icons.checklist },
        { id: "install", title: "Installation", icon: Icons.settings },
        { id: "finish", title: "Finished", icon: Icons.checkOn }
    ]

    property int stepIndex: 0
    property int maxReachedStepIndex: 0
    readonly property string currentStep: steps[stepIndex] ?? ""

    // The erase confirmation is open (steps/Review.qml, steps/ConfirmDestroy.qml)
    property bool confirming: false
    // `apply` is running; the install step cannot be left until it has ended
    property bool installing: false

    // Install plan data model (contracts/install-plan.md). It is changed in
    // place, which QML does not see: call planChanged() after every change or
    // the bindings that read it go stale.
    property var plan: ({
        locale: {
            language: "en_US.UTF-8",
            keyboardLayout: "us",
            keyboardVariant: "",
            timeZone: "Asia/Tehran"
        },
        profile: "laptop",
        hostName: "laptop",
        user: {
            name: "",
            fullName: "",
            password: ""
        },
        disk: {
            mode: "erase",
            target: "",
            encryption: {
                enabled: false,
                passphrase: ""
            },
            filesystem: "ext4",
            swap: {
                kind: "file",
                sizeGiB: 8
            },
            layout: []
        },
        apps: {},
        confirmToken: ""
    })

    // Validation problems for the current step (US1 scenario 4)
    property var problems: []
    readonly property bool canNext: problems.length === 0

    // Test mode detection (US7 / contracts/ui-state.md)
    readonly property bool testMode: Quickshell.env("INSTALLER_TEST") === "1" || (Quickshell.env("INSTALLER_TEST_DISK") ?? "") !== ""
    readonly property bool floating: Quickshell.env("INSTALLER_FLOATING") === "1" || Quickshell.env("INSTALLER_WINDOW") === "1"

    // Install progress state
    property string phase: "idle"
    property int progress: 0
    // The finished install's log, for steps/Finish.qml
    property string log: ""

    // Helper process component for executing backend commands
    Component {
        id: procComp
        Process {
            id: proc
            property var onLine: null
            property var onDone: null
            property string inputData: ""

            stdinEnabled: inputData.length > 0
            stdout: SplitParser {
                onRead: line => {
                    if (proc.onLine) proc.onLine(line);
                }
            }
            stderr: SplitParser {
                onRead: line => {
                    console.warn("installer-backend stderr:", line);
                }
            }
            onStarted: {
                if (inputData.length > 0) {
                    write(inputData);
                    stdinEnabled = false;
                }
            }
            onExited: (code, status) => {
                if (proc.onDone) proc.onDone(code);
                proc.destroy();
            }
        }
    }

    // Process runner helper using Quickshell.Io.Process + SplitParser
    function run(cmd, stdin, onLine, onDone) {
        return procComp.createObject(root, {
            command: cmd,
            inputData: stdin || "",
            onLine: onLine,
            onDone: onDone,
            running: true
        });
    }

    // Runs installer-backend as root, which reading partition tables needs as
    // much as writing them (the ISO's sudo asks no password). Not in a window on
    // someone's desktop, unless a test disk confines it.
    function backend(args, stdin, onLine, onDone) {
        const testDisk = Quickshell.env("INSTALLER_TEST_DISK") ?? "";
        let cmd = [];
        if (!floating || testDisk !== "") cmd = ["sudo", "-n"];
        if (testDisk !== "") cmd = cmd.concat(["env", "INSTALLER_TEST_DISK=" + testDisk]);
        cmd = cmd.concat(["installer-backend"], args);
        if (testMode) cmd.push("--test");
        return run(cmd, stdin, onLine, onDone);
    }

    // Step navigation methods
    function next() {
        if (!canNext) return;
        if (currentStep === "review") {
            // Every way forward (button, Enter, Ctrl+Right, IPC) comes through
            // here, so none of them can start the install unconfirmed.
            confirming = true;
        } else {
            advance();
        }
    }

    function confirmInstall(phrase) {
        const required = plan.summary?.confirmPhrase ?? "";
        if (currentStep !== "review" || !canNext || required === "" || phrase !== required) return;
        confirming = false;
        advance();
    }

    function advance() {
        if (stepIndex < steps.length - 1) {
            stepIndex++;
            if (stepIndex > maxReachedStepIndex) {
                maxReachedStepIndex = stepIndex;
            }
        }
    }

    function back() {
        if (stepIndex > 0 && !installing && currentStep !== "finish") {
            confirming = false;
            stepIndex--;
        }
    }

    function gotoStep(stepName) {
        const idx = steps.indexOf(stepName);
        // Entering "install" starts it: only confirmInstall() may.
        if (idx >= 0 && idx <= maxReachedStepIndex && stepName !== "install" && !installing) {
            confirming = false;
            stepIndex = idx;
        }
    }

    function reboot() {
        Quickshell.execDetached(["systemctl", "reboot"]);
    }

    // IPC interface for automated rehearsal and tests (contracts/ui-state.md)
    IpcHandler {
        target: "installer"

        function state(): string {
            return JSON.stringify({
                step: root.currentStep,
                canNext: root.canNext,
                problems: root.problems,
                testMode: root.testMode,
                phase: root.phase,
                progress: root.progress
            });
        }

        function goto(step: string): void {
            root.gotoStep(step);
        }

        function next(): void {
            root.next();
        }

        function back(): void {
            root.back();
        }
    }
}
