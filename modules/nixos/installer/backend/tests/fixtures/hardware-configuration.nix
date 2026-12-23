# Stands in for the scan `nixos-generate-config` writes on a target machine.
{
  boot.initrd.availableKernelModules = [
    "virtio_pci"
    "virtio_blk"
  ];
  fileSystems."/" = {
    device = "/dev/disk/by-label/NIXROOT";
    fsType = "ext4";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-label/NIXBOOT";
    fsType = "vfat";
  };
}
