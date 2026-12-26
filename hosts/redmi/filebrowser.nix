{ ... }:
{
  services.filebrowser = {
    enable = true;
    user = "storage";
    group = "storage";
    settings = {
      address = "0.0.0.0";
      port = 8080;
      root = "/srv/storage";
    };
  };
}
