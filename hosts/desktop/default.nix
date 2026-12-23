# Desktop workstation: AMD CPU, AMD integrated/discrete graphics.
{ vars, hostName, ... }:

{
  imports = [
    ../shared/hardware.nix

    # No GPU module: amdgpu is in-kernel and needs nothing beyond
    # hardware.graphics.enable, which modules/nixos/desktop/niri.nix sets.
    ../../modules/nixos/hardware/cpu/amd.nix

    # Shares the VPN with devices on the wired port.
    ../../modules/nixos/services/vpn-share.nix
  ];

  networking.hostName = hostName;

  services.vpn-share.interface = "eno1";

  # Pin live.sp11.ir (LiveKit for webcam-live) to a Cloudflare IPv4 address.
  #
  # Resolver 172.19.0.2 (see ../../modules/nixos/core/networking.nix) often
  # does not answer, and glibc waits 5s on it before trying 1.1.1.1 -- exactly
  # webcam-live's 5s signalling timeout, so the publisher never got an
  # address and never opened a socket. nsswitch tries /etc/hosts first, so
  # the lookup no longer touches DNS. IPv6 is dropped by sing-box's
  # strict_route anyway, so only an A record is pinned.
  #
  # Cloudflare fronts the name and can change its addresses; if the publisher
  # stops connecting, refresh this from `getent ahostsv4 live.sp11.ir`.
  networking.hosts."104.21.46.19" = [ "live.sp11.ir" ];

  # ../../modules/nixos/hardware/gpu/intel.nix puts i915 in the initrd so
  # that the splash in ../../modules/nixos/desktop/plymouth.nix comes up at the panel's real
  # resolution instead of on the EFI framebuffer and then changing mode when
  # the driver binds. The same line for this machine would be
  #
  #     boot.initrd.kernelModules = [ "amdgpu" ];
  #
  # and it is deliberately not here: i915 costs 5MB of initrd, amdgpu costs
  # 33MB (62.7MB against 29.8MB, measured), because make-initrd-ng copies
  # every firmware blob the module declares and AMD ships one per ASIC. That
  # is a third of a second of extra loader read to remove one black flash
  # halfway through a boot ../../modules/nixos/core/boot.nix spent rather more
  # effort than that shortening. Add it if the flash bothers you.

  swapDevices = [
    {
      device = "/swapfile";
      size = 8192;
    }
  ];

  # See lib/default.nix -- do NOT bump without reading the release notes.
  system.stateVersion = vars.stateVersion;
}
