{ ... }:
{
  users.users.storage = {
    isSystemUser = true;
    group = "storage";
  };
  users.groups.storage = { };

  systemd.tmpfiles.rules = [
    "d /srv/storage 0700 storage storage -"
    "d /srv/storage/tmp 0700 storage storage -"
    "d /srv/storage/us 0700 storage storage -"
    "d /srv/storage/users 0700 storage storage -"
  ];
}
