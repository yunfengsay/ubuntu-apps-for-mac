#!/usr/bin/python3
"""Start host-installed Ubuntu applications on the user's Xpra session."""
import base64
import fcntl
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path.home() / ".local/share/ubuntu-apps"
PREFIX = ROOT / "runtime-7/usr"
XPRA = ROOT / "xpra"
RUNTIME = Path(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}") / "ubuntu-apps"
SOCKET = RUNTIME / "x11.sock"
ADDRESS = "socket://" + str(SOCKET)

def prepare_catalog():
    desktops = ["ubuntu", "GNOME"] + os.environ.get("XDG_CURRENT_DESKTOP", "").split(":")
    os.environ["XDG_CURRENT_DESKTOP"] = ":".join(dict.fromkeys(x for x in desktops if x))
    dirs = os.environ.get("XDG_DATA_DIRS", "/usr/local/share:/usr/share").split(":")
    for p in (Path("/var/lib/snapd/desktop"), Path.home()/".local/share/flatpak/exports/share", Path("/var/lib/flatpak/exports/share")):
        if p.is_dir() and str(p) not in dirs:
            dirs.append(str(p))
    os.environ["XDG_DATA_DIRS"] = ":".join(dirs)

def visible_apps():
    from gi.repository import Gio
    return (app for app in Gio.AppInfo.get_all()
            if isinstance(app, Gio.DesktopAppInfo) and app.get_id() and app.should_show())

def app_list():
    programs = []
    preferred = shutil.which("x-terminal-emulator")
    default_name = Path(os.path.realpath(preferred)).name.removesuffix(".wrapper") if preferred else ""
    for app in visible_apps():
        categories = [c for c in (app.get_categories() or "").split(";") if c]
        terminal = "TerminalEmulator" in categories
        filename = app.get_filename() or ""
        source = "Snap" if "/snapd/desktop/" in filename else "Flatpak" if "/flatpak/" in filename else None
        programs.append({"id": app.get_id(), "name": app.get_display_name(), "terminal": terminal,
                         "preferred": terminal and Path(app.get_executable() or "").name == default_name,
                         "categories": categories, "source": source, "keywords": list(app.get_keywords() or [])})
    return {"apps": sorted(programs, key=lambda a: (not a["preferred"], not a["terminal"], a["name"].casefold(), a["id"]))}

def app_icons():
    # Rasterize on the owner of the icon theme. The picker can already launch apps
    # while this optional catalog artwork is being fetched.
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import Gio, GLib, Gtk
    theme = Gtk.IconTheme.new()
    schemas = Gio.SettingsSchemaSource.get_default()
    if schemas and schemas.lookup("org.gnome.desktop.interface", True):
        theme.set_custom_theme(Gio.Settings.new("org.gnome.desktop.interface").get_string("icon-theme"))
    else:
        theme.set_custom_theme("Adwaita")
    images = {}
    total = 0
    for app in sorted(visible_apps(), key=lambda entry: entry.get_id())[:512]:
        icon = app.get_icon()
        info = theme.lookup_by_gicon(icon, 48, Gtk.IconLookupFlags.FORCE_SIZE) if icon else None
        if not info:
            continue
        try:
            ok, data = info.load_icon().save_to_bufferv("png", [], [])
        except GLib.Error:
            continue
        if ok and len(data) <= 32768 and total + len(data) <= 2_000_000:
            images[app.get_id()] = base64.b64encode(data).decode("ascii")
            total += len(data)
    return images

def xpra(*args, timeout=10, env=None):
    r = subprocess.run([str(XPRA), *args], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=timeout, env=env)
    if r.returncode:
        raise RuntimeError((r.stderr or r.stdout or "Xpra command failed").strip()[-1200:])
    return r.stdout

