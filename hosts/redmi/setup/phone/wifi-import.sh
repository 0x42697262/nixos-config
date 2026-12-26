#!/system/bin/sh
SRC=/data/misc/apexdata/com.android.wifi/WifiConfigStore.xml
DST=/data/alpine/rootfs/etc/wpa_supplicant/wpa_supplicant.conf
CONFD=/data/alpine/rootfs/etc/conf.d/wifi

COUNTRY=${1:-$WIFI_COUNTRY}
if [ -z "$COUNTRY" ] && [ -t 0 ]; then
  printf 'Wi-Fi country code (2 letters, e.g. JP, US, DE; empty = none): '
  read -r COUNTRY
fi
COUNTRY=$(printf '%s' "$COUNTRY" | tr 'a-z' 'A-Z')
case "$COUNTRY" in
  "") COUNTRY_LINE="" ;;
  [A-Z][A-Z]) COUNTRY_LINE="country=$COUNTRY" ;;
  *) echo "invalid country code: $COUNTRY (expected 2 letters)" >&2; exit 1 ;;
esac

get() { sed -n "s|.*<string name=\"$1\">\(.*\)</string>.*|\1|p" "$SRC" | head -1 \
        | sed 's/&quot;/"/g; s/&apos;/'"'"'/g; s/&lt;/</g; s/&gt;/>/g; s/&amp;/\&/g'; }
SSID=$(get SSID); PSK=$(get PreSharedKey); KEY=$(get ConfigKey)
case "$KEY" in
  *SAE) KM="SAE WPA-PSK"; PMF="ieee80211w=1" ;;
  *)    KM="WPA-PSK";     PMF="" ;;
esac
mkdir -p "${DST%/*}"
umask 077
cat > "$DST" <<CONF
ctrl_interface=/run/wpa_supplicant
update_config=0
$COUNTRY_LINE

network={
	ssid=$SSID
	psk=$PSK
	key_mgmt=$KM
	$PMF
}
CONF
chmod 600 "$DST"
unset SSID PSK
echo "written: $DST (mode $(stat -c %a "$DST")), security: $KM, country: ${COUNTRY:-none (world regulatory domain)}"

MAC=$(get RandomizedMacAddress)
if [ -n "$MAC" ] && [ -f "$CONFD" ]; then
  sed -i "s/^MAC=.*/MAC=$MAC/" "$CONFD" && echo "fixed MAC written to $CONFD"
fi
