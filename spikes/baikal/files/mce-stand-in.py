#!/usr/bin/env python3
"""A stand-in for mce, the Nemo hardware daemon, on the system bus.

asteroid-launcher shows its window only once mce says the display is on
(LipstickCompositor::reactOnDisplayStateChanges). Under droidc there is no
display to manage: Android owns it. So this answers "on" and nothing else.
Every other mce request gets D-Bus's own UnknownMethod error.
"""
import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

NAME = "com.nokia.mce"
REQUEST = "com.nokia.mce.request"
SIGNAL = "com.nokia.mce.signal"


class Mce(dbus.service.Object):
    @dbus.service.method(REQUEST, out_signature="s")
    def get_display_status(self):
        return "on"

    @dbus.service.signal(SIGNAL, signature="s")
    def display_status_ind(self, state):
        pass


class Signals(Mce):
    pass


dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.SystemBus()
name = dbus.service.BusName(NAME, bus)
Mce(bus, "/com/nokia/mce/request")
signals = Signals(bus, "/com/nokia/mce/signal")
GLib.timeout_add(500, lambda: signals.display_status_ind("on") or False)
GLib.MainLoop().run()
