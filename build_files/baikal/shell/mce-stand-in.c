/* A stand-in for mce, the Nemo hardware daemon, on the system bus.
 *
 * asteroid-launcher shows its window only once mce says the display is on
 * (LipstickCompositor::reactOnDisplayStateChanges). Under droidc Android
 * owns the display, so this answers "on" and nothing else: every other mce
 * request gets D-Bus's own UnknownMethod error.
 *
 * One small C program, not a script: starting a process is slow under
 * proot on a watch.
 */
#include <stdio.h>
#include <string.h>
#include <systemd/sd-bus.h>

static int display_status(sd_bus_message *m, void *userdata, sd_bus_error *error) {
    (void)userdata;
    (void)error;
    return sd_bus_reply_method_return(m, "s", "on");
}

static const sd_bus_vtable request_vtable[] = {
    SD_BUS_VTABLE_START(0),
    SD_BUS_METHOD("get_display_status", "", "s", display_status, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_VTABLE_END,
};

int main(void) {
    sd_bus *bus = NULL;
    int r = sd_bus_open_system(&bus);
    if (r < 0) {
        fprintf(stderr, "baikal-mce: no system bus: %s\n", strerror(-r));
        return 1;
    }
    r = sd_bus_add_object_vtable(bus, NULL, "/com/nokia/mce/request", "com.nokia.mce.request",
                                 request_vtable, NULL);
    if (r >= 0)
        r = sd_bus_request_name(bus, "com.nokia.mce", 0);
    if (r < 0) {
        fprintf(stderr, "baikal-mce: can't be com.nokia.mce: %s\n", strerror(-r));
        return 1;
    }
    /* For a shell that asked before this had the name. */
    sd_bus_emit_signal(bus, "/com/nokia/mce/signal", "com.nokia.mce.signal", "display_status_ind", "s", "on");
    for (;;) {
        r = sd_bus_process(bus, NULL);
        if (r < 0)
            return 1;
        if (r == 0 && sd_bus_wait(bus, UINT64_MAX) < 0)
            return 1;
    }
}
