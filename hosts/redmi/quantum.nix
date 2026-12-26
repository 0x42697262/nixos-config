{ pkgs, redmiUser, ... }:
let
  settings = {
    server = {
      port = 8080;
      listen = "127.0.0.1";
      database = "/var/lib/filebrowser-quantum/database.db";
      cacheDir = "/var/cache/filebrowser-quantum";
      sources = [
        {
          path = "/srv/storage";
          name = "Files";
          config.defaultEnabled = false;
        }
        {
          path = "/srv/storage/us";
          name = "us";
          config.defaultEnabled = false;
        }
        {
          path = "/srv/storage/users";
          name = "Personal";
          config = {
            defaultEnabled = false;
            createUserDir = true;
          };
        }
      ];
    };
    auth = {
      adminUsername = redmiUser;
      methods = {
        proxy = {
          enabled = true;
          header = "Cf-Access-Authenticated-User-Email";
        };
        password.enabled = true;
      };
    };
    userDefaults.account.permissions = {
      modify = true;
      share = true;
      create = true;
      delete = true;
      download = true;
    };
  };
  configFile = (pkgs.formats.yaml { }).generate "filebrowser-quantum.yaml" settings;
  grant = pkgs.writeShellApplication {
    name = "quantum-grant";
    runtimeInputs = [
      pkgs.curl
      pkgs.jq
      pkgs.coreutils
      pkgs.gnused
    ];
    text = ''
      usage() {
        echo "usage: sudo quantum-grant <username> [--admin]" >&2
        exit 2
      }
      [ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
      name="$1"
      admin=false
      if [ "$#" -eq 2 ]; then
        [ "$2" = "--admin" ] || usage
        admin=true
      fi
      case "$name" in
        "" | .* | */*) echo "invalid username: $name" >&2; exit 2 ;;
      esac
      [ "$(id -u)" -eq 0 ] || { echo "run with sudo" >&2; exit 1; }
      pw=$(sed -n 's/^FILEBROWSER_ADMIN_PASSWORD=//p' /var/lib/filebrowser-quantum/admin.env)
      url=http://127.0.0.1:8080
      token=$(curl -sf -X POST "$url/api/auth/login?username=${redmiUser}" -H @<(printf 'X-Password: %s\n' "$pw"))
      users=$(curl -sf "$url/api/users" -H "Authorization: Bearer $token")
      id=$(jq -r --arg n "$name" '.[] | select(.username == $n) | .id' <<<"$users")
      if [ -z "$id" ]; then
        echo "no account named $name yet: they must log in once through Cloudflare first" >&2
        exit 1
      fi
      install -d -m 0700 -o storage -g storage "/srv/storage/users/$name"
      body=$(jq -c --arg n "$name" --argjson a "$admin" '
        .[] | select(.username == $n) |
        ((if $a then ["Files"] else [] end) + ["us", "Personal"]) as $src |
        {
          which: ["Scopes", "SidebarLinks", "Permissions"],
          data: {
            permissions: (.permissions + {admin: $a}),
            scopes: [$src[] | {name: ., scope: (if . == "Personal" then "/" + $n else "/" end)}],
            sidebarLinks: ([$src[] | {name: ., category: "source", icon: "", sourceName: ., target: "/"}]
              + [.sidebarLinks[] | select(.category != "source")])
          }
        }' <<<"$users")
      curl -sf -o /dev/null -X PUT "$url/api/users?id=$id" -H "Authorization: Bearer $token" \
        -H @<(printf 'X-Password: %s\n' "$pw") -H "Content-Type: application/json" -d "$body"
      if $admin; then
        echo "$name: Files, us, Personal, admin"
      else
        echo "$name: us, Personal"
      fi
    '';
  };
in
{
  environment.systemPackages = [ grant ];

  systemd.services.filebrowser-quantum = {
    description = "FileBrowser Quantum";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    restartTriggers = [ configFile ];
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
