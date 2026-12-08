export DEBIAN_FRONTEND=noninteractive
rm -rf /etc/apt/sources.list.d/*; echo "deb http://deb.debian.org/debian forky main" > /etc/apt/sources.list
apt-get update -qq && apt-get install -y -qq --no-install-recommends plasma-bigscreen kwin-wayland dbus-daemon libgl1-mesa-dri sway grim fonts-noto-core > /tmp/apt.log 2>&1 || { tail -20 /tmp/apt.log; exit 1; }
dpkg-query -W kwin-wayland plasma-bigscreen plasma-workspace
setcap -r /usr/bin/kwin_wayland 2>/dev/null; setcap -r /usr/bin/sway 2>/dev/null
useradd -m u; mkdir -p /run/u /tmp/.X11-unix; chmod 1777 /tmp/.X11-unix; chown u /run/u; chmod 700 /run/u; ls /dev/dri 2>&1
printf 'output HEADLESS-1 resolution 1920x1080\ndefault_border none\nxwayland disable\n' > /tmp/sway.conf
cat > /tmp/run.sh <<'G'
export XDG_RUNTIME_DIR=/run/u LANG=C.UTF-8 HOME=/home/u; cd
WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
sleep 3
export WAYLAND_DISPLAY=$(cd /run/u && ls wayland-? | head -1) LIBGL_ALWAYS_SOFTWARE=1 XDG_CURRENT_DESKTOP=KDE XDG_SESSION_TYPE=wayland QT_FORCE_STDERR_LOGGING=1
HOSTSOCK=$WAYLAND_DISPLAY dbus-run-session -- bash -c 'plasma-bigscreen-wayland > /tmp/session.log 2>&1 & sleep 100; ps -u u -o stat=,comm= | grep -E "^S.*(kwin|plasma|Xwayland)"; WAYLAND_DISPLAY=$HOSTSOCK grim /tmp/shot.png' 2>/tmp/dbus.log
G
chmod 755 /tmp/run.sh; su u -s /bin/bash -c "timeout 140 bash /tmp/run.sh"
grep -iE "compos|qpainter|quit|broken|isn't supported" /tmp/session.log | head -12; ls -l /tmp/shot.png
