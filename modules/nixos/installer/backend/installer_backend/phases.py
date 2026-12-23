"""Installation phase runner: partition, format, mount, configure, install, finalize.

Implements T038-T041, T048-T051, T060-T062 of specs/003-quickshell-os-installer.
"""

import json
import os
import shutil
import signal
import subprocess
import sys
import time

from . import events, secrets

STATE_FILE = os.path.join(secrets.RUN_DIR, "state.json")
PID_FILE = os.path.join(secrets.RUN_DIR, "apply.pid")
LOG_BUFFER = []


class Cancelled(BaseException):
    """Raised by the SIGTERM handler; not an Exception, so no phase swallows it."""


def _log_and_emit(phase_id, line):
    line = secrets.redact(line.strip())
    if line:
        LOG_BUFFER.append(f"[{phase_id}] {line}")
        events.log(phase_id, line)


def _run_cmd(cmd, phase_id, input_text=None, check=True):
    _log_and_emit(phase_id, f"+ {' '.join(cmd)}")
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE if input_text is not None else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        start_new_session=True,  # so cancelling reaches its children too
    )
    try:
        if input_text is not None:
            proc.stdin.write(input_text)
            proc.stdin.close()
        for line in proc.stdout:
            _log_and_emit(phase_id, line)
        proc.wait()
    except BaseException:
        _kill_group(proc)
        raise
    if check and proc.returncode != 0:
        raise subprocess.CalledProcessError(proc.returncode, cmd)
    return proc.returncode


def _kill_group(proc):
    for sig, timeout in ((signal.SIGTERM, 10), (signal.SIGKILL, 5)):
        try:
            os.killpg(proc.pid, sig)
            proc.wait(timeout)
        except ProcessLookupError:
            return
        except subprocess.TimeoutExpired:
            continue


def running_apply():
    """PID of another live `apply`, or None."""
    try:
        with open(PID_FILE) as f:
            pid = int(f.read())
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            cmdline = f.read()
    except (OSError, ValueError):
        return None
    return pid if b"installer_backend" in cmdline and pid != os.getpid() else None


def stop_running_apply(timeout=45):
    """SIGTERM a running `apply` and wait for its own cleanup; False if it survives."""
    pid = running_apply()
    if pid:
        os.kill(pid, signal.SIGTERM)
    deadline = time.monotonic() + timeout
    while running_apply():
        if time.monotonic() > deadline:
            return False
        time.sleep(0.2)
    return True


def may_resume(token, identity):
    """Whether the recorded run is this same confirmed plan on this same disk."""
    st = get_state()
    return bool(token) and st.get("confirmToken") == token and st.get("identity") == identity


def get_state():
    if os.path.exists(STATE_FILE):
        try:
            with open(STATE_FILE) as f:
                return json.load(f)
        except Exception:
            pass
    return {"phases": {}}


def save_state(phase_id, status):
    st = get_state()
    st["phases"][phase_id] = status
    _write_state(st)


def _write_state(st):
    os.makedirs(os.path.dirname(STATE_FILE), mode=0o700, exist_ok=True)
    with open(STATE_FILE, "w") as f:
        json.dump(st, f, indent=2)


CRYPTROOT = "/dev/mapper/cryptroot"


def _luks_key(plan):
    return secrets.write_secret_file("luks-key", plan["disk"]["encryption"]["passphrase"])


def _open_luks(plan, root_part, phase_id):
    if not os.path.exists(CRYPTROOT):
        _run_cmd(["cryptsetup", "luksOpen", "--key-file", _luks_key(plan), root_part, "cryptroot"], phase_id)


def _swapfile(plan):
    """Where the swapfile is on the installed system, or None without one."""
    swap = plan["disk"].get("swap") or {}
    if swap.get("kind") != "file" or not swap.get("sizeGiB"):
        return None
    return "/swap/swapfile" if plan["disk"].get("filesystem") == "btrfs" else "/swapfile"


