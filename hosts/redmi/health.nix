{ config, pkgs, ... }:
let
  phone-health = pkgs.writeShellApplication {
    name = "phone-health";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gawk
      config.systemd.package
    ];
    text = ''
      B=/sys/class/power_supply/battery
      Q=/sys/class/qcom-battery
      U=""
      for d in /sys/devices/platform/soc/*.ufshc; do
        if [ -d "$d/health_descriptor" ]; then
          U=$d
          break
        fi
      done

      val() { cat "$1" 2>/dev/null || echo "?"; }

      life() {
        case "$1" in
          0x00) echo "not reported" ;;
          0x0[1-9] | 0x0a | 0x0A)
            n=$((16#''${1#0x}))
            echo "$(((n - 1) * 10))-$((n * 10))% of rated life used"
            ;;
          0x0b | 0x0B) echo "EXCEEDED rated life" ;;
          *) echo "unknown ($1)" ;;
        esac
      }

      eol() {
        case "$1" in
          0x00) echo "not reported" ;;
          0x01) echo "normal" ;;
          0x02) echo "WARNING: 80% of spare blocks used" ;;
          0x03) echo "CRITICAL: 90% of spare blocks used" ;;
          *) echo "unknown ($1)" ;;
        esac
      }

      full=$(val "$B/charge_full")
      design=$(val "$B/charge_full_design")
      temp=$(val "$B/temp")
      volt=$(val "$B/voltage_now")
      curr=$(val "$B/current_now")
      suspend=$(val "$Q/input_suspend")

      echo "Battery"
      printf '  %-16s %s\n' "status" "$(val "$B/status")"
      printf '  %-16s %s\n' "health" "$(val "$B/health")"
      printf '  %-16s %s%%\n' "charge" "$(val "$B/capacity")"
      awk -v f="$full" -v d="$design" 'BEGIN { if (d > 0) printf "  %-16s %.1f%% of design (%d / %d mAh)\n", "capacity", f * 100 / d, f / 1000, d / 1000 }'
      awk -v t="$temp" 'BEGIN { printf "  %-16s %.1f C\n", "temperature", t / 10 }'
      awk -v v="$volt" -v i="$curr" 'BEGIN { printf "  %-16s %.2f V, %d mA (%.2f W, negative = discharging)\n", "power", v / 1e6, i / 1000, v * i / 1e12 }'
      case "$suspend" in
        1) printf '  %-16s %s\n' "charging" "paused (battery cap)" ;;
        0) printf '  %-16s %s\n' "charging" "allowed" ;;
      esac
      printf '  %-16s %s\n' "cycle count" "$(val "$B/cycle_count") (unreliable on this phone)"

      echo
      echo "Storage (UFS)"
      if [ -n "$U" ]; then
        spec=$(val "$U/device_descriptor/specification_version")
        spec=''${spec#0x}
        printf '  %-16s %s %s, UFS %d.%s\n' "chip" "$(val "$U/string_descriptors/manufacturer_name")" "$(val "$U/string_descriptors/product_name")" "$((16#''${spec:0:2}))" "''${spec:2:1}"
        printf '  %-16s %s\n' "wear (area A)" "$(life "$(val "$U/health_descriptor/life_time_estimation_a")")"
        printf '  %-16s %s\n' "wear (area B)" "$(life "$(val "$U/health_descriptor/life_time_estimation_b")")"
        printf '  %-16s %s\n' "spare blocks" "$(eol "$(val "$U/health_descriptor/eol_info")")"
      else
        echo "  no UFS health descriptor found"
      fi
      df -h / | awk 'NR == 2 { printf "  %-16s %s used of %s (%s), %s free\n", "filesystem", $3, $2, $5, $4 }'

      echo
      echo "Sync server (akon-sync)"
      printf '  %-16s %s\n' "service" "$(systemctl is-active akon-sync.service || true)"
      if [ "$(systemctl is-failed akon-sync-backup.service || true)" = failed ]; then
        printf '  %-16s %s\n' "backup job" "FAILED (journalctl -u akon-sync-backup)"
      fi
      backups=${config.services.akon-sync.backupDir}
      if [ -r "$backups" ] && [ -x "$backups" ]; then
        newest=$(find "$backups" -maxdepth 1 -name 'sync-*.db' -printf '%T@\n' | sort -n | tail -n 1)
        if [ -n "$newest" ]; then
          awk -v t="''${newest%.*}" -v now="$(date +%s)" 'BEGIN { s = now - t; if (s < 172800) printf "  %-16s %.1f hours ago\n", "newest backup", s / 3600; else printf "  %-16s %.1f days ago (STALE)\n", "newest backup", s / 86400 }'
        else
          printf '  %-16s %s\n' "newest backup" "none yet"
        fi
      else
        printf '  %-16s %s\n' "newest backup" "? (run with sudo)"
      fi
    '';
  };
in
{
  environment.systemPackages = [ phone-health ];
}
