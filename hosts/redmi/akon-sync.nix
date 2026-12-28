{ inputs, ... }:
{
  imports = [ inputs.akon-money.nixosModules.akon-sync ];

  services.akon-sync = {
    enable = true;
    port = 8790;
    registration = "invite";
    backupDir = "/var/backup/akon-sync";
    backupKeep = 14;
  };
}
