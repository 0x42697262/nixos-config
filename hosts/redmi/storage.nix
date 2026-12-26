{ ... }:
{
  users.users.storage = {
    isSystemUser = true;
    group = "storage";
  };
  users.groups.storage = { };
}
