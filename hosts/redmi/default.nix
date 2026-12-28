{ lib, ... }:
let
  user = "chicken";
  timeZone = "Asia/Tokyo";
  sshKeys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFMnCWxA1efIrZhD3DBQqqUmwBpLDqSUr2PXiQHzzFaO redmi-alpine"
  ];
in
{
  imports = [
    ./storage.nix
    ./copyparty.nix
    ./quantum.nix
    ./cloudflared.nix
    ./akon-sync.nix
    ./health.nix
  ];

  _module.args.redmiUser = user;

  boot.isContainer = true;

  networking.hostName = "redmi";
  networking.useDHCP = false;
  networking.firewall.enable = false;

  time.timeZone = lib.mkForce timeZone;

  myProfiles.zram.enable = false;
  myProfiles.server.enable = true;
  myProfiles.interactive.enable = true;

  services.openssh = {
    enable = true;
    ports = [ 2200 ];
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  users.users.${user} = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = sshKeys;
  };
  security.sudo.wheelNeedsPassword = false;

  nix.settings = {
    trusted-users = [
      "root"
      user
    ];
    sandbox = false;
  };

  system.stateVersion = "26.11";
}
