"""A small macOS frontend to the upstream Xpra 7 seamless client."""
import os
from pathlib import Path
import socket
import sys

import gi
gi.require_version("Gtk", "3.0")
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

def make_client(opts):
    client = create(opts)
    if len(sys.argv) > 2:
        client.after_handshake(lambda: Path(sys.argv[2]).touch())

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
                             "--audio=no", "--webcam=no", "--notifications=no", "--printing=no"]))
