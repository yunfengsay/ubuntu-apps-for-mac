"""A small macOS frontend to the upstream Xpra 7 seamless client."""
import os
from pathlib import Path
import socket
import sys
from time import monotonic

import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, GLib, Gtk
from xpra.scripts import main as entry

# GDK Quartz does a potentially blocking reverse DNS lookup for this informational label.
Gdk.Screen.make_display_name = lambda _screen: socket.gethostname()
# Xpra calls this hook on its GTK connection worker. Imports and toolkit startup can
# run while Ubuntu is opening the application. EOF also handles a cancelled launch.
connect = entry.connect_or_fail

def connect_when_forwarded(display):
    if sys.stdin.buffer.read(1) != bytes([1]):
        raise RuntimeError("The launcher closed before the SSH tunnel was ready")
    return connect(display)

entry.connect_or_fail = connect_when_forwarded
create = entry.make_client
parent = os.getppid()

def configure_window_input(client):
    ping = client.get_subsystem("ping")
    windows = client.get_subsystem("window")
    if not windows:
        return
    # Quartz represents Command with both a virtual and a physical modifier bit.
    keymap = Gdk.Keymap.get_for_display(Gdk.Display.get_default())
    close_key, primary = Gtk.accelerator_parse("<Primary>w")
    _, close_modifiers = keymap.map_virtual_modifiers(primary)
    accelerator_mask = Gtk.accelerator_get_default_mod_mask()
    held_close_key = None
    until = 0.0
    timer = 0
    last_sent_ms = 0

    def tick():
        nonlocal timer, last_sent_ms
        now = monotonic()
        if now >= until or not ping.server_ok():
            timer = 0
            return False
        # Leave at most one of our probes outstanding, even on a stalled connection.
        if ping.last_echoed_time >= last_sent_ms:
            last_sent_ms = int(now * 1000)
            ping.send_ping()
        return True

    def on_input(window, event):
        nonlocal held_close_key, until, timer
        if event.type == Gdk.EventType.KEY_RELEASE and event.hardware_keycode == held_close_key:
            held_close_key = None
            return True
        if event.type != Gdk.EventType.KEY_PRESS:
            return False
        if not event.state & primary:
            held_close_key = None
        elif (Gdk.keyval_to_lower(event.keyval) == close_key
              and (event.state & accelerator_mask) == close_modifiers
              and not window.is_OR()):
            if held_close_key != event.hardware_keycode:
                held_close_key = event.hardware_keycode
                # GTK's normal delete event asks this Ubuntu window to close.
                window.close()
            return True
        if ping and ping.pings:
            until = monotonic() + 1.1
            if not timer:
                timer = GLib.timeout_add(75, tick)
        return False

    def suspend(*_args):
        nonlocal timer, last_sent_ms
        if timer:
            GLib.source_remove(timer)
        timer = last_sent_ms = 0

    windows.connect("new-window", lambda _manager, window: window.connect("event", on_input))
    if power := client.get_subsystem("power"):
        power.connect("suspend", suspend)

def make_client(opts):
    client = create(opts)
    configure_window_input(client)

    def connected():
        # GTK sets an Xpra icon during startup. Use the signed window host's icon
        # once the Cocoa application is ready and before announcing the connection.
        from AppKit import NSApplication, NSBundle, NSImage
        icon = NSBundle.mainBundle().pathForResource_ofType_("AppIcon", "icns")
        if icon:
            NSApplication.sharedApplication().setApplicationIconImage_(NSImage.alloc().initWithContentsOfFile_(icon))
        if len(sys.argv) > 2:
            Path(sys.argv[2]).touch()
    client.after_handshake(connected)

    def check_parent():
        if os.getppid() != parent:
            client.quit(0)
            return False
        return True
    GLib.timeout_add_seconds(5, check_parent)

    from xpra.client.subsystem.window.manager import WindowManagerClient
    show = WindowManagerClient.show_window

    def show_window(manager, wid, window, meta, override):
        result = show(manager, wid, window, meta, override)
        # Some undecorated GTK surfaces initially advertise just their header as
        # their entire window. Expand only resizable, ordinary top-level windows
        # that actually opened at that minimum. Leave dialogs and fixed sizes alone.
        kinds = meta.strtupleget("window-type", ())
        hints = meta.dictget("size-constraints", {})
        minimum = hints.get("minimum-size", (0, 0))
        maximum = hints.get("maximum-size", (65535, 65535))
        if not override and not meta.intget("transient-for", 0) and "NORMAL" in kinds and not meta.boolget("decorations", True):
            def expand():
                width, height = window.get_size()
                if (window.get_mapped() and window.get_resizable() and len(minimum) == len(maximum) == 2
                        and 0 < minimum[1] <= 128 and height <= minimum[1] + 2
                        and maximum[0] >= 620 and maximum[1] >= 400):
                    screen = window.get_screen()
                    Gtk.Window.resize(window, min(800, maximum[0], screen.get_width()), min(520, maximum[1], screen.get_height()))
                return False
            GLib.timeout_add(180, expand)
        return result
    WindowManagerClient.show_window = show_window
    return client

entry.make_client = make_client
sys.exit(entry.main("xpra", ["xpra", "attach", sys.argv[1], "--splash=no", "--reconnect=no", "--opengl=auto",
                             "--window-close=forward", "--audio=no", "--webcam=no", "--notifications=no", "--printing=no"]))
