"""Two classes of fault, held at the sink and not at the case that was reported.

C1, private text on a command line. Any local user reads /proc/<pid>/cmdline,
so no value a person, a device or the API wrote may be an argument of a process
the plugin starts. Every place QML starts a process is found (`command:`,
`.command =`, `execDetached(`, `.exec(` on any receiver, `openUrlExternally(`, and
the two helpers that pass an argv on: `run(` and `launch(`), the argv is
followed through the variables, `.concat(`, `.push(` and ternaries that build
it, and every element that is not a string literal must be in ARGV_ALLOWED
with the reason it is not private text. A new expression fails the build until
a reviewer reads it and adds it. An allowed bare name (`id`) matches by its
text, so every value it is given in its file is read too (ASSIGNED_ALLOWED),
and so is every value a caller passes a function parameter of that name that
reaches a command line (a literal, an expression allowed in the caller's file,
or ASSIGNED_ALLOWED).
(tests/test_qml.py keeps the checks on the
verbs that carry text.)

C2, the clipboard read without a paste by the user. QQuickTextInput reads the
clipboard on focus and on every change, so no type built on it may be used:
TextInput, TextField, TextArea, and every type of Omarchy's `qs.Ui` that
contains one (NumberField, MultiSelect, SearchableDropdown, TextField).
`Quickshell.clipboardText` is read nowhere: it reads the whole clipboard in the
shell's process, with no byte limit and no deadline. The paste key runs
`wl-paste` out of the shell, bounded, in Clipboard.qml only; no `wl-paste` or
`cliphist` anywhere else the plugin runs code. `wl-copy` is in Clipboard.qml
only, and the text it copies goes over its stdin, never its command line.
(tests/test_panelfield.py keeps the checks on the clipboard door itself.)"""

import glob
import os
import re
import shutil
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
OMARCHY_UI = "/usr/share/omarchy/shell/Ui"


# ---- C1: the allowlist ------------------------------------------------------
# (file, verb, expression) -> why the expression is not private text. `verb` is
# the first string literal of the argv it is in ("" when there is none); "*"
# stands for any verb in that file. Add a line only after reading what the
# expression holds at every place it is built.
ARGV_ALLOWED = {
    # the bridge and the ids of devices: no text a person wrote
    ("Service.qml", "*", "bridge"): "the bridge's path, in this plugin's folder",
    ("Service.qml", "*", "root.bridge"): "the bridge's path, in this plugin's folder",
    ("ContactsService.qml", "*", "bridge"): "the bridge's path, in this plugin's folder",
    ("SmsService.qml", "*", "sms.bridge"): "the bridge's path, in this plugin's folder",
    ("Service.qml", "*", "id"): "a device's id (KDE Connect's), the `id` of every function that takes one",
    ("Service.qml", "*", "String(id)"): "a device's id (KDE Connect's), made a string",
    ("Service.qml", "*", "device.id"): "the followed device's id",
    ("Service.qml", "*", "deviceId"): "a device's id (KDE Connect's)",
    ("Service.qml", "*", "String(device.id)"): "the followed device's id, made a string",
    ("ContactsService.qml", "*", "deviceId"): "a device's id (KDE Connect's)",
    ("SmsService.qml", "*", "sms.deviceId"): "a device's id (KDE Connect's)",
    # calls: the number and the digits go over stdin
    ("Service.qml", "call", "v[0]"): "a verb from callAction's table of literals",
    ("Service.qml", "call", "v[1]"): "a call's id from the telephony service, on/off, or the volume as a number; never a number dialled",
    ("Service.qml", "dial", "c.device"): "a device's id; the number goes over stdin",
    ("Service.qml", "call-audio", "root.callAudioDevice"): "a device's id",
    # notifications: ids and the name of a button; the reply goes over stdin
    ("Service.qml", "dismiss", "n.id"): "a notification's key (KDE Connect's), not its text",
    ("Service.qml", "action", "n.id"): "a notification's key (KDE Connect's), not its text",
    ("Service.qml", "action", "action"): "the name of a button the app gave the notification (Reply, Archive), not message text",
    ("Service.qml", "reply", "n.replyId"): "KDE Connect's id for the reply (a uuid); the reply text goes over stdin",
    # the setup steps: Model.deviceSetup's table of fixes
    ("Service.qml", "device-fix", "s.fix.what"): "a literal from Model.deviceSetup's steps",
    ("Service.qml", "device-fix", "s.fix.arg"): "a step's argument from Model.deviceSetup: a plugin name, a permission, a Bluetooth address; never text or a number from a message or a contact",
    ("Service.qml", "fix", "what"): "a fix's name, a literal from Model",
    ("Service.qml", "fix", 'String(what).split(" ")'): "a fix's name (and its argument), a literal from Model",
    ("Service.qml", "fix", 'String(plan.what).split(" ")'): "the fix the card described, a literal from Model",
    ("Service.qml", "fix", "plan.hash"): "the hash of the plan the card described",
    ("Service.qml", "omarchy", "prompt"): "the Fix with AI prompt, as Omarchy's `omarchy agent prompt` takes it; Model.aiPrompt quotes and caps what a device sent and names a device by its kind (tests/model.test.js)",
    # the screen and apps
    ("Service.qml", "screen-open", "pkg || \"\""): "an Android package name from the device's app list",
    ("Service.qml", "screen-open", "label || \"\""): "an app's display name (Camera), by which its window is found; not message text, contacts or numbers",
    ("Service.qml", "screen-open", "sound"): "here, phone or both (Model.soundPlace)",
    ("Service.qml", "screen-open", "placeArgs(place)"): "--at and --ctx: window geometry and the monitor's numbers and name",
    ("Service.qml", "screen-dock", "placeArgs(place)"): "--at and --ctx: window geometry and the monitor's numbers and name",
    ("Service.qml", "screen-sound", "pkg || \"\""): "an Android package name from the device's app list",
    ("Service.qml", "screen-sound", "label || \"\""): "an app's display name, by which its window is found; not message text, contacts or numbers",
    ("Service.qml", "screen-sound", "sound"): "here, phone or both (Model.soundPlace)",
    ("Service.qml", "screen-volume", "pkg || \"\""): "an Android package name from the device's app list",
    ("Service.qml", "screen-volume", "label || \"\""): "an app's display name, by which its window is found; not message text, contacts or numbers",
    ("Service.qml", "screen-volume", "Number(extra.level).toFixed(2)"): "a volume as a number",
    ("Service.qml", "screen-volume", "extra.mute"): "on, off or toggle",
    ("Service.qml", "screen-watch", "JSON.stringify(ctx)"): "the window's geometry and the monitor (Panel.dockCtx): numbers and the monitor's name",
    ("Service.qml", "screen-watch", "String(st.serial)"): "the device's adb serial",
    ("Service.qml", "app-forget", "pkg"): "an Android package name from the device's app list",
    # files: the plugin's own paths in its cache or in Downloads
    ("Service.qml", "open-file", "String(path)"): "a file's path in the cache or in Downloads; a received file's name is the device's, and names a file, not message text",
    ("Service.qml", "copy-file", "String(path)"): "a file's path in the cache or in Downloads",
    ("Service.qml", "save-file", "path"): "a file's path in the cache",
    ("Service.qml", "save-file", "Model.deviceLabel(device)"): "the device's name, as the user called it",
    ("Service.qml", "safe-art", "path"): "a path in the plugin's art cache",
    ("Service.qml", "received-dismiss", "entry.path"): "a received file's path in Downloads",
    ("Service.qml", "uwsm-app", "Model.fileUri(path)"): "a file's path in the cache or in Downloads, as a URI",
    ("SmsService.qml", "open-file", "ev.path"): "a picture's path in the plugin's sandboxed-preview cache",
    ("SmsService.qml", "open-file", "files[j].thumb"): "a picture's path in the plugin's sandboxed-preview cache",
    # contacts and the app's store pages
    ("ContactsService.qml", "contact-open", "kind"): "mail, map or web",
    ("SetupChecks.qml", "qrencode", "modelData.url"): "an app's store page (Model.APP_LINKS)",
    ("SetupChecks.qml", "", "parent.modelData.url"): "an app's store page (Model.APP_LINKS)",
    # the on-screen display
    ("Service.qml", "omarchy-osd", "Model.deviceGlyph(device)"): "a glyph, the device's icon or an alert",
    ("Service.qml", "omarchy-osd", "line"): "Model.osdLine: the caller's literal, or the line it wrote without a device-sent value (OsdLines); never the toast's text",
}


