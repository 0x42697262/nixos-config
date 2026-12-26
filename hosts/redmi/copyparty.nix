{ config, pkgs, redmiUser, ... }:
{
  environment.etc."copyparty.conf".text = ''
    [global]
      i: 127.0.0.1
      p: 3923
      xff-hdr: cf-connecting-ip
      xff-src: 127.0.0.1/32
      rproxy: 1
      e2dsa
      hist: /var/lib/copyparty/hist
      shr: /shr
      % /var/lib/copyparty/accounts.conf

    [/]
      /srv/storage
      accs:
        rwmda: ${redmiUser}

    [/tmp]
      /srv/storage/tmp
      accs:
        rwmd: *
      flags:
        vmaxb: 10g
  '';

  systemd.services.copyparty = {
    description = "copyparty file server";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    restartTriggers = [ config.environment.etc."copyparty.conf".source ];
    environment = {
      XDG_CONFIG_HOME = "/var/lib/copyparty";
      PYTHONUNBUFFERED = "1";
    };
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