def install_json(plan):
    """install/install.json: what ../../generated-config.nix reads, no secrets."""
    path = _swapfile(plan)
    return {
        "profile": plan["profile"],
        "hostName": plan["hostName"],
        "user": {
            "name": plan["user"]["name"],
            "fullName": plan["user"]["fullName"],
            "passwordFile": f"/var/lib/installer-secrets/{plan['user']['name']}.hash",
        },
        "locale": plan["locale"],
        "swap": {"kind": "file", "sizeGiB": plan["disk"]["swap"]["sizeGiB"], "path": path}
                if path else {"kind": "none"},
        "apps": plan.get("apps", {}),
    }


def partition_dev(target, num):
    if "nvme" in target or "mmcblk" in target or "loop" in target:
        return f"{target}p{num}"
    return f"{target}{num}"


def cleanup_mounts():
    """Tear down /mnt and any open cryptroot; False if /mnt is still mounted."""
    for _ in range(10):  # a process killed a moment ago may still hold it
        if not os.path.ismount("/mnt"):
            break
        if subprocess.run(["umount", "-R", "/mnt"], capture_output=True).returncode != 0:
            time.sleep(0.5)
    if os.path.exists(CRYPTROOT):
        subprocess.run(["cryptsetup", "close", "cryptroot"], capture_output=True)
    return not os.path.ismount("/mnt")


def classify_error(output_tail):
    tail_lower = output_tail.lower()
    if "no space left on device" in tail_lower:
        return ("no-space", "Insufficient disk space for installation", False)
    if "could not resolve host" in tail_lower or "failed to connect" in tail_lower or "timed out" in tail_lower:
        return ("network", "Network error while downloading Nix packages", True)
    if "device or resource busy" in tail_lower:
        return ("device-busy", "Target disk partition is currently busy or mounted", False)
    return ("failed", "Installation phase failed: " + output_tail[-300:], True)


def phase_partition(plan):
    events.phase("partition", "running")
    events.progress(10)
    target = plan["disk"]["target"]

    _run_cmd(["wipefs", "-a", target], "partition")
    # sfdisk script for GPT: 1 GiB ESP, rest root
    sfdisk_script = (
        "label: gpt\n"
        "size=1024M, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=NIXBOOT\n"
        "type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name=NIXROOT\n"
    )
    _run_cmd(["sfdisk", target], "partition", input_text=sfdisk_script)
    _run_cmd(["udevadm", "settle"], "partition")

    save_state("partition", "done")
    events.phase("partition", "done")


def phase_format(plan):
    events.phase("format", "running")
    events.progress(25)
    target = plan["disk"]["target"]
    fs = plan["disk"].get("filesystem", "ext4")
    enc = plan["disk"].get("encryption") or {}
    is_encrypted = bool(enc.get("enabled"))

    esp_dev = partition_dev(target, 1)
    root_part = partition_dev(target, 2)

    _run_cmd(["mkfs.fat", "-F32", "-n", "NIXBOOT", esp_dev], "format")

    root_dev = root_part
    if is_encrypted:
        _run_cmd([
            "cryptsetup", "luksFormat", "--type", "luks2", "--batch-mode",
            "--key-file", _luks_key(plan), root_part
        ], "format")
        _open_luks(plan, root_part, "format")
        root_dev = CRYPTROOT

    if fs == "ext4":
        _run_cmd(["mkfs.ext4", "-F", "-L", "NIXROOT", root_dev], "format")
    elif fs == "btrfs":
        _run_cmd(["mkfs.btrfs", "-f", "-L", "NIXROOT", root_dev], "format")

    save_state("format", "done")
    events.phase("format", "done")


