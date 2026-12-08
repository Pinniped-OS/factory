# usage: bash -s -- 'session command'
pkill -u u 2>/dev/null; sleep 3; rm -rf /run/u/* /tmp/out.ppm /tmp/session.log /tmp/comp.log 2>/dev/null
cat > /tmp/run.sh <<'G'
export XDG_RUNTIME_DIR=/run/u LANG=C.UTF-8 HOME=/var/tmp/u
cd
( sleep 75; echo stats; echo save; sleep 3; echo quit ) | selkie-headless /run/u/wayland-0 1920x1080 /tmp/out.ppm > /tmp/comp.log 2>&1 &
sleep 2
export WAYLAND_DISPLAY=wayland-0 LIBGL_ALWAYS_SOFTWARE=1 XDG_CURRENT_DESKTOP=KDE XDG_SESSION_TYPE=wayland
dbus-run-session -- bash -c "$1 > /tmp/session.log 2>&1 & sleep 70; echo == processes; ps -u u -o stat=,comm= | grep -E 'kwin|plasma|shell|gamescope|steam|Xwayland|bigscreen' ; sleep 12" 2>/tmp/dbus.log
G
chmod 755 /tmp/run.sh; su u -s /bin/bash -c "timeout 120 bash /tmp/run.sh \"$1\""
echo == compositor; tail -8 /tmp/comp.log
echo == session; grep -vE "locale|Qt depends|reconfigure|for more info|If this causes|^dbus-daemon|^\s*$" /tmp/session.log | head -${2:-30}
ls -l /tmp/out.ppm