def ensure():
    RUNTIME.mkdir(mode=0o700, exist_ok=True)
    with (RUNTIME / "start.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if SOCKET.is_socket():
            with socket.socket(socket.AF_UNIX) as probe:
                try:
                    probe.connect(str(SOCKET))
                except ConnectionRefusedError:
                    SOCKET.unlink()
                else:
                    return {"socket": str(SOCKET)}
        display = next((n for n in range(157, 250) if not Path(f"/tmp/.X11-unix/X{n}").exists() and not Path(f"/tmp/.X{n}-lock").exists()), None)
        if display is None:
            raise RuntimeError("No free private X display")
        env = dict(os.environ, GDK_BACKEND="x11", QT_QPA_PLATFORM="xcb", XDG_SESSION_TYPE="x11")
        for name in ("DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "DISPLAY"):
            env.pop(name, None)
        xvfb = str(PREFIX / "bin/Xvfb") + " -screen 0 4096x2304x24 +extension GLX +extension RANDR +extension RENDER +extension Composite -nolisten tcp -noreset"
        xpra("seamless", f":{display}", "--backend=x11", "--daemon=yes", "--start-via-proxy=no", "--xvfb=" + xvfb,
             f"--bind={SOCKET}", f"--socket-dirs={RUNTIME}", f"--sessions-dir={RUNTIME}/sessions",
             f"--log-dir={RUNTIME}", "--log-file=x11.log", "--start-new-commands=yes", "--mdns=no",
             "--html=off", "--pulseaudio=no", "--printing=no", "--webcam=no",
             "--exit-with-client=no", "--exit-with-windows=yes", "--session-name=Ubuntu 应用", timeout=20, env=env)
        for _ in range(80):
            if SOCKET.is_socket():
                return {"socket": str(SOCKET)}
            time.sleep(.1)
        log = max((p for p in (RUNTIME / "x11.log", RUNTIME / "x11.log.new") if p.exists()),
                  key=lambda p: p.stat().st_mtime, default=RUNTIME / "x11.log")
        reason = log.read_text(errors="replace").strip().splitlines()[-1] if log.exists() and log.stat().st_size else ""
        raise RuntimeError("Xpra startup failed. " + reason[:300] + " See " + str(log))

def validate(request):
    from gi.repository import Gio
    if not isinstance(request, dict):
        raise ValueError("Invalid launch request")
    appid = request.get("id")
    binary = request.get("executable")
    values = request.get("files", [])
    if bool(appid) == bool(binary) or not isinstance(values, list) or any(not isinstance(v, str) or not os.path.isabs(v) or "\0" in v for v in values):
        raise ValueError("Choose a desktop application or an absolute Ubuntu executable path")
    if appid:
        app = Gio.DesktopAppInfo.new(appid)
        if app is None or not app.should_show():
            raise ValueError(f"Application is unavailable: {appid}")
        return app
    if not isinstance(binary, str) or not os.path.isabs(binary) or not os.path.isfile(binary) or not os.access(binary, os.X_OK):
        raise ValueError("The Ubuntu path must be an executable file")
    return None

def save_reply(path, **data):
    tmp = path.with_suffix(".pending")
    tmp.write_text(json.dumps(data, ensure_ascii=False))
    tmp.replace(path)

def clean_app_environment():
    # The private Xpra Python and codec libraries belong to the server, not to host apps.
    for name in ("PYTHONPATH", "GI_TYPELIB_PATH", "LD_LIBRARY_PATH", "PATH", "XDG_DATA_DIRS"):
        if name in os.environ:
            values = [v for v in os.environ[name].split(":") if v and not v.startswith(str(PREFIX))]
            if values:
                os.environ[name] = ":".join(values)
            else:
                os.environ.pop(name, None)
    for name in ("SESSION_MANAGER", "GIO_LAUNCHED_DESKTOP_FILE", "GIO_LAUNCHED_DESKTOP_FILE_PID"):
        os.environ.pop(name, None)
    # Recheck PATH for programs installed under the user's normal Ubuntu account.
    exe = [str(Path.home()/".local/bin"), "/usr/local/bin", "/usr/bin", "/bin", "/snap/bin"]
    os.environ["PATH"] = ":".join(dict.fromkeys(os.environ.get("PATH", "").split(":") + exe)).strip(":")
    prepare_catalog()

def dispatch(request, reply, wayland=False):
    from gi.repository import Gio, GLib
    clean_app_environment()
    app = validate(request)
    if wayland:
        os.environ.update(GDK_BACKEND="wayland", QT_QPA_PLATFORM="wayland", XDG_SESSION_TYPE="wayland")
    else:
        for k in ("WAYLAND_DISPLAY", "WAYLAND_SOCKET"):
            os.environ.pop(k, None)
        os.environ.update(GDK_BACKEND="x11", QT_QPA_PLATFORM="xcb", XDG_SESSION_TYPE="x11")
    # D-Bus launches some desktop applications itself. Set its activation environment
    # on this virtual session's own bus before asking GIO to launch them.
    bus = os.environ.get("DBUS_SESSION_BUS_ADDRESS", "")
    if not bus or bus.split(",")[0] == f"unix:path=/run/user/{os.getuid()}/bus":
        raise RuntimeError("The virtual display has no private D-Bus session")
    keys = ("DISPLAY", "XAUTHORITY", "XDG_CURRENT_DESKTOP", "XDG_SESSION_TYPE", "PATH", "XDG_DATA_DIRS",
            "PYTHONPATH", "LD_LIBRARY_PATH", "GI_TYPELIB_PATH", "GDK_BACKEND", "QT_QPA_PLATFORM", "WAYLAND_DISPLAY")
    subprocess.run(["/usr/bin/dbus-update-activation-environment", *[k+"="+os.environ.get(k, "") for k in keys]],
                   check=True, stdin=subprocess.DEVNULL)
    files = request.get("files", [])
    if app is not None:
        # Use the desktop entry's declared executable in this virtual session;
        # activation-only services can delegate to the physical user manager.
        if app.get_boolean("DBusActivatable") and app.get_string("Exec") and app.get_filename():
            entry = GLib.KeyFile()
            entry.load_from_file(app.get_filename(), GLib.KeyFileFlags.KEEP_TRANSLATIONS)
            entry.set_boolean("Desktop Entry", "DBusActivatable", False)
            app = Gio.DesktopAppInfo.new_from_keyfile(entry) or app
        app.launch([Gio.File.new_for_path(f) for f in files], None)
        if reply.parent.is_dir():
            save_reply(reply, ok=True)
    else:
        executable = request["executable"]
        if executable.startswith(str(PREFIX) + "/"):
            os.environ["LD_LIBRARY_PATH"] = str(PREFIX / "lib/x86_64-linux-gnu")
        proc = subprocess.Popen([executable, *files], stdin=subprocess.DEVNULL)
        if reply.parent.is_dir():
            save_reply(reply, ok=True)
        if wayland:
            return proc.wait()
    if wayland:
        # GIO can transfer ownership to a D-Bus service. Keep Cage while any client is attached
        # to this compositor's private Wayland socket, even when the original launcher exits.
        name = os.environ["WAYLAND_DISPLAY"]
        wl = str(Path(os.environ["XDG_RUNTIME_DIR"]) / name) if not name.startswith("/") else name
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            peers = subprocess.check_output(["/usr/bin/ss", "-xH", "state", "established", "src", wl], text=True)
            if peers.strip():
                deadline = time.monotonic() + 3
            time.sleep(1)
    return 0

def worker(request_file, endpoint):
    filepath = Path(request_file)
    reply = filepath.with_name("reply.json")
    try:
        request = json.loads(filepath.read_text())
        if endpoint == "cage":
            os.environ.update(WLR_BACKENDS="x11", WLR_RENDERER="pixman", WLR_LIBINPUT_NO_DEVICES="1")
            os.environ.pop("WAYLAND_DISPLAY", None)
            os.environ.pop("WAYLAND_SOCKET", None)
            os.environ["LD_LIBRARY_PATH"] = str(PREFIX / "lib/x86_64-linux-gnu")
            cage = str(PREFIX / "bin/cage")
            os.execv(cage, [cage, "--", "/usr/bin/dbus-run-session", "--", "/usr/bin/python3", str(Path(__file__).resolve()), "wayland-client", str(filepath)])
        return dispatch(request, reply, wayland=endpoint == "wayland-client")
    except Exception as ex:
        if reply.parent.is_dir():
            save_reply(reply, error=str(ex))
        raise

def launch(request):
    validate(request)
    if request.get("mode", "x11") not in ("x11", "wayland"):
        raise ValueError("Unknown display mode")
    result = ensure()
    with tempfile.TemporaryDirectory(prefix="launch-", dir=RUNTIME) as tmp:
        path = Path(tmp) / "request.json"
        path.write_text(json.dumps(request, ensure_ascii=False))
        endpoint = "cage" if request.get("mode") == "wayland" else "x11-client"
        xpra("control", ADDRESS, "start", "/usr/bin/python3", str(Path(__file__).resolve()), endpoint, str(path))
        for _ in range(100):
            reply = path.with_name("reply.json")
            if reply.exists():
                data = json.loads(reply.read_text())
                if "error" in data:
                    raise RuntimeError(data["error"])
                return result
            time.sleep(.1)
        raise RuntimeError("The Ubuntu application did not acknowledge launch. See " + str(RUNTIME / "x11.log"))

if __name__ == "__main__":
    prepare_catalog()
    try:
        operation = sys.argv[1]
        if operation in ("x11-client", "wayland-client", "cage"):
            sys.exit(worker(sys.argv[2], operation))
        if operation == "catalog":
            result = app_list()
        elif operation == "icons":
            result = app_icons()
        elif operation == "directory":
            directory = json.load(sys.stdin).get("path")
            if not isinstance(directory, str) or not os.path.isabs(directory) or not os.path.isdir(directory):
                raise ValueError("找不到这个 Ubuntu 文件夹。")
            result = {"path": directory}
        elif operation == "ensure":
            result = ensure()
        elif operation == "resume":
            if not SOCKET.is_socket():
                raise ValueError("当前没有待恢复的 Ubuntu 窗口。")
            result = {"socket": str(SOCKET)}
        elif operation == "launch":
            result = launch(json.load(sys.stdin))
        else:
            raise ValueError("Unknown operation")
        print(json.dumps(result, ensure_ascii=False))
    except Exception as exc:
        print(str(exc), file=sys.stderr)
        sys.exit(1)