# ---- reading QML ------------------------------------------------------------

def read(path):
    with open(path) as f:
        return f.read()


def strip_comments(text):
    """The text without comments; strings kept."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            out.append(" ")
        elif c in "\"'`":
            j = i + 1
            while j < n and text[j] != c:
                j += 2 if text[j] == "\\" else 1
            out.append(text[i:j + 1]); i = j + 1
        else:
            out.append(c); i += 1
    return "".join(out)


OPEN, CLOSE = "([{", ")]}"


def scan(text, start=0):
    """Yield (index, char, depth) for every character outside a string, where
    depth is the nesting of ([{ before the character."""
    depth, i, n = 0, start, len(text)
    while i < n:
        c = text[i]
        if c in "\"'`":
            j = i + 1
            while j < n and text[j] != c:
                j += 2 if text[j] == "\\" else 1
            i = j + 1
            continue
        if c in CLOSE:
            depth -= 1
        yield i, c, depth
        if c in OPEN:
            depth += 1
        i += 1


def close_of(text, open_at):
    """The index of the bracket closing the one at open_at."""
    for i, c, depth in scan(text, open_at):
        if depth == 0 and c in CLOSE and i > open_at:
            return i
    return len(text)


def split_top(text, sep=","):
    """Split at separators outside every bracket and string."""
    parts, last = [], 0
    for i, c, depth in scan(text):
        if depth == 0 and text.startswith(sep, i):
            parts.append(text[last:i]); last = i + len(sep)
    parts.append(text[last:])
    return [p.strip() for p in parts]


CONTINUES = re.compile(r"(?:[?:,+\-*/&|=(\[{.])\s*$")


def expression_at(text, start):
    """The expression beginning at start: up to a `;`, a `,` or a closing
    bracket outside brackets, or a line end the next line does not continue."""
    for i, c, depth in scan(text, start):
        if depth < 0:
            return text[start:i]
        if depth == 0 and c in ";,":
            return text[start:i]
        if depth == 0 and c == "\n":
            rest = text[i + 1:].lstrip()
            if not CONTINUES.search(text[start:i]) and not re.match(r"[?:.]|&&|\|\||\+", rest):
                return text[start:i]
    return text[start:]


def line_of(text, index):
    return text.count("\n", 0, index) + 1


def is_literal(element):
    return bool(re.fullmatch(r"\"(?:[^\"\\]|\\.)*\"|'(?:[^'\\]|\\.)*'|-?\d+(?:\.\d+)?", element))


def literal_text(element):
    return element[1:-1] if element[:1] in "\"'" else element


def top_level(text, ch):
    """Index of the first `ch` outside brackets and strings, or -1."""
    for i, c, depth in scan(text):
        if depth == 0 and c == ch:
            return i
    return -1


def ternary(text):
    """(condition, yes, no) of a top-level `c ? a : b`, else None."""
    q = top_level(text, "?")
    if q < 0:
        return None
    nest = 0
    for i, c, depth in scan(text, q + 1):
        if depth != 0:
            continue
        if c == "?":
            nest += 1
        elif c == ":":
            if nest == 0:
                return text[:q], text[q + 1:i], text[i + 1:]
            nest -= 1
    return None


def assignments(text, name):
    """(index, kind, expression) for every expression assigned to `name`, pushed
    or concatenated onto it, or iterated into it in the file (the scope is the
    file: more than the real one, never fewer)."""
    found = []
    word = re.escape(name)
    # `X = e`, `X += e` (and the other compound forms), `property T X: e`
    for m in re.finditer(r"(?<![\w.])(?:(?:var|let|const)\s+)?%s\s*(?:\*\*|\?\?|\|\||&&|[-+*/%%&|^]|<<|>>>?)?=(?!=)\s*" % word, text):
        found.append((m.start(), "set", expression_at(text, m.end()).strip()))
    for m in re.finditer(r"\b(?:readonly\s+|required\s+)*property\s+[\w.<>]+\s+%s\s*:\s*" % word, text):
        found.append((m.start(), "set", expression_at(text, m.end()).strip()))
    for m in re.finditer(r"\bfor\s*\(\s*(?:var|let|const)?\s*%s\s+(?:in|of)\s+" % word, text):
        found.append((m.start(), "set", text[m.end():close_of(text, text.index("(", m.start()))].strip()))
    for m in re.finditer(r"(?<![\w.])%s\.push\(" % word, text):
        inner = text[m.end():close_of(text, m.end() - 1)]
        found.extend((m.start(), "push", e) for e in split_top(inner) if e)
    for m in re.finditer(r"(?<![\w.])%s\.concat\(" % word, text):
        inner = text[m.end():close_of(text, m.end() - 1)]
        found.append((m.start(), "set", inner.strip()))
    return found


def definitions(text, name):
    """Every expression assigned to `name`: (kind, expression)."""
    return [(kind, e) for _, kind, e in assignments(text, name)]


# Function parameters that carry argv built by the function's callers; the callers are
# sinks of their own (`launch(` and `run(` in sinks()), so the parameter is not an element.
PARAMETERS = {("ContactsService.qml", "launch", "args"), ("Service.qml", "run", "args"),
              ("Service.qml", "run", "verb"), ("Service.qml", "runOn", "verb")}


def elements(text, expr, path, seen=None, fn=""):
    """The elements of the argv an expression builds, as normalized strings."""
    seen = set() if seen is None else seen
    expr = expr.strip()
    while expr.startswith("(") and close_of(expr, 0) == len(expr) - 1:
        expr = expr[1:-1].strip()
    if not expr:
        return []
    t = ternary(expr)
    if t:
        return elements(text, t[1], path, seen, fn) + elements(text, t[2], path, seen, fn)
    for op in ("||", "&&"):
        if len(split_top(expr, op)) > 1:
            return [e for part in split_top(expr, op) for e in elements(text, part, path, seen, fn)]
    m = re.fullmatch(r"(.*)\.concat\((.*)\)", expr, flags=re.S)
    if m and close_of(expr, expr.rindex(".concat(") + 7) == len(expr) - 1:
        return elements(text, m.group(1), path, seen, fn) + elements(text, m.group(2), path, seen, fn)
    if expr.startswith("[") and close_of(expr, 0) == len(expr) - 1:
        out = []
        for e in split_top(expr[1:-1]):
            if e:
                out.extend(element(text, e, path, seen, fn))
        return out
    if re.fullmatch(r"[A-Za-z_]\w*", expr):
        if (os.path.basename(path), fn, expr) in PARAMETERS:
            return []
        if expr in seen:
            return []
        seen.add(expr)
        found = definitions(text, expr)
        if not found:
            return [expr]
        out = []
        for kind, e in found:
            out.extend(elements(text, e, path, seen, fn) if kind == "set" else element(text, e, path, seen, fn))
        return out
    return [normal(expr)]


def element(text, e, path, seen, fn=""):
    """One element of an array: a literal, or through a ternary its branches."""
    e = e.strip()
    t = ternary(e)
    if t:
        return element(text, t[1], path, seen, fn) + element(text, t[2], path, seen, fn)
    if is_literal(e):
        return [e]
    if (os.path.basename(path), fn, e) in PARAMETERS:
        return []
    if e.startswith("[") and close_of(e, 0) == len(e) - 1:
        return elements(text, e, path, seen, fn)
    return [normal(e)]


def normal(expr):
    return re.sub(r"\s+", " ", expr).strip()


def function_bodies(text):
    """(start, end) of every function that is not inside another: the scope a
    variable of an argv is looked up in (the file, outside any function)."""
    bodies = []
    for m in re.finditer(r"\bfunction\b([^{;]*)\{", text):
        name = re.match(r"\s*(\w+)", m.group(1))
        bodies.append((m.end(), close_of(text, m.end() - 1), name.group(1) if name else ""))
    return [(a, b, n) for a, b, n in bodies if not any(c < a and b <= d for c, d, _ in bodies)]


def sinks(path):
    """(line, argv elements) for every process the file starts."""
    text = strip_comments(read(path))
    found = []

    ranges = function_bodies(text)

    def add(index, expr):
        a, b, fn = next(((a, b, n) for a, b, n in ranges if a <= index < b), (0, len(text), ""))
        found.append((line_of(text, index), elements(text[a:b], expr, path, fn=fn)))

    for m in re.finditer(r"(?<![\w.])command\s*:\s*|\.command\s*=(?!=)\s*", text):
        add(m.start(), expression_at(text, m.end()))
    for m in re.finditer(r"\bexecDetached\s*\(|\.exec\s*\(", text):
        inner = text[m.end():close_of(text, m.end() - 1)]
        first = split_top(inner)[0]
        if first.startswith("{"):
            c = re.search(r"\bcommand\s*:\s*", first)
            if c:
                first = expression_at(first, c.end())
        add(m.start(), first)
    for m in re.finditer(r"\bopenUrlExternally\(", text):
        add(m.start(), "[" + text[m.end():close_of(text, m.end() - 1)] + "]")
    # the helpers that pass an argv on
    for m in re.finditer(r"(?<![\w.])launch\(", text):
        if text[:m.start()].rstrip().endswith("function"):
            continue
        add(m.start(), split_top(text[m.end():close_of(text, m.end() - 1)])[0])
    for m in re.finditer(r"(?<![\w.])runOn\(", text):
        if text[:m.start()].rstrip().endswith("function"):
            continue
        args = split_top(text[m.end():close_of(text, m.end() - 1)])
        if len(args) >= 2:
            add(m.start(), "[%s]" % args[1])
    for m in re.finditer(r"(?<![\w])(?:\w+\.)?run\(", text):
        if text[:m.start()].rstrip().endswith("function"):
            continue
        args = split_top(text[m.end():close_of(text, m.end() - 1)])
        if len(args) >= 2 and (args[0][:1] in "\"'" or args[1].startswith("[")):
            add(m.start(), "[%s].concat(%s)" % (args[0], args[1]))
    return found


def violations(path, allowed=None):
    allowed = ARGV_ALLOWED if allowed is None else allowed
    name = os.path.basename(path)
    out = []
    for line, els in sinks(path):
        verb = next((literal_text(e) for e in els if is_literal(e) and not e.startswith("-")), "")
        for e in els:
            if is_literal(e):
                continue
            if (name, verb, e) in allowed or (name, "*", e) in allowed:
                continue
            out.append("%s:%d: `%s` is on a command line (verb \"%s\") and is not in ARGV_ALLOWED" % (name, line, e, verb))
    return out


def qml_files():
    return sorted(glob.glob(os.path.join(ROOT, "*.qml")))


# ---- C1: an allowed bare name holds what it is given ---------------------------
# ARGV_ALLOWED matches the text of an expression, so `id` is allowed wherever a
# local variable is called `id`. Every value an allowed bare name is given in
# its file (`var X =`, `X =`, `for (X of`, `X.push(`) is therefore read too: a
# literal, another allowed name, a function parameter (its call sites are
# read), or an expression listed here with the reason it is not private text.
# (file, name, expression) -> why.
ASSIGNED_ALLOWED = {
    ("Service.qml", "id", "String(c.device)"): "a call's device: its id (KDE Connect's)",
    ("Service.qml", "id", "String(device.id)"): "a device's id (KDE Connect's)",
    ("Service.qml", "id", "String(d.id)"): "a device's id (KDE Connect's)",
    ("Service.qml", "id", "key.split(\":\")[1]"): "the device id in a pairing action's key (accept:<id>, reject:<id>)",
    ("Service.qml", "id", "iconsProc.device"): "the device an app-icon read was started for: its id",
    ("Service.qml", "id", "String(devs[j].id)"): "a device's id (KDE Connect's)",
    ("Service.qml", "id", "calls"): "the keys of `calls` (devices that show calls), which are device ids (`out[d.id]`)",
    ("Service.qml", "id", "root.calls"): "the keys of `calls` (devices that show calls), which are device ids",
    ("Service.qml", "id", "m"): "the keys of `callMuted`, a copy of device ids marked muted",
    ("Service.qml", "bridge", '{ var url = Qt.resolvedUrl("bin/kdeconnect-bridge").toString() return url.indexOf("file://") === 0 ? decodeURIComponent(url.substring(7)) : url }'): "the plugin's own bridge script: its folder's path, from the plugin's URL",
    ("Service.qml", "line", "Model.osdLine(text, osd, failed)"): "Model.osdLine: the caller's literal, or the line it wrote without a device-sent value (OsdLines); never the toast's text",
    ("Service.qml", "path", "Model.artPath(u, artDir)"): "Model.artPath: a path under the plugin's art cache, or empty (tests/model.test.js)",
    ("Service.qml", "path", "String(text || \"\").trim()"): "the path the bridge's safe-art wrote in the plugin's art cache",
    ("Service.qml", "prompt", "Model.aiPrompt(problems, pluginFolder, names)"): "the Fix with AI prompt: Model.aiPrompt quotes and caps what a device sent and names a device by its kind (tests/model.test.js)",
    ("Service.qml", "sound", "Model.screenSound(rememberedSound(id, Model.SCREEN_SOUND))"): "here, phone or both (Model.screenSound)",
    ("Service.qml", "sound", "Model.soundPlace(sound)"): "here, phone or both (Model.soundPlace)",
    # what callers give a function's parameter that is an allowed name (parameters_given)
    ("Service.qml", "id", "callsToKeep"): "the ids of the devices whose call to keep on the phone: String(ordered[i].id)",
    ("ContactsView.qml", "kind", "kind"): "openDetail's own `kind`: its callers pass mail, map or web",
    ("ContactsView.qml", "kind", "open"): "the first of the literals mail, map and web that a row's actions name",
    ("Panel.qml", "what", "what"): "fixRequested's `what`: a fix name that the checks of this computer carry (the bridge's doctor), a literal there",
    ("Service.qml", "sound", "app.sound"): "launchScreen passes it through Model.soundPlace before it is used: here, phone or both",
    ("Panel.qml", "pkg", "app.package"): "an Android package name from the device's app list",
    ("Panel.qml", "sound", "key"): "setWindowSound accepts only a member of Model.SOUND_PLACES: here, phone or both",
    ("Panel.qml", "action", "action"): "the name of a button the app gave the notification (Reply, Archive), not message text",
    ("Panel.qml", "action", "how.action"): "Model.readClearing gives only a button titled Mark as read (tests/model.test.js), not message text",
    ("Panel.qml", "action", "String(noteAction.modelData)"): "the name of a button the app gave the notification (Reply, Archive), not message text",
    ("Panel.qml", "path", "tile.photo.path"): "a gallery photo's path in the plugin's cache",
}


def bare(expr):
    return bool(re.fullmatch(r"[A-Za-z_]\w*", expr))


def value_parts(expr):
    """The expressions a value can be: through parentheses, ternaries, || && ??."""
    expr = expr.strip()
    while expr.startswith("(") and close_of(expr, 0) == len(expr) - 1:
        expr = expr[1:-1].strip()
    t = ternary(expr)
    if t:
        return value_parts(t[1]) + value_parts(t[2])
    for op in ("||", "&&", "??"):
        pieces = split_top(expr, op)
        if len(pieces) > 1:
            return [p for piece in pieces for p in value_parts(piece)]
    return [normal(expr)]


def functions(text):
    """(start, end, name, parameters, keyword index) of every function, nested ones too."""
    out = []
    for m in re.finditer(r"\bfunction\b\s*(\w*)\s*\(", text):
        close = close_of(text, m.end() - 1)
        params = [re.split(r"[\s:=]", p, maxsplit=1)[0] for p in split_top(text[m.end():close]) if p]
        body = text.find("{", close)
        out.append((body + 1, close_of(text, body), m.group(1), params, m.start()))
    return out


def call_sites(name, files):
    """(file, line, arguments) of every call of a function by its name."""
    out = []
    for path in files:
        text = strip_comments(read(path))
        for m in re.finditer(r"(?<![\w])(?:[\w.]+\.)?%s\(" % re.escape(name), text):
            if text[:m.start()].rstrip().endswith("function"):
                continue
            out.append((os.path.basename(path), line_of(text, m.start()),
                        split_top(text[m.end():close_of(text, m.end() - 1)])))
    return out


def laundered(path, allowed=None, reviewed=None, files=None, used=None):
    """Values an allowed bare name is given that nobody has read."""
    allowed = ARGV_ALLOWED if allowed is None else allowed
    reviewed = ASSIGNED_ALLOWED if reviewed is None else reviewed
    files = qml_files() if files is None else files
    name = os.path.basename(path)
    text = strip_comments(read(path))
    names = {e for (f, _, e) in allowed if f == name and bare(e)}
    funcs = functions(text)
    out = []

    def judge(var, where, part, line):
        if (name, var, part) in reviewed:
            if used is not None:
                used.add((name, var, part))
            return
        if is_literal(part) or part in names:
            return
        inner = [f for f in funcs if f[0] <= where < f[1]]
        fn = min(inner, key=lambda f: f[1] - f[0]) if inner else None
        if fn and bare(part) and part in fn[3]:
            if not fn[2]:
                out.append("%s:%d: `%s` is given the parameter `%s` of a function with no name" % (name, line, var, part))
                return
            at = fn[3].index(part)
            for cfile, cline, args in call_sites(fn[2], files):
                if at >= len(args):
                    continue
                for arg in value_parts(args[at]):
                    if (cfile, part, arg) in reviewed and used is not None:
                        used.add((cfile, part, arg))
                    if not (is_literal(arg) or (cfile, part, arg) in reviewed):
                        out.append("%s:%d: `%s` is given `%s` by %s(), which `%s` receives, and is not in ASSIGNED_ALLOWED"
                                   % (cfile, cline, var, arg, fn[2], part))
            return
        out.append("%s:%d: the allowed name `%s` is given `%s` and it is not in ASSIGNED_ALLOWED" % (name, line, var, part))

    for var in sorted(names):
        for index, _, expr in assignments(text, var):
            for part in value_parts(expr):
                judge(var, index, part, line_of(text, index))
    out.extend(parameters_given(path, allowed, reviewed, files, used))
    return out


def allowed_in(allowed, file):
    """Every expression allowed on some command line of a file, whatever the verb."""
    return {e for (f, _, e) in allowed if f == file}


def parameters_given(path, allowed, reviewed, files, used=None):
    """A parameter that is an allowed bare name and reaches a command line is
    trusted at its use, so what every caller passes it is read: a literal, an
    expression allowed on a command line in the caller's file, or an expression
    in ASSIGNED_ALLOWED under (caller's file, parameter, expression)."""
    name = os.path.basename(path)
    text = strip_comments(read(path))
    names = {e for (f, _, e) in allowed if f == name and bare(e)}
    argv_lines = [(line, set(els)) for line, els in sinks(path)]
    out = []
    for start, end, fname, params, at_keyword in functions(text):
        first, last = line_of(text, start), line_of(text, end)
        for param in params:
            if param not in names or not any(first <= line <= last and param in els for line, els in argv_lines):
                continue
            if not fname:
                source = re.search(r"([\w.]+)\.(?:forEach|map|filter|some|every)\(\s*$", text[:at_keyword])
                if source and (name, param, source.group(1)) in reviewed:
                    if used is not None:
                        used.add((name, param, source.group(1)))
                elif source:
                    out.append("%s:%d: `%s` is given the items of `%s` and it is not in ASSIGNED_ALLOWED" % (name, first, param, source.group(1)))
                else:
                    out.append("%s:%d: the allowed name `%s` is a parameter of a function with no name and reaches a command line" % (name, first, param))
                continue
            for cfile, cline, args in call_sites(fname, files):
                at = params.index(param)
                if at >= len(args):
                    continue
                for arg in value_parts(args[at]):
                    if (cfile, param, arg) in reviewed:
                        if used is not None:
                            used.add((cfile, param, arg))
                        continue
                    if is_literal(arg) or arg in allowed_in(allowed, cfile):
                        continue
                    out.append("%s:%d: %s() is given `%s` for `%s`, which reaches a command line, and it is not in ASSIGNED_ALLOWED"
                               % (cfile, cline, fname, arg, param))
    return out


class PrivateTextOnArgv(unittest.TestCase):
    def test_every_argv_element_is_a_literal_or_reviewed(self):
        found = [v for f in qml_files() for v in violations(f)]
        self.assertEqual(found, [], "\n" + "\n".join(found))

    def test_every_allowed_expression_is_still_used(self):
        used = set()
        for f in qml_files():
            name = os.path.basename(f)
            for _, els in sinks(f):
                verb = next((literal_text(e) for e in els if is_literal(e) and not e.startswith("-")), "")
                used.update((name, verb, e) for e in els if not is_literal(e))
                used.update((name, "*", e) for e in els if not is_literal(e))
        stale = sorted(k for k in ARGV_ALLOWED if k not in used)
        self.assertEqual(stale, [], "taken out of the code, take out of ARGV_ALLOWED")

    def test_every_allowed_expression_says_why(self):
        for key, why in list(ARGV_ALLOWED.items()) + list(ASSIGNED_ALLOWED.items()):
            self.assertGreater(len(why.split()), 2, key)

    def test_an_allowed_name_is_given_only_what_was_read(self):
        found = [v for f in qml_files() for v in laundered(f)]
        self.assertEqual(found, [], "\n" + "\n".join(found))

    def test_every_reviewed_assignment_is_still_used(self):
        used = set()
        for f in qml_files():
            laundered(f, used=used)
        stale = sorted(k for k in ASSIGNED_ALLOWED if k not in used)
        self.assertEqual(stale, [], "taken out of the code, take out of ASSIGNED_ALLOWED")

    def test_an_allowed_name_that_is_given_text_fails(self):
        demo = (
            'Item {\n'
            '  function a(n) { var id = n.title; Quickshell.execDetached([bridge, "ring", id]) }\n'
            '  function b(n) { for (var deviceId of n.names) run("x", [deviceId], "k") }\n'
            '  function c(id, other) { var path = other; proc.command = ["tool", path] }\n'
            '  function d(path) { var kind = path; proc.command = ["tool", kind] }\n'
            '  function e(n) { Qt.callLater(function(id) { proc.command = ["tool", id] }) }\n'
            '  function f(n) { var id = ok ? "a" : String(n.id); proc.command = ["tool", id] }\n'
            '  function g(x) { var id = deviceId; var deviceId = "lit"; proc.command = ["tool", id] }\n'
            '  function h(x) { var id = x; proc.command = [bridge, "tool", id]; h(x.title); h("lit") }\n'
            '}\n')
        with tempfile.NamedTemporaryFile("w", suffix=".qml", delete=False) as f:
            f.write(demo)
        try:
            n = os.path.basename(f.name)
            allowed = {(n, "*", "id"): "a device's id", (n, "*", "deviceId"): "a device's id",
                       (n, "*", "path"): "a path in the cache", (n, "*", "kind"): "mail, map or web"}
            found = " ".join(laundered(f.name, allowed=allowed, reviewed={}, files=[f.name]))
            for text in ("`n.title`", "`n.names`", "`String(n.id)`", "`x.title`"):
                self.assertIn(text, found, text)
            self.assertNotIn('"lit"', found)
            self.assertNotIn('"a"', found)
            # `path` is given the parameter `other`, which nobody passes a value to
            self.assertNotIn("`other`", found)
            # a reviewed expression passes
            ok = laundered(f.name, allowed=allowed, files=[f.name],
                           reviewed={(n, "id", "n.title"): "a title that is a device id", (n, "deviceId", "n.names"): "device ids",
                                     (n, "id", "String(n.id)"): "a device id", (n, "x", "x.title"): "a device id"})
            self.assertNotIn("`n.title`", " ".join(ok))
            self.assertNotIn("`n.names`", " ".join(ok))
        finally:
            os.remove(f.name)

    def test_a_planted_laundering_in_the_real_files_fails(self):
        with tempfile.TemporaryDirectory() as d:
            for name in qml_files():
                shutil.copy(name, os.path.join(d, os.path.basename(name)))
            service = os.path.join(d, "Service.qml")
            files = [os.path.join(d, os.path.basename(n)) for n in qml_files()]
            self.assertEqual(laundered(service, files=files), [])
            with open(service, "a") as f:
                f.write('\nItem {\n  function demo(n) { var id = n.title; Quickshell.execDetached([bridge, "ring", id]) }\n}\n')
            self.assertIn("`n.title`", " ".join(laundered(service, files=files)))

    def test_a_parameter_that_is_an_allowed_name_is_given_only_what_was_read(self):
        demo = (
            'Item {\n'
            '  function ring(id) { Quickshell.execDetached([bridge, "ring", id]) }\n'
            '  function other(x, id) { Quickshell.execDetached([bridge, "ring", x]) }\n'
            '  function a(n) { ring(n.title) }\n'
            '  function b() { ring("lit") }\n'
            '  function c() { ring(deviceId) }\n'
            '  function d(n) { phone.ring(n.ok ? n.name : "x") }\n'
            '  function e() { names.forEach(function(id) { Quickshell.execDetached([bridge, "ring", id]) }) }\n'
            '  function f() { texts.map(function(id) { Quickshell.execDetached([bridge, "ring", id]) }) }\n'
            '  function g() { setTimeout(function(id) { Quickshell.execDetached([bridge, "ring", id]) }) }\n'
            '  function h(n) { other(n.body, "lit") }\n'
            '}\n')
        with tempfile.NamedTemporaryFile("w", suffix=".qml", delete=False) as f:
            f.write(demo)
        try:
            n = os.path.basename(f.name)
            allowed = {(n, "*", "id"): "a device's id", (n, "*", "deviceId"): "a device's id", (n, "*", "bridge"): "the bridge"}
            found = " ".join(parameters_given(f.name, allowed, {}, [f.name]))
            for text in ("`n.title`", "`n.name`", "items of `names`", "items of `texts`", "function with no name"):
                self.assertIn(text, found, text)
            self.assertNotIn('"lit"', found)
            self.assertNotIn("`deviceId`", found)
            self.assertNotIn("`n.body`", found)
            reviewed = {(n, "id", "n.title"): "a title that is a device id", (n, "id", "n.name"): "a name that is a device id",
                        (n, "id", "names"): "device ids"}
            ok = " ".join(parameters_given(f.name, allowed, reviewed, [f.name]))
            for text in ("`n.title`", "`n.name`", "items of `names`"):
                self.assertNotIn(text, ok, text)
            self.assertIn("items of `texts`", ok)
        finally:
            os.remove(f.name)

    def test_a_planted_call_of_an_allowed_parameter_in_the_real_files_fails(self):
        with tempfile.TemporaryDirectory() as d:
            for name in qml_files():
                shutil.copy(name, os.path.join(d, os.path.basename(name)))
            files = [os.path.join(d, os.path.basename(n)) for n in qml_files()]
            service = os.path.join(d, "Service.qml")
            self.assertEqual(parameters_given(service, ARGV_ALLOWED, ASSIGNED_ALLOWED, files), [])
            with open(os.path.join(d, "Panel.qml"), "a") as f:
                f.write('\nItem {\n  function demo(n) { phone.forgetApp(String(device.id), n.title) }\n}\n')
            found = " ".join(parameters_given(service, ARGV_ALLOWED, ASSIGNED_ALLOWED, files))
            self.assertIn("forgetApp() is given `n.title` for `pkg`", found)

    def test_a_planted_exec_array_in_the_real_files_fails(self):
        with tempfile.TemporaryDirectory() as d:
            shutil.copy(os.path.join(ROOT, "Service.qml"), d)
            service = os.path.join(d, "Service.qml")
            self.assertEqual(violations(service), [])
            with open(service, "a") as f:
                f.write('\nItem {\n  function demo(n) { someProc.exec(["x", n.title]) }\n'
                        '  function demo2(n) { someProc.exec({ command: ["x", n.body] }) }\n}\n')
            found = " ".join(violations(service))
            self.assertIn("`n.title`", found)
            self.assertIn("`n.body`", found)

    def test_a_planted_sink_spelling_compound_assignment_and_property_fail(self):
        # Each spelling that once escaped the scan, planted in the real files.
        plants = {
            "a space before the call's parenthesis": (
                'Item {\n  function a(n) { Quickshell.execDetached ([bridge, "ring", n.title]) }\n}\n', "`n.title`"),
            "a space before an exec's parenthesis": (
                'Item {\n  function a(n) { someProc.exec ([ "x", n.title ]) }\n}\n', "`n.title`"),
        }
        with tempfile.TemporaryDirectory() as d:
            shutil.copy(os.path.join(ROOT, "Service.qml"), d)
            service = os.path.join(d, "Service.qml")
            files = [os.path.join(d, "Service.qml")]
            self.assertEqual(violations(service), [])
            self.assertEqual(laundered(service, files=files), [])
            original = open(service).read()
            for name, (text, expect) in plants.items():
                with self.subTest(name):
                    with open(service, "w") as f:
                        f.write(original + "\n" + text)
                    self.assertIn(expect, " ".join(violations(service)))
            laundering = {
                "a compound assignment": 'Item {\n  function a(n) { var id = ""; id += n.title; Quickshell.execDetached([bridge, "ring", id]) }\n}\n',
                "a compound assignment to path": 'Item {\n  function a(n) { var path = ""; path += n.title; Quickshell.execDetached([bridge, "open-file", path]) }\n}\n',
                "a property declaration": 'Item {\n  property string path: n.title\n  function a() { Quickshell.execDetached([bridge, "open-file", path]) }\n}\n',
            }
            for name, text in laundering.items():
                with self.subTest(name):
                    with open(service, "w") as f:
                        f.write(original + "\n" + text)
                    self.assertIn("n.title", " ".join(laundered(service, files=files)))

    def test_the_sinks_are_found(self):
        total = sum(len(sinks(f)) for f in qml_files())
        self.assertGreater(total, 60, "the scan reads too few places that start a process")

    def test_the_check_finds_them(self):
        demo = (
            'Item {\n'
            '  function a(m) { run("share-text", [device, m], "x") }\n'
            '  function b(t) { Quickshell.execDetached(["notify-send", t.title, t.body]) }\n'
            '  Process { command: ["tool", label] }\n'
            '  function c(note) { var cmd = [bridge, "fix"]; cmd.push("--note", note); proc.command = cmd }\n'
            '  function d(q) { launch(["contacts-app"].concat(q !== "" ? ["--find", q] : []), q) }\n'
            '  function e(p) { actionComponent.createObject(root, { key: "k", command: [bridge, "open-file", String(p)] }) }\n'
            '  function f(u) { Qt.openUrlExternally(u) }\n'
            '  function g(s) { Quickshell.execDetached({ command: ["tool", s] }) }\n'
            '  function h(s) { var cmd = flag ? [bridge, "x"] : [bridge, "y", s]; proc.command = cmd }\n'
            '  function i(v) { run(v, [], "k") }\n'
            '  property var ok: ["fixed", "literal", 3]\n'
            '  Process { command: ["wl-copy"] }\n'
            '}\n')
        with tempfile.NamedTemporaryFile("w", suffix=".qml", delete=False) as f:
            f.write(demo)
        try:
            found = " ".join(violations(f.name, allowed={}))
            for text in ("`device`", "`m`", "`t.title`", "`t.body`", "`label`", "`note`", "`q`",
                         "`String(p)`", "`u`", "`s`", "`bridge`", "`v`"):
                self.assertIn(text, found, text)
            self.assertNotIn("wl-copy", found)
            # an allowed expression passes, and only for its own verb
            ok = violations(f.name, allowed={(os.path.basename(f.name), "tool", "label"): "a fixed title"})
            self.assertNotIn("`label`", " ".join(ok))
            self.assertIn("`s`", " ".join(ok))
            other = violations(f.name, allowed={(os.path.basename(f.name), "other", "label"): "a fixed title"})
            self.assertIn("`label`", " ".join(other))
        finally:
            os.remove(f.name)

    def test_a_new_expression_in_the_real_files_fails(self):
        # The two cases that escaped the five-verb check: a new verb carrying
        # text, and a process that is not the bridge.
        with tempfile.TemporaryDirectory() as d:
            for name in ("Service.qml", "SmsService.qml"):
                shutil.copy(os.path.join(ROOT, name), os.path.join(d, name))
            self.assertEqual(violations(os.path.join(d, "Service.qml")), [])
            with open(os.path.join(d, "Service.qml"), "a") as f:
                f.write('\nItem {\n  function a(m) { run("share-text", [device, m], "x") }\n'
                        '  function b(t) { Quickshell.execDetached(["notify-send", t.title, t.body]) }\n}\n')
            found = " ".join(violations(os.path.join(d, "Service.qml")))
            for text in ("`device`", "`m`", "`t.title`", "`t.body`"):
                self.assertIn(text, found, text)


# ---- C1, the on-screen display ------------------------------------------------
# `omarchy-osd -m` takes its line on the command line. A toast's text can carry
# what a device sent (its name, a file's, an app's), so a `report(text, failed)`
# whose text is not a literal passes the line the display may show as a third
# argument, or is reviewed here. The bridge's `say(message)` does the same with
# `osd=`.
REPORT_ALLOWED = {
    ("Panel.qml", "text"): "a view's own toast (Copied, Asking the device for its contacts), shown while a panel is open, when the display is not used",
}


def report_calls(path):
    text = strip_comments(read(path))
    out = []
    for m in re.finditer(r"(?<![\w])(?:\w+\.)?report\(", text):
        if text[:m.start()].rstrip().endswith("function"):
            continue
        args = split_top(text[m.end():close_of(text, m.end() - 1)])
        out.append((line_of(text, m.start()), args))
    return out


def report_violations(path, allowed=None):
    allowed = REPORT_ALLOWED if allowed is None else allowed
    name = os.path.basename(path)
    out = []
    for line, args in report_calls(path):
        if len(args) >= 3 or all(is_literal(a) for a in split_top(args[0], "+")):
            continue
        if (name, args[0]) in allowed:
            continue
        out.append("%s:%d: report(%s) can carry a device-sent value to the on-screen display: pass its line as a third argument" % (name, line, args[0]))
    return out


def say_violations(path):
    import ast
    tree = ast.parse(read(path))
    out = []
    for node in ast.walk(tree):
        if (isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "say" and node.args
                and not (isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str))
                and not any(k.arg == "osd" for k in node.keywords)):
            out.append("kdeconnect-bridge:%d: say() of text that is not a literal needs osd=" % node.lineno)
    return out


class OsdLines(unittest.TestCase):
    def test_a_toast_with_a_value_passes_its_osd_line(self):
        found = [v for f in qml_files() for v in report_violations(f)]
        self.assertEqual(found, [], "\n" + "\n".join(found))

    def test_every_reviewed_toast_is_still_used(self):
        used = {(os.path.basename(f), a[0]) for f in qml_files() for _, a in report_calls(f)}
        self.assertEqual(sorted(k for k in REPORT_ALLOWED if k not in used), [])

    def test_the_bridge_says_what_the_display_may_show(self):
        self.assertEqual(say_violations(os.path.join(ROOT, "bin", "kdeconnect-bridge")), [])

    def test_the_check_finds_them(self):
        with tempfile.NamedTemporaryFile("w", suffix=".qml", delete=False) as f:
            f.write('Item {\n  function a(d) { report(Model.deviceLabel(d) + " is open", false) }\n'
                    '  function b(d) { report(Model.deviceLabel(d) + " is open", false, "It is open") }\n'
                    '  function c() { report("A " + "literal", false) }\n}\n')
        try:
            found = report_violations(f.name, allowed={})
            self.assertEqual(len(found), 1)
            self.assertIn("deviceLabel(d)", found[0])
        finally:
            os.remove(f.name)


# ---- A fix's toast is the plugin's own line (#754) ---------------------------
# The panel toasts what the bridge writes on stdout or stderr. A child process
# that inherits either writes its own words into the toast (systemctl's "Failed
# to connect to user scope bus…"), so every child the bridge starts has both
# captured or redirected. A fix step's failure says the plugin's line; what the
# tool said goes in say()'s `detail`, kept for Fix with AI.

# The bridge's functions a fix step runs (`fix`, `device-fix`).
FIX_FUNCTIONS = ("fix", "run_root", "start_daemon", "device_fix", "reconnect", "wake", "reach", "unreach",
                 "bluetooth_fix", "wireless_fix")

# A say() in a fix whose line is not a literal: (function, its first argument)
# with the reason it is still the plugin's own line.
FIX_SAY_ALLOWED = {
    ("run_root", "plan['error']"): "root_plan's own words",
    ("run_root", "failed"): "a literal per fix, chosen just above",
    ("run_root", "installed"): "a literal per fix, chosen just above",
    ("wireless_fix", "message"): "only WIRELESS_USB or WIRELESS_ALLOW, the bridge's own lines (checked just above)",
}


def inherited_output(path):
    import ast
    text = read(path)
    out = []
    for node in ast.walk(ast.parse(text)):
        if not (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
                and isinstance(node.func.value, ast.Name) and node.func.value.id == "subprocess"
                and node.func.attr in ("run", "Popen", "call", "check_call", "check_output")):
            continue
        kw = {k.arg for k in node.keywords}
        if "capture_output" in kw or {"stdout", "stderr"} <= kw or (node.func.attr == "check_output" and "stderr" in kw):
            continue
        out.append("%s:%d: subprocess.%s lets the child write into the toast; capture or redirect stdout and stderr"
                   % (os.path.basename(path), node.lineno, node.func.attr))
    return out


def fix_say_violations(path, allowed=FIX_SAY_ALLOWED):
    import ast
    text = read(path)
    out = []
    for fn in ast.walk(ast.parse(text)):
        if not (isinstance(fn, ast.FunctionDef) and fn.name in FIX_FUNCTIONS):
            continue
        for node in ast.walk(fn):
            if not (isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id == "say" and node.args):
                continue
            line = node.args[0]
            # A literal, a literal formatted, or one of the bridge's constants.
            if (isinstance(line, ast.Constant) or (isinstance(line, ast.BinOp) and isinstance(line.left, ast.Constant))
                    or (isinstance(line, ast.Name) and line.id.isupper())):
                continue
            if (fn.name, ast.unparse(line)) in allowed:
                continue
            out.append("%s:%d: %s says %s; say the plugin's line and pass that as detail="
                       % (os.path.basename(path), node.lineno, fn.name, ast.unparse(line)))
    return out


class FixLines(unittest.TestCase):
    BRIDGE = os.path.join(ROOT, "bin", "kdeconnect-bridge")

    def test_no_child_writes_into_the_toast(self):
        self.assertEqual(inherited_output(self.BRIDGE), [])

    def test_a_fix_says_its_own_line(self):
        self.assertEqual(fix_say_violations(self.BRIDGE), [])

    def test_every_reviewed_line_is_still_used(self):
        import ast
        used = {(fn.name, ast.unparse(n.args[0]))
                for fn in ast.walk(ast.parse(read(self.BRIDGE))) if isinstance(fn, ast.FunctionDef)
                for n in ast.walk(fn) if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id == "say" and n.args}
        self.assertEqual(sorted(k for k in FIX_SAY_ALLOWED if k not in used), [])

    def test_the_checks_find_them(self):
        with tempfile.NamedTemporaryFile("w", suffix=".py", delete=False) as f:
            f.write("import subprocess\n"
                    "def fix(what):\n"
                    "    subprocess.run(['systemctl', '--user', 'restart', 'x'], timeout=30)\n"
                    "    subprocess.run(['true'], capture_output=True)\n"
                    "    try:\n"
                    "        pass\n"
                    "    except OSError as error:\n"
                    "        return say(str(error), 2, osd='')\n"
                    "    return say('Restarted')\n")
        try:
            self.assertEqual(len(inherited_output(f.name)), 1)
            found = fix_say_violations(f.name, allowed={})
            self.assertEqual(len(found), 1)
            self.assertIn("str(error)", found[0])
        finally:
            os.remove(f.name)


# ---- C2 ---------------------------------------------------------------------

# Types that read the clipboard by themselves. The Omarchy ones are also found
# by reading its Ui folder when it exists, so a new wrapper is caught on this
# computer; CI has no Omarchy, so the known ones are named here.
TEXT_INPUT_BASES = ("TextInput", "TextField", "TextArea")
KNOWN_WRAPPERS = ("FilterInput", "NumberField", "MultiSelect", "SearchableDropdown", "TextField")


def omarchy_text_types(folder=OMARCHY_UI, bases=TEXT_INPUT_BASES):
    """Types of Omarchy's Ui folder that contain one of bases (a text input),
    or another such type, in code (not in a comment)."""
    if not os.path.isdir(folder):
        return set()
    bodies = {os.path.basename(p)[:-4]: strip_comments(read(p))
              for p in glob.glob(os.path.join(folder, "*.qml"))}
    bad = set(bases)
    changed = True
    while changed:
        changed = False
        for name, text in bodies.items():
            if name not in bad and any(re.search(r"\b%s\s*\{" % b, text) for b in bad):
                bad.add(name); changed = True
    return {n for n in bodies if n in bad}


def forbidden_types():
    return set(TEXT_INPUT_BASES) | set(KNOWN_WRAPPERS) | omarchy_text_types()


def text_input_uses(path, types=None):
    types = forbidden_types() if types is None else types
    text = strip_comments(read(path))
    return ["%s:%d: %s reads the clipboard by itself; use PanelField" % (
        os.path.basename(path), line_of(text, m.start()), m.group(1))
        for m in re.finditer(r"(?<![\w.])(%s)\s*\{" % "|".join(sorted(types)), text)]


def clipboard_reads(path):
    text = strip_comments(read(path))
    return [line_of(text, m.start()) for m in re.finditer(r"\bclipboardText\b", text)]


NO_PASTE_TOOLS = re.compile(r"\b(?:wl-paste|cliphist)\b")


def copy_tools(path):
    text = strip_comments(read(path))
    return [line_of(text, m.start()) for m in re.finditer(r"\bwl-copy\b", text)]


def paste_tools(path):
    text = strip_comments(read(path))
    if not path.endswith(".qml") and not path.endswith(".js"):
        text = re.sub(r"(?m)^\s*#.*$", "", text)
    return [line_of(text, m.start()) for m in NO_PASTE_TOOLS.finditer(text)]


def code_copies_not_sensitive(path):
    """Lines of a function that reads a sign-in code (`noteCode`,
    `notificationCode`) and copies through any Clipboard call but copySecret."""
    text = strip_comments(read(path))
    found = []
    for m in re.finditer(r"\bfunction\s+\w+\s*\([^)]*\)\s*\{", text):
        depth, i = 1, m.end()
        while depth and i < len(text):
            depth += {"{": 1, "}": -1}.get(text[i], 0)
            i += 1
        body = text[m.end():i]
        if not re.search(r"\b(?:noteCode|notificationCode)\(", body):
            continue
        found += [line_of(text, m.end() + c.start()) for c in re.finditer(r"\bClipboard\.(?!copySecret\b)copy\w*\(", body)]
    return found


class ClipboardOnlyOnPaste(unittest.TestCase):
    def test_no_type_that_reads_the_clipboard_by_itself(self):
        found = [u for f in qml_files() for u in text_input_uses(f)]
        self.assertEqual(found, [], "\n" + "\n".join(found))

    def test_the_text_inputs_of_the_installed_omarchy_are_known(self):
        # Every Ui type with a text input in it is forbidden whether or not
        # this list knows it; the list is what CI, without Omarchy, checks.
        missing = omarchy_text_types() - set(TEXT_INPUT_BASES) - set(KNOWN_WRAPPERS)
        used = [f for f in qml_files() for t in missing if re.search(r"(?<![\w.])%s\s*\{" % t, strip_comments(read(f)))]
        self.assertEqual(used, [], "a text input of Omarchy's Ui is used")
        self.assertEqual(sorted(missing), [], "add to KNOWN_WRAPPERS so CI knows them too")

    def test_no_omarchy_type_with_a_text_edit_inside(self):
        # Its TextEdit would select and copy through Qt: the one TextEdit is
        # PanelField's (docs/architecture/001).
        wrappers = omarchy_text_types(bases=("TextEdit",))
        used = ["%s: %s" % (os.path.basename(f), t) for f in qml_files() for t in sorted(wrappers)
                if re.search(r"(?<![\w.])%s\s*\{" % t, strip_comments(read(f)))]
        self.assertEqual(used, [], "a type of Omarchy's Ui with a TextEdit inside is used")

    def test_clipboard_text_is_read_nowhere(self):
        reads = {os.path.basename(f): clipboard_reads(f) for f in qml_files()}
        reads = {k: v for k, v in reads.items() if v}
        self.assertEqual(reads, {}, "Quickshell.clipboardText reads the clipboard in the shell, unbounded; "
                                    "PanelField reads it out of process, bounded")

    def test_no_paste_tool_where_the_plugin_runs_code(self):
        files = [f for f in qml_files() if os.path.basename(f) != "Clipboard.qml"] + [
            os.path.join(ROOT, "Model.js")] + [
            p for p in glob.glob(os.path.join(ROOT, "bin", "*")) if os.path.isfile(p)]
        found = ["%s:%d" % (os.path.basename(f), n) for f in files for n in paste_tools(f)]
        self.assertEqual(found, [], "wl-paste / cliphist read the clipboard without a paste")

    def test_wl_paste_is_in_clipboard_once_and_bounded(self):
        found = paste_tools(os.path.join(ROOT, "Clipboard.qml"))
        self.assertEqual(len(found), 1, found)
        text = strip_comments(read(os.path.join(ROOT, "Clipboard.qml")))
        self.assertRegex(text, r"timeout -k \d+ \d+ wl-paste")
        self.assertRegex(text, r"head -c \d+")

    def test_wl_copy_is_in_clipboard_only(self):
        files = [f for f in qml_files() if os.path.basename(f) != "Clipboard.qml"]
        found = ["%s:%d" % (os.path.basename(f), n) for f in files for n in copy_tools(f)]
        self.assertEqual(found, [], "a copy goes out through Clipboard (the one door)")

    def test_wl_copy_carries_no_text_on_its_command_line(self):
        path = os.path.join(ROOT, "Clipboard.qml")
        text = strip_comments(read(path))
        lists = re.findall(r'\[\s*"wl-copy"[^\]]*\]', text)
        self.assertTrue(lists)
        for one in lists:
            self.assertRegex(one, r'^\[\s*"wl-copy"(\s*,\s*"--[a-z-]+")*\s*\]$',
                             "only literal flags: the text goes over stdin")
        self.assertRegex(text, r"\bwrite\(")
        self.assertEqual(violations(path), [])

    def test_a_sign_in_code_is_copied_as_sensitive(self):
        # Omarchy's clipboard history keeps every copy on disk unless its
        # offer carries the password manager's hint, which only
        # `wl-copy --sensitive` sets: a code copy goes through copySecret.
        door = strip_comments(read(os.path.join(ROOT, "Clipboard.qml")))
        self.assertRegex(door, r'function copySecret\(text, done\) \{\s*return _copy\("sensitive", ')
        self.assertRegex(door, r'kind === "sensitive" \? \["wl-copy", "--sensitive"\]')
        found = ["%s:%d" % (os.path.basename(f), n) for f in qml_files() for n in code_copies_not_sensitive(f)]
        self.assertEqual(found, [], "a sign-in code goes through Clipboard.copySecret")
        self.assertTrue(re.search(r"Clipboard\.copySecret\(code\b", strip_comments(read(os.path.join(ROOT, "Panel.qml")))),
                        "Copy code copies through copySecret")

    def test_the_check_finds_them(self):
        with tempfile.TemporaryDirectory() as d:
            def write(name, text):
                p = os.path.join(d, name)
                with open(p, "w") as f:
                    f.write(text)
                return p
            numbers = write("A.qml", "Item {\n  NumberField { }\n  SearchableDropdown { }\n  MultiSelect {}\n  TextField {}\n"
                                     "  TextInput {}\n  TextArea {}\n  // TextField { in a comment }\n  PanelField { }\n}\n")
            self.assertEqual(len(text_input_uses(numbers)), 6, text_input_uses(numbers))
            self.assertEqual(clipboard_reads(write("B.qml", "Item { onX: y = Quickshell.clipboardText }\n")), [1])
            self.assertEqual(clipboard_reads(write("C.qml", "Item { // clipboardText\n }\n")), [])
            self.assertEqual(paste_tools(write("D.qml", 'Process { command: ["wl-paste"] }\n// cliphist\n')), [1])
            self.assertEqual(paste_tools(write("tool", "subprocess.run(['cliphist', 'list'])\n# wl-paste\n")), [1])
            plain = write("G.qml", 'Item {\n  function copyCode(n) {\n    var code = noteCode(n)\n    Clipboard.copyText(code)\n  }\n}\n')
            self.assertEqual(code_copies_not_sensitive(plain), [4])
            secret = write("H.qml", 'Item { function copyCode(n) { Clipboard.copySecret(noteCode(n)) } }\n')
            self.assertEqual(code_copies_not_sensitive(secret), [])
            self.assertEqual(copy_tools(write("E.qml", 'Process { command: ["wl-copy", note] }\n// wl-copy\n')), [1])
            private = write("F.qml", 'Item { function copy(note) { Quickshell.execDetached(["wl-copy", note]) } }\n')
            self.assertEqual(len(violations(private)), 1, violations(private))
            # a wrapper of Omarchy's found by reading its folder, one level through another
            ui = os.path.join(d, "Ui"); os.mkdir(ui)
            write("Ui/Plain.qml", "Item { }\n")
            write("Ui/Edit.qml", "Item { TextInput { } }\n")
            write("Ui/Wrapped.qml", "Item { Edit { } }\n")
            write("Ui/Comment.qml", "Item { // TextField {\n }\n")
            self.assertEqual(omarchy_text_types(ui), {"Edit", "Wrapped"} | set(), omarchy_text_types(ui))
            write("Ui/Shown.qml", "Item { TextEdit { readOnly: true } }\n")
            self.assertEqual(omarchy_text_types(ui, bases=("TextEdit",)), {"Shown"})


if __name__ == "__main__":
    unittest.main()
