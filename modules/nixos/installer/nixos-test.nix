# NixOS VM test of the installer backend on a blank virtual disk: plan, a
# failed and resumed install, a cancelled one, and an encrypted btrfs one.
#
# There is no network in the VM, so `nixos-install --flake` cannot evaluate this
# repository there. A shim checks how the backend calls it and then runs the
# real nixos-install with a small prebuilt system. That the repository itself
# evaluates from the installer's output is flake.nix's `installed-config` check.
{ pkgs, self, ... }:

let
  installed =
    (self.inputs.nixpkgs.lib.nixosSystem {
      specialArgs.install = builtins.fromJSON (builtins.readFile ./backend/tests/fixtures/install.json);
      modules = [
        ./generated-config.nix
        ./backend/tests/fixtures/hardware-configuration.nix
        (
          { lib, ... }:
          {
            # Declared by this repository's modules, which are not loaded here.
            options = lib.genAttrs [ "apps" "home-manager" ] (_: lib.mkOption { type = lib.types.anything; });
            config = {
              nixpkgs.hostPlatform = pkgs.stdenv.hostPlatform.system;
              boot.loader.systemd-boot.enable = true;
              documentation.enable = false;
              users.users.alice.isNormalUser = true;
              system.stateVersion = "25.05";
            };
          }
        )
      ];
    }).config.system.build.toplevel;

  nixosInstall = pkgs.writeShellScript "nixos-install" ''
    set -eu
    [ "$*" = "--root /mnt --flake /mnt/etc/nixos#vm-test --no-root-passwd" ]
    git -C /mnt/etc/nixos ls-files --error-unmatch install/install.json install/hardware-configuration.nix
    if [ -e /tmp/offline ]; then echo "error: Could not resolve host: cache.nixos.org"; exit 1; fi
    if [ -e /tmp/hang ]; then touch /tmp/hanging; sleep 1000; fi
    exec ${pkgs.nixos-install-tools}/bin/nixos-install --root /mnt --system ${installed} \
      --no-root-passwd --no-channel-copy
  '';

  installer-backend = pkgs.callPackage ./backend {
    nixos-install-tools = pkgs.symlinkJoin {
      name = "nixos-install-tools-offline";
      paths = [ pkgs.nixos-install-tools ];
      postBuild = "ln -sf ${nixosInstall} $out/bin/nixos-install";
    };
  };