def phase_mount(plan):
    events.phase("mount", "running")
    events.progress(35)
    target = plan["disk"]["target"]
    fs = plan["disk"].get("filesystem", "ext4")
    enc = plan["disk"].get("encryption") or {}
    is_encrypted = bool(enc.get("enabled"))
    swap = plan["disk"].get("swap") or {}

    root_dev = partition_dev(target, 2)
    if is_encrypted:
        _open_luks(plan, root_dev, "mount")
        root_dev = CRYPTROOT
    esp_dev = partition_dev(target, 1)

    os.makedirs("/mnt", exist_ok=True)

    if fs == "btrfs":
        # Create subvolumes
        _run_cmd(["mount", root_dev, "/mnt"], "mount")
        for subvol in ("@", "@home", "@nix", "@log", "@swap"):
            if not os.path.isdir(f"/mnt/{subvol}"):  # there already when resuming
                _run_cmd(["btrfs", "subvolume", "create", f"/mnt/{subvol}"], "mount")
        _run_cmd(["umount", "/mnt"], "mount")

        # Mount subvolumes
        opts = "compress=zstd,noatime"
        _run_cmd(["mount", "-o", f"subvol=@,{opts}", root_dev, "/mnt"], "mount")
        for sub, path in [("@home", "/mnt/home"), ("@nix", "/mnt/nix"), ("@log", "/mnt/var/log")]:
            os.makedirs(path, exist_ok=True)
            _run_cmd(["mount", "-o", f"subvol={sub},{opts}", root_dev, path], "mount")

        if swap.get("kind") == "file" and swap.get("sizeGiB", 0) > 0:
            os.makedirs("/mnt/swap", exist_ok=True)
            _run_cmd(["mount", "-o", "subvol=@swap,noatime", root_dev, "/mnt/swap"], "mount")
            _run_cmd(["chattr", "+C", "/mnt/swap"], "mount")
            swap_gib = swap.get("sizeGiB", 4)
            _run_cmd(["fallocate", "-l", f"{swap_gib}G", "/mnt/swap/swapfile"], "mount")
            _run_cmd(["chmod", "0600", "/mnt/swap/swapfile"], "mount")
            _run_cmd(["mkswap", "/mnt/swap/swapfile"], "mount")

    elif fs == "ext4":
        _run_cmd(["mount", root_dev, "/mnt"], "mount")
        if swap.get("kind") == "file" and swap.get("sizeGiB", 0) > 0:
            swap_gib = swap.get("sizeGiB", 4)
            _run_cmd(["fallocate", "-l", f"{swap_gib}G", "/mnt/swapfile"], "mount")
            _run_cmd(["chmod", "0600", "/mnt/swapfile"], "mount")
            _run_cmd(["mkswap", "/mnt/swapfile"], "mount")

    os.makedirs("/mnt/boot", exist_ok=True)
    _run_cmd(["mount", esp_dev, "/mnt/boot"], "mount")

    save_state("mount", "done")
    events.phase("mount", "done")


