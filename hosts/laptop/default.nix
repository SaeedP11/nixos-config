# Laptop: Intel CPU, Intel graphics (display), NVIDIA MX150 (compute), runs on battery.
#
# ## NVIDIA: proprietary driver, PRIME offload
#
# PCI 01:00.0 is 10de:1d10, a GP108M, i.e. the Pascal-generation MX150. The
# open kernel module supports Turing and newer only; with it the driver never
# bound and `systemd-modules-load` spent 1.29s of every boot failing on
# `nvidia_uvm` ("No such device"). So `hardware.nvidia.open = false` below:
# the proprietary driver (stable, 570) does support Pascal.
#
# The display stays on the Intel GPU (PRIME offload); the MX150 is used for
# compute -- Ollama's CUDA backend (../../modules/nixos/services/ollama.nix)
# and `nvidia-smi` -- and for `nvidia-offload <cmd>`. The cost: ~1GB of
# nvidia-x11 in the closure and a slower boot, since the modules really load.
# To drop it again, remove the nvidia.nix import and the hardware.nvidia block,
# and the CUDA lines in ollama.nix.
{ vars, hostName, ... }:

{
  imports = [
    ../shared/hardware.nix

    ../../modules/nixos/hardware/cpu/intel.nix
    ../../modules/nixos/hardware/gpu/intel.nix
    ../../modules/nixos/hardware/gpu/nvidia.nix
    ../../modules/nixos/hardware/laptop.nix

    # Shares the VPN with the console and the TV over the wired port.
    ../../modules/nixos/services/vpn-share.nix

    # Local LLM for flixzone's AI gateway.
    ../../modules/nixos/services/ollama.nix
  ];

  networking.hostName = hostName;

  hardware.nvidia = {
    open = false; # Pascal: the open kernel module supports Turing and newer only
    prime = {
      offload.enable = true;
      offload.enableOffloadCmd = true;
      intelBusId = "PCI:0:2:0";
      nvidiaBusId = "PCI:1:0:0";
    };
  };

  services.vpn-share.interface = "enp2s0";
  # false while the port is plugged into a router instead of the console/TV.
  services.vpn-share.ethernet.enable = false;
  services.vpn-share.wifi.interface = "wlp3s0";

  swapDevices = [
    {
      device = "/swapfile";
      size = 8192;
    }
  ];

  # See lib/default.nix -- do NOT bump without reading the release notes.
  system.stateVersion = vars.stateVersion;
}
