{ pkgs, redmiUser, ... }:
let
  settings = {
    server = {
      port = 8080;
      listen = "0.0.0.0";
      database = "/var/lib/filebrowser-quantum/database.db";
      cacheDir = "/var/cache/filebrowser-quantum";
      sources = [
        {
          path = "/srv/storage";
          name = "Files";
        }
      ];
    };
    auth.adminUsername = redmiUser;
  };
  configFile = (pkgs.formats.yaml { }).generate "filebrowser-quantum.yaml" settings;
in
{
  systemd.services.filebrowser-quantum = {
    description = "FileBrowser Quantum";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.filebrowser-quantum}/bin/filebrowser-quantum -c ${configFile}";
      User = "storage";
      Group = "storage";
      EnvironmentFile = "-/var/lib/filebrowser-quantum/admin.env";
      StateDirectory = "filebrowser-quantum";
      StateDirectoryMode = "0700";
      CacheDirectory = "filebrowser-quantum";
      CacheDirectoryMode = "0700";
      WorkingDirectory = "/var/lib/filebrowser-quantum";
      UMask = "0077";
      Restart = "on-failure";
      NoNewPrivileges = true;
    };
  };
}
