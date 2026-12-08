cat > /tmp/run.sh <<'G'
export XDG_RUNTIME_DIR=/run/u LANG=C.UTF-8 HOME=/var/tmp/u; cd
( sleep 60; echo stats; echo quit ) | selkie-headless /run/u/wayland-0 1920x1080 /tmp/out.ppm > /tmp/comp.log 2>&1 &
sleep 2
export LIBGL_ALWAYS_SOFTWARE=1
for backend in wayland headless; do
  echo "=== gamescope --backend $backend"
  WAYLAND_DISPLAY=wayland-0 timeout 20 gamescope --backend $backend -W 1920 -H 1080 -- sh -c 'echo CHILD-RAN; sleep 5' > /tmp/gs.log 2>&1
  echo "exit=$?"; grep -vE "^\s*$" /tmp/gs.log | grep -v scriptmgr | sed "s#\x1b\[[0-9;]*m##g" | head -30
done
G
chmod 755 /tmp/run.sh; su u -s /bin/bash -c "timeout 90 bash /tmp/run.sh"
