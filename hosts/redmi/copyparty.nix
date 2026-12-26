{ pkgs, redmiUser, ... }:
{
  environment.etc."copyparty.conf".text = ''
    [global]
      p: 3923
      e2dsa
      hist: /var/lib/copyparty/hist
      shr: /shr
      % /var/lib/copyparty/accounts.conf

    [/]
      /srv/storage
      accs:
        rwmda: ${redmiUser}
  '';

  systemd.services.copyparty = {
    description = "copyparty file server";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    environment.XDG_CONFIG_HOME = "/var/lib/copyparty";
    serviceConfig = {
      ExecStart = "${pkgs.copyparty}/bin/copyparty -c /etc/copyparty.conf";
      User = "storage";
      Group = "storage";
      StateDirectory = "copyparty";
      StateDirectoryMode = "0700";
      UMask = "0077";
      Restart = "on-failure";
    };
  };
}
