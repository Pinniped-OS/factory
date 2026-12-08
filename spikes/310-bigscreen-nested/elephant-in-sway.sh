pkill -9 -u u 2>/dev/null; sleep 2; rm -rf /run/u/* /tmp/shot.png /tmp/session.log 2>/dev/null
printf 'output HEADLESS-1 resolution 1920x1080\ndefault_border none\nxwayland disable\n' > /tmp/sway.conf
cat > /tmp/run.sh <<'G'
export XDG_RUNTIME_DIR=/run/u LANG=C.UTF-8 HOME=/var/tmp/u; cd
WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway --unsupported-gpu -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
sleep 3
export WAYLAND_DISPLAY=$(cd /run/u && ls wayland-? | head -1) LIBGL_ALWAYS_SOFTWARE=1 XDG_CURRENT_DESKTOP=KDE XDG_SESSION_TYPE=wayland QT_FORCE_STDERR_LOGGING=1
echo "host socket $WAYLAND_DISPLAY"
HOSTSOCK=$WAYLAND_DISPLAY dbus-run-session -- bash -c 'mkdir -p /tmp/.X11-unix; KWIN_COMPOSE=Q /usr/bin/plasma-bigscreen-wayland > /tmp/session.log 2>&1 & sleep 75; echo == processes; ps -u u -o stat=,comm= | grep -E "kwin|plasma|Xwayland|bigscreen"; WAYLAND_DISPLAY=$HOSTSOCK grim /tmp/shot.png' 2>/tmp/dbus.log
G
mkdir -p /tmp/.X11-unix; chmod 1777 /tmp/.X11-unix; chmod 755 /tmp/run.sh; su u -s /bin/bash -c "timeout 120 bash /tmp/run.sh"
echo == session; grep -vE "locale|Qt depends|reconfigure|for more info|If this causes|^dbus-daemon|^\s*$" /tmp/session.log | grep -iE "kwin|fail|error|shut|backend|support" | head -25
ls -l /tmp/shot.png
