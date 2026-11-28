# Pinniped OS droidc overlay: login-shell settings for Selkie's terminal.

# Links from terminal programs open in Android's browser through droidc.
if [ -x /usr/bin/droidc ] && [ -z "${BROWSER:-}" ]; then
    export BROWSER=/usr/libexec/pinniped-os/droidc-browser
fi

# Claude Code lives in the read-only image and updates with it.
export DISABLE_AUTOUPDATER=1

if [ -t 1 ] && [ -z "${PINNIPED_DROIDC_QUIET:-}" ]; then
    printf 'Pinniped OS Monk for droidc. Run claude-tester to start a Claude Code test session.\n'
fi
