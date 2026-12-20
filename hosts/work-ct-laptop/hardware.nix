{ lib, modulesPath, ... }:
let
  xfsOptions = [
    "lazytime"
    "noatime"
    "inode64"
    "logbsize=256k"
    "noquota"
  ];
in
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  boot.initrd.availableKernelModules = [
    "vmd"
    "xhci_pci"
    "thunderbolt"
    "nvme"
    "usb_storage"
    "usbhid"
    "sr_mod"
    "rtsx_pci_sdmmc"
  ];
  boot.kernelModules = [ "kvm-intel" ];

  boot.initrd.luks.devices.cryptroot = {
    device = "/dev/disk/by-partlabel/cryptroot";
    allowDiscards = true;
  };

  fileSystems."/" = {
    device = "/dev/vg/root";
    fsType = "xfs";
    options = xfsOptions;
  };

  fileSystems."/home" = {
    device = "/dev/vg/home";
    fsType = "xfs";
    options = xfsOptions;
  };

  fileSystems."/boot" = {
    device = "/dev/disk/by-partlabel/ESP";
    fsType = "vfat";
    options = [
      "fmask=0077"
      "dmask=0077"
    ];
  };

  swapDevices = [
    {
      device = "/swapfile";
      priority = 0;
    }
  ];
  boot.resumeDevice = "/dev/vg/root";
  boot.kernelParams = [ "resume_offset=132663" ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
