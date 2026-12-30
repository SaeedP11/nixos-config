# System-wide `programs.*` enables that don't belong to the shell, the
# desktop, or the dev toolchain.
{
  config,
  lib,
  pkgs,
  ...
}:

{
  # The git *package* system-wide, so root has it too (`sudo nixos-rebuild
  # --flake` needs it). The per-user identity lives in Home Manager
  # (../../home/saeedp11/git.nix), which writes ~/.config/git/config and
  # therefore overrides /etc/gitconfig.
  programs.git.enable = true;

  programs.firefox = {
    enable = true;
    nativeMessagingHosts.packages = [
      pkgs.prism-download-manager
    ];
  };

  # Native messaging host manifests for Chromium and Google Chrome so the
  # Prism extension connects to its host.
  environment.etc = {
    "chromium/native-messaging-hosts/dev.prism.host.json".source =
      "${pkgs.prism-download-manager}/etc/chromium/native-messaging-hosts/dev.prism.host.json";
    "opt/chrome/native-messaging-hosts/dev.prism.host.json".source =
      "${pkgs.prism-download-manager}/etc/opt/chrome/native-messaging-hosts/dev.prism.host.json";
  };

  programs.nekoray = {
    enable = true;
    tunMode.enable = true;

    # Add the private (RFC 1918) ranges to the tun inbound's
    # route_exclude_address, so they stay on the main table instead of being
    # captured by sing-box's auto_route: 172.16.0.0/12 for Docker's bridge
    # networks (docker0 on 172.17.0.0/16, compose networks carved from the
    # rest of the /12), and 192.168.0.0/16 and 10.0.0.0/8 for the LAN. Without
    # them sing-box accepts every TCP connection to a LAN address itself and
    # sends it to the proxy, which cannot reach this network -- wireless adb
    # to the phone showed "offline", and even an address with no device on
    # it "connected". The VPS 91.107.182.44 goes through the tunnel: the direct
    # route to it can be dead (no port answered on 2026-12-30), which cuts the
    # Flixzone media worker off from NATS. The price is that LiveKit's UDP media
    # (live.sp11.ir) completes no ICE pair, so webcam-live falls back to TCP.
    # nekoray builds the tun inbound in C++ and only fills route_exclude_address
    # from the route profile's direct IP rules while "tun routing" is on, so
    # there is no setting to reach it from here. The tunnel's own 172.19.0.1/24
    # is still reached through its connected route on nekoray-tun.
    package = pkgs.nekoray.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./nekoray-route-exclude-docker.patch ];
    });
  };

  # Start nekoray with the graphical session, the same way darkman and
  # notify-sound are started (../desktop/{theme,notifications}.nix). The other
  # session-scoped GUIs -- nm-applet, blueman-applet, swww -- are niri
  # spawn-at-startup lines instead (../../home/saeedp11/niri.nix); a unit is
  # used here so nekoray is restarted on failure rather than left dead, which
  # matters more for the thing carrying the network than for a bar.
  #
  # /run/wrappers is on the PATH because nekoray resolves its core with
  # QStandardPaths::findExecutable("nekobox_core") (nixpkgs'
  # nixos-disable-setuid-request.patch). Only /run/wrappers/bin/nekobox_core
  # carries the cap_net_admin set that programs.nekoray.tunMode installs, and
  # NixOS does not put that directory on a unit's PATH by default; without it
  # nekoray falls back to the capability-less copy next to its own binary and
  # VPN mode cannot start.
  #
  # Which profile comes up, and that it comes up in VPN mode, is nekoray's own
  # state rather than anything this module can set: it lives in
  # ~/.config/nekoray/config/groups/nekobox.json, which nekoray rewrites on
  # exit and which holds the subscription URL and the Shadowsocks password.
  # The keys are "remember_enable" (Preferences -> Remember last profile),
  # "remember_id" (the profile to restart) and "spmode2", the list of special
  # modes to restore, which contains "vpn" while VPN mode is on.
  #
  # Restart=always rather than on-failure, so the VPN also comes back after
  # nekoray is quit from its tray or exits cleanly, and no start limit, so a
  # run of quick crashes (a flapping network at login) cannot leave it dead
  # for the rest of the session.
  #
  # -tray starts it hidden in the tray rather than opening the main window at
  # every login and restart; its tray icon shows the window.
  #
  # ExecStartPre points nekoray's Direct DNS, which resolves the domains the
  # route profile sends around the VPN (the Iranian ones), at the network's
  # gateway. Its default, "localhost", means /etc/resolv.conf, whose first
  # entry is nekoray's own 172.19.0.2 (../core/networking.nix): those lookups
  # looped back into nekoray and timed out. The gateway is private, so it is
  # reached outside the tunnel. nekoray rewrites the file on exit, hence doing
  # this before each start; after moving to another network, restart nekoray to
  # pick up the new gateway. Only "localhost", private addresses and doh.pub
  # are replaced, so any other public resolver set in the GUI stays. doh.pub
  # resolves to the filtering address 10.10.34.36 here, so with it every
  # Iranian name timed out. The leading "-" lets the VPN start even if this
  # fails.
  systemd.user.services.nekoray = {
    description = "nekoray proxy configuration manager";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    path = [ "/run/wrappers" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      ExecStartPre = "-${
        lib.getExe (
          pkgs.writeShellApplication {
            name = "nekoray-direct-dns";
            runtimeInputs = with pkgs; [
              gawk
              iproute2
              jq
            ];
            text = ''
              profile="$HOME/.config/nekoray/config/route_profiles/Default"
              gateway=$(ip -4 route show default | awk '$2 == "via" && !gw { gw = $3 } END { print gw }')
              if [ -z "$gateway" ] || [ ! -f "$profile" ]; then
                exit 0
              fi
              updated=$(jq --arg gw "$gateway" '
                if (.direct_dns // "localhost")
                  | test("^(localhost$|https://doh\\.pub/|10\\.|192\\.168\\.|172\\.(1[6-9]|2[0-9]|3[01])\\.)")
                then .direct_dns = $gw else . end' "$profile")
              printf '%s\n' "$updated" > "$profile"
            '';
          }
        )
      }";
      ExecStart = "${config.programs.nekoray.package}/bin/nekoray -tray";
      Restart = "always";
      RestartSec = 2;
    };
  };

  # Lets unpatched dynamically-linked binaries (rustup toolchains, npm
  # prebuilts, pipx wheels) find a loader.
  programs.nix-ld.enable = true;

  programs.gnupg.agent = {
    enable = true;
    enableSSHSupport = true;
  };
}
