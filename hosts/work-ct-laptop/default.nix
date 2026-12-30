{
  inputs,
  lib,
  pkgs,
  ...
}:
{
  imports = [
    inputs.lanzaboote.nixosModules.lanzaboote
    ./hardware.nix
    ./desktop.nix
    ./apps.nix
  ];

  myProfiles.interactive.enable = true;

  myProfiles.cachyos = {
    enable = true;

    kernel.enable = false;

    gpu.nvidia = {
      enable = true;
      patches =
        let
          base = "https://raw.githubusercontent.com/CachyOS/kernel-patches/f3770b16d069a1bce8dfa63841042137f8b43434/7.3/misc/nvidia";
        in
        [
          (pkgs.fetchurl {
            url = "${base}/0001-fix-dsc-correct-RC-parameter-tables-to-match-VESA-DS.patch";
            hash = "sha256-3LziGhagCKc3EBQiDP8RU62Yk7jQlbICQGYnXUyVO+4=";
          })
          (pkgs.fetchurl {
            url = "${base}/0002-fix-dp-add-Bigscreen-Beyond-VR-headset-to-WAR-databa.patch";
            hash = "sha256-cNwTepvW6VrkueKWrMJNPhOhOHhsb13VSdy806MwWQY=";
          })
        ];
    };
  };

  myProfiles.nvidia.prime = {
    intelBusId = "PCI:0:2:0";
    nvidiaBusId = "PCI:1:0:0";
  };

  myProfiles.zram.swappiness = 60;
  myProfiles.memory.transparentHugepages.enabled = "madvise";

  myProfiles.graphics.intel.enable = true;
  myProfiles.power.intelLpmd.enable = true;
  myProfiles.firmware.cpu = "intel";
  myProfiles.networkTuning.regulatoryDomain = "JP";

  boot.kernelParams = [
    "efi_pstore.pstore_disable=1"
    "acpi_backlight=native"
  ];

  boot.loader.systemd-boot.enable = lib.mkForce false;
  boot.loader.efi.canTouchEfiVariables = false;
  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
  };
  environment.systemPackages = [ pkgs.sbctl ];

  networking.hostName = "work-ct-laptop";
  networking.networkmanager.enable = true;

  users.users.chicken = {
    isNormalUser = true;
    description = "chicken";
    extraGroups = [
      "wheel"
      "networkmanager"
      "video"
      "audio"
      "realtime"
    ];
  };

  system.stateVersion = "26.11";
}
