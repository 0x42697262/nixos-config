{ pkgs, ... }:
{
  users.users.cloudflared = {
    isSystemUser = true;
    group = "cloudflared";
  };
  users.groups.cloudflared = { };

  systemd.services.cloudflared-tunnel = {
    description = "Cloudflare Tunnel";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    unitConfig.ConditionPathExists = "/var/lib/cloudflared/token";
    serviceConfig = {
      ExecStart = "${pkgs.cloudflared}/bin/cloudflared tunnel --no-autoupdate --protocol http2 run --token-file /var/lib/cloudflared/token";
      User = "cloudflared";
      Group = "cloudflared";
      StateDirectory = "cloudflared";
      StateDirectoryMode = "0700";
      NoNewPrivileges = true;
      Restart = "always";
      RestartSec = 5;
    };
  };
}