in
pkgs.testers.runNixOSTest {
  name = "installer-backend-test";

  nodes.machine = {
    virtualisation.memorySize = 2048;
    virtualisation.cores = 2;
    # The installs copy the store; over the default 9p share the kernel modules
    # alone take many minutes.
    virtualisation.useNixStoreImage = true;
    virtualisation.writableStore = true;
    # Everything needed is in the VM's store; do not wait for a cache it cannot reach.
    nix.settings.substituters = pkgs.lib.mkForce [ ];
    virtualisation.emptyDiskImages = [ 40960 ]; # 40 GiB blank disk, /dev/vdc after the store image
    environment.systemPackages = [
      installer-backend
      pkgs.cryptsetup
      pkgs.btrfs-progs
    ];
    environment.etc."installer/flake/flake.nix".text = "{ outputs = _: { }; }";
  };

  testScript = ''
    import json

    PASSWORD = "password123"
    PASSPHRASE = "correct horse battery"

    def make_plan(**disk):
        return {
            "locale": {"language": "en_US.UTF-8", "keyboardLayout": "us", "keyboardVariant": "", "timeZone": "UTC"},
            "profile": "laptop",
            "hostName": "vm-test",
            "user": {"name": "alice", "fullName": "Alice", "password": PASSWORD},
            "disk": {"mode": "erase", "target": "/dev/vdc", "filesystem": "ext4",
                     "swap": {"kind": "file", "sizeGiB": 2}, **disk},
            "apps": {"freecad": False, "vscode": True},
        }

    def write(plan):
        machine.succeed(f"echo '{json.dumps(plan)}' > /tmp/plan.json")

    def confirm(plan):
        """What the UI does: plan, then put the token into the plan."""
        write(plan)
        out = json.loads(machine.succeed("installer-backend plan < /tmp/plan.json"))
        assert out["valid"], out["problems"]
        plan["confirmToken"] = out["summary"]["confirmToken"]
        write(plan)
        return out

    def apply(args=""):
        code, out = machine.execute(f"installer-backend apply {args} < /tmp/plan.json")
        assert PASSWORD not in out and PASSPHRASE not in out, "secret in the event stream"
        return code, [json.loads(line) for line in out.splitlines()]

    def sectors_written():
        return machine.succeed("awk '{print $7}' /sys/block/vdc/stat").strip()

    machine.wait_for_unit("multi-user.target")

    with subtest("planning and refused applies write nothing"):
        plan = make_plan()
        out = confirm(plan)
        assert out["summary"]["confirmPhrase"] == "vdc"
        write({**plan, "confirmToken": "wrong"})
        code, events = apply()
        assert code == 3 and events[-1]["error"]["code"] == "stale-plan"
        write(make_plan(mode="manual", layout=[]))
        assert apply()[0] == 1
        assert sectors_written() == "0", "the disk was written to"

    with subtest("a network failure can be resumed without repartitioning"):
        write(plan)
        machine.succeed("touch /tmp/offline")
        code, events = apply()
        assert code == 1
        assert events[-1]["code"] == "network" and events[-1]["retryable"], events[-1]
        uuids = machine.succeed("lsblk -no PARTUUID,UUID /dev/vdc")
        machine.succeed("rm /tmp/offline")
        code, events = apply("--resume")
        assert code == 0 and events[-1]["t"] == "done", events[-1]
        assert {"t": "phase", "id": "format", "state": "skipped"} in events
        assert machine.succeed("lsblk -no PARTUUID,UUID /dev/vdc") == uuids
        machine.fail("mountpoint /mnt")

    with subtest("the installed system is complete and holds no clear-text password"):
        machine.succeed("mount /dev/disk/by-label/NIXROOT /mnt && mount /dev/disk/by-label/NIXBOOT /mnt/boot")
        machine.succeed("test -e /mnt/boot/EFI/BOOT/BOOTX64.EFI && ls /mnt/boot/loader/entries/*.conf")
        machine.succeed("test -L /mnt/nix/var/nix/profiles/system && test ! -e /mnt/install")
        installed = json.loads(machine.succeed("cat /mnt/etc/nixos/install/install.json"))
        assert installed["user"]["passwordFile"] == "/var/lib/installer-secrets/alice.hash"
        machine.succeed("test \"$(stat -c %a /mnt/var/lib/installer-secrets/alice.hash)\" = 600")
        machine.succeed("grep -qF \"alice:$(cat /mnt/var/lib/installer-secrets/alice.hash):\" /mnt/etc/shadow")
        machine.succeed("grep -q '^root:!' /mnt/etc/shadow")
        machine.fail(f"grep -rF '{PASSWORD}' /mnt/etc /mnt/var")
        machine.succeed("umount -R /mnt")

    with subtest("cancelling stops the install and unmounts everything"):
        confirm(plan)
        machine.succeed("touch /tmp/hang")
        machine.execute("installer-backend apply < /tmp/plan.json > /tmp/events 2>&1 &")
        machine.wait_for_file("/tmp/hanging")
        assert "busy" in machine.fail("installer-backend apply < /tmp/plan.json")
        machine.succeed("installer-backend cleanup")
        last = json.loads(machine.succeed("tail -n1 /tmp/events"))
        assert last == {"t": "cancelled", "diskState": "installed-partially"}, last
        machine.fail("mountpoint /mnt")
        machine.fail("pgrep -f 'sleep 1000'")
        machine.succeed("rm /tmp/hang")

    with subtest("encrypted btrfs"):
        confirm(make_plan(filesystem="btrfs", encryption={"enabled": True, "passphrase": PASSPHRASE}))
        code, events = apply()
        assert code == 0 and events[-1]["t"] == "done", events[-1]
        machine.succeed("cryptsetup isLuks /dev/vdc2")
        machine.fail("test -e /dev/mapper/cryptroot")
        machine.succeed(f"echo -n '{PASSPHRASE}' | cryptsetup open --key-file - /dev/vdc2 check")
        machine.succeed("mount /dev/mapper/check /mnt")
        subvolumes = machine.succeed("btrfs subvolume list /mnt")
        for name in ("@", "@home", "@nix", "@log", "@swap"):
            assert f"path {name}\n" in subvolumes, subvolumes
        machine.succeed("test -s /mnt/@swap/swapfile")
        machine.succeed("grep -q cryptroot /mnt/@/etc/nixos/install/hardware-configuration.nix")
        machine.fail(f"grep -rF -e '{PASSPHRASE}' -e '{PASSWORD}' /mnt/@/etc /mnt/@/var")
  '';
}
