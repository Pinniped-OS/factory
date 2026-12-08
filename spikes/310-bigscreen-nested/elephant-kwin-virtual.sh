useradd -m -d /var/tmp/u u 2>/dev/null; mkdir -p /run/u; chown u /run/u; chmod 700 /run/u; setcap -r /usr/bin/kwin_wayland
cat > /tmp/run.sh <<'G'
export XDG_RUNTIME_DIR=/run/u LANG=C.UTF-8 HOME=/var/tmp/u LIBGL_ALWAYS_SOFTWARE=1 QT_FORCE_STDERR_LOGGING=1; cd
for compose in default Q; do
  echo "=== kwin_wayland --virtual, KWIN_COMPOSE=$compose"
  [ $compose = Q ] && export KWIN_COMPOSE=Q
  timeout 20 kwin_wayland --virtual --width 1920 --height 1080 --socket wayland-9 > /tmp/kwin.log 2>&1
  echo "exit=$? (124 = still running at 20 s)"; grep -iE "compos|qpainter|opengl|egl|drm|quit|broken" /tmp/kwin.log | head -12
done
G
chmod 755 /tmp/run.sh; su u -s /bin/bash -c "timeout 60 bash /tmp/run.sh"