def phase_configure(plan):
    events.phase("configure", "running")
    events.progress(45)

    os.makedirs("/mnt/install", exist_ok=True)
    os.makedirs("/mnt/var/lib/installer-secrets", mode=0o700, exist_ok=True)

    # 1. nixos-generate-config hardware config
    _run_cmd([
        "nixos-generate-config", "--root", "/mnt", "--show-hardware-config"
    ], "configure")
    r = subprocess.run([
        "nixos-generate-config", "--root", "/mnt", "--show-hardware-config"
    ], capture_output=True, text=True, check=True)
    with open("/mnt/install/hardware-configuration.nix", "w") as f:
        f.write(r.stdout)

    # 2. install.json without cleartext secrets
    with open("/mnt/install/install.json", "w") as f:
        json.dump(install_json(plan), f, indent=2)

    # 3. User password hash in 0600 file
    user_pass = plan["user"].get("password", "")
    secrets.register(user_pass)
    hashed = secrets.hash_password(user_pass)
    user_name = plan["user"]["name"]
    hash_file = f"/mnt/var/lib/installer-secrets/{user_name}.hash"
    with open(os.open(hash_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
        f.write(hashed + "\n")

    save_state("configure", "done")
    events.phase("configure", "done")


def phase_install(plan):
    events.phase("install", "running")
    events.progress(55)

    # Determine flake source
    flake_src = os.environ.get("INSTALLER_TEST_FLAKE", "/etc/installer/flake")
    if not os.path.exists(flake_src):
        # Fallback to current repo if running in dev/test environment
        flake_src = os.getcwd()

    dest_dir = "/mnt/etc/nixos"
    os.makedirs(dest_dir, exist_ok=True)
    _run_cmd(["cp", "-r", f"{flake_src}/.", dest_dir], "install")
    _run_cmd(["chmod", "-R", "u+w", dest_dir], "install")

    # Copy /mnt/install into repo
    dest_install = os.path.join(dest_dir, "install")
    shutil.copytree("/mnt/install", dest_install, dirs_exist_ok=True)

    # Git init and add in target repo so flake sees all files
    _run_cmd(["git", "config", "--global", "--add", "safe.directory", dest_dir], "install", check=False)
    _run_cmd(["git", "-C", dest_dir, "init", "-b", "main"], "install", check=False)
    _run_cmd(["git", "-C", dest_dir, "config", "user.name", "NixOS Installer"], "install")
    _run_cmd(["git", "-C", dest_dir, "config", "user.email", "installer@nixos.org"], "install")
    _run_cmd(["git", "-C", dest_dir, "add", "-A"], "install")

    host_name = plan.get("hostName")
    events.progress(65)
    _run_cmd([
        "nixos-install", "--root", "/mnt", "--flake", f"{dest_dir}#{host_name}", "--no-root-passwd"
    ], "install")

    save_state("install", "done")
    events.phase("install", "done")


def phase_finalize(plan):
    events.phase("finalize", "running")
    events.progress(95)

    log_dir = "/mnt/etc/nixos/install"
    os.makedirs(log_dir, exist_ok=True)
    log_path = os.path.join(log_dir, "install.log")
    with open(log_path, "w") as f:
        f.write("\n".join(LOG_BUFFER) + "\n")

    shutil.rmtree("/mnt/install", ignore_errors=True)  # now in /etc/nixos/install
    if not cleanup_mounts():
        raise RuntimeError("/mnt could not be unmounted")
    save_state("finalize", "done")
    events.phase("finalize", "done")
    events.progress(100)
    events.done(log_path)


def run_apply(plan, resume=False, token=None, identity=None):
    # Formatting anything but a disk this run partitioned itself is data loss;
    # plan.py refuses the other modes too.
    if plan["disk"].get("mode", "erase") != "erase":
        raise ValueError(f"Disk mode '{plan['disk'].get('mode')}' is not implemented")

    def handle_sigterm(signum, frame):
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        raise Cancelled

    secrets.register(plan["user"].get("password"))
    secrets.register((plan["disk"].get("encryption") or {}).get("passphrase"))

    phases = [
        ("partition", phase_partition),
        ("format", phase_format),
        ("mount", phase_mount),
        ("configure", phase_configure),
        ("install", phase_install),
        ("finalize", phase_finalize)
    ]

    saved_phases = get_state().get("phases", {}) if resume else {}
    if saved_phases.get("mount") != "done" or not os.path.ismount("/mnt"):
        # A fresh run, or one resumed after its mounts were torn down: never
        # let a later phase write to the live system's own /mnt.
        saved_phases.pop("mount", None)
        cleanup_mounts()
    _write_state({"phases": saved_phases, "confirmToken": token, "identity": identity})
    with open(PID_FILE, "w") as f:
        f.write(str(os.getpid()))

    pid = phases[0][0]
    try:
        signal.signal(signal.SIGTERM, handle_sigterm)
        for pid, fn in phases:
            if saved_phases.get(pid) == "done":
                events.phase(pid, "skipped")
                continue
            save_state(pid, "running")
            fn(plan)
        return 0

    except Cancelled:
        cleanup_mounts()
        st = get_state()["phases"]
        disk_state = "untouched"
        if "install" in st:
            disk_state = "installed-partially"
        elif "format" in st:
            disk_state = "formatted"
        elif "partition" in st:
            disk_state = "partitioned"
        events.cancelled(disk_state)
        return 0

    except Exception as e:
        tail = LOG_BUFFER[-10:] if LOG_BUFFER else [str(e)]
        err_code, err_msg, retryable = classify_error("\n".join(tail))
        events.error(pid, err_code, f"{err_msg}: {str(e)}", retryable=retryable)
        return 1

    finally:
        os.unlink(PID_FILE)
