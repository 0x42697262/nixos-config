{ pkgs, ... }:
{
  myProfiles.browsers.enable = true;
  myProfiles.llmAgents.enable = true;

  hardware.opentabletdriver.enable = true;

  environment.systemPackages = [
    pkgs.kitty
    pkgs.gh
    pkgs.osu-lazer-bin
    pkgs.wl-clipboard-rs
  ];

  programs._1password.enable = true;
  programs._1password-gui = {
    enable = true;
    polkitPolicyOwners = [ "chicken" ];
  };

  myProfiles.docker = {
    enable = true;
    users = [ "chicken" ];
  };

  virtualisation.docker.daemon.settings.ip-forward-no-drop = true;

  virtualisation.incus = {
    enable = true;
    package = pkgs.incus;
    ui.enable = true;
    preseed = {
      networks = [
        {
          name = "incusbr0";
          type = "bridge";
          config = {
            "ipv4.address" = "10.185.97.1/24";
            "ipv4.nat" = "true";
            "ipv6.address" = "fd42:72b3:ba13:758::1/64";
            "ipv6.nat" = "true";
          };
        }
      ];
      storage_pools = [
        {
          name = "default";
          driver = "dir";
        }
      ];
      profiles = [
        {
          name = "default";
          devices = {
            eth0 = {
              name = "eth0";
              network = "incusbr0";
              type = "nic";
            };
            root = {
              path = "/";
              pool = "default";
              type = "disk";
            };
          };
        }
      ];
    };
  };

  fileSystems."/var/lib/incus" = {
    device = "/home/.incus";
    fsType = "none";
    options = [
      "bind"
      "nofail"
    ];
    depends = [ "/home" ];
  };

  systemd.tmpfiles.rules = [ "d /home/.incus 0711 root root -" ];

  systemd.services.incus.unitConfig.RequiresMountsFor = [ "/var/lib/incus" ];
  systemd.sockets.incus.unitConfig.RequiresMountsFor = [ "/var/lib/incus" ];
  systemd.sockets.incus-user.unitConfig.RequiresMountsFor = [ "/var/lib/incus" ];

  networking.nftables.enable = true;
  networking.firewall.trustedInterfaces = [ "incusbr0" ];

  users.users.chicken.extraGroups = [ "incus-admin" ];

  users.users.root.subUidRanges = [
    {
      startUid = 1000;
      count = 1;
    }
  ];
  users.users.root.subGidRanges = [
    {
      startGid = 100;
      count = 1;
    }
  ];

  services.udev.packages = [
  (pkgs.writeTextDir "lib/udev/rules.d/70-ugreen-link.rules" ''
    SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="05e3", ATTR{idProduct}=="0627", TAG+="uaccess", MODE="0660", GROUP="ugreen-link"
    ''
  )
  ];
   users.groups.ugreen-link = { };
}
