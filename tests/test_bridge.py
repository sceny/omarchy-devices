"""kdeconnect-bridge checks: `python3 -m unittest discover -s tests`.

Only the pieces that need no D-Bus: contacts from vCards, number keys, the
naming of fetched attachments, and which D-Bus call each send makes (with the
bus replaced, so nothing reaches a device). All data is made up.
"""

import ast
import contextlib
import errno
import io
import re
import importlib.machinery
import importlib.util
import os
import subprocess
import shutil
import stat
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
BRIDGE = os.path.join(HERE, "..", "bin", "kdeconnect-bridge")
loader = importlib.machinery.SourceFileLoader("kdeconnect_bridge", BRIDGE)
spec = importlib.util.spec_from_loader("kdeconnect_bridge", loader)
bridge = importlib.util.module_from_spec(spec)
loader.exec_module(bridge)


class Sends(unittest.TestCase):
    """Text, links and ping messages: the method and argument types the
    daemon's interfaces declare (shareText(s), shareUrl(s), sendPing(s))."""

    def setUp(self):
        self.calls = []
        self.saved = (bridge.bus, bridge.call, bridge.device_name)

        def fake_call(conn, path, iface, method, args=None, sig=None):
            if sig:
                bridge.GLib.Variant(sig, args)   # the types must hold
            self.calls.append((path.rsplit("/", 1)[-1], iface.rsplit(".", 1)[-1], method, args, sig))
            return ()
        bridge.bus = lambda: None
        bridge.call = fake_call
        bridge.device_name = lambda conn, device_id: "Pixel 8"

    def tearDown(self):
        bridge.bus, bridge.call, bridge.device_name = self.saved

    def run_quiet(self, argv, stdin=""):
        """The bridge as the shell runs it: text a person wrote arrives on
        stdin, never in argv."""
        saved = sys.stdin
        sys.stdin = io.StringIO(stdin)
        try:
            with open(os.devnull, "w") as null:
                with contextlib.redirect_stdout(null), contextlib.redirect_stderr(null):
                    return bridge.act(argv)
        finally:
            sys.stdin = saved

    def test_text_goes_whole_to_share_text(self):
        self.assertEqual(self.run_quiet(["text", "d1"], "two  spaces\nand a line"), bridge.EXIT_OK)
        self.assertEqual(self.calls, [("share", "share", "shareText", ("two  spaces\nand a line",), "(s)")])

    def test_link_goes_to_share_url(self):
        self.assertEqual(self.run_quiet(["url", "d1"], " https://example.com/a?b=1 "), bridge.EXIT_OK)
        self.assertEqual(self.calls, [("share", "share", "shareUrl", ("https://example.com/a?b=1",), "(s)")])

    def test_dial_shares_a_tel_link(self):
        self.assertEqual(self.run_quiet(["dial", "d1"], "+1 (514) 555-0123"), bridge.EXIT_OK)
        self.assertEqual(self.calls, [("share", "share", "shareUrl", ("tel:+15145550123",), "(s)")])

    def test_dial_says_nothing_of_the_number(self):
        saved, sys.stdin = sys.stdin, io.StringIO("+1 (514) 555-0123")
        out, err = io.StringIO(), io.StringIO()
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                bridge.act(["dial", "d1"])
        finally:
            sys.stdin = saved
        said = out.getvalue() + err.getvalue()
        self.assertTrue(said.strip())
        self.assertNotIn("555", said)

    def test_dial_without_a_number_sends_nothing(self):
        self.assertEqual(self.run_quiet(["dial", "d1"], " - "), bridge.EXIT_CANCELLED)
        self.assertEqual(self.calls, [])

    def test_ping_with_and_without_a_message(self):
        self.run_quiet(["ping", "d1"])
        self.run_quiet(["ping", "d1"], "Leaving now")
        self.assertEqual(self.calls, [("ping", "ping", "sendPing", None, None),
                                      ("ping", "ping", "sendPing", ("Leaving now",), "(s)")])

    def test_a_reply_takes_its_id_from_argv_and_its_message_from_stdin(self):
        self.run_quiet(["reply", "d1", "reply-1"], "On my way")
        self.assertEqual(self.calls, [("notifications", "notifications", "sendReply", ("reply-1", "On my way"), "(ss)")])

    def test_text_in_argv_is_never_sent(self):
        for argv in (["text", "d1", "in argv"], ["url", "d1", "https://example.com"],
                     ["dial", "d1", "+15145550123"], ["reply", "d1", "reply-1", "in argv"]):
            self.assertIn(self.run_quiet(argv), (bridge.EXIT_CANCELLED, bridge.EXIT_FAILED), argv)
        self.assertEqual(self.run_quiet(["ping", "d1", "in argv"]), bridge.EXIT_FAILED)
        self.assertEqual(self.run_quiet(["ping", "d1", "in argv"], "on stdin"), bridge.EXIT_FAILED)
        self.assertEqual(self.calls, [])

    def test_a_refused_argument_is_not_echoed(self):
        saved, sys.stdin = sys.stdin, io.StringIO("")
        out, err = io.StringIO(), io.StringIO()
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                bridge.act(["ping", "d1", "private words"])
        finally:
            sys.stdin = saved
        self.assertNotIn("private", out.getvalue() + err.getvalue())

    def test_nothing_to_send_sends_nothing(self):
        self.assertEqual(self.run_quiet(["text", "d1"], "  "), bridge.EXIT_CANCELLED)
        self.assertEqual(self.calls, [])


class OsdLine(unittest.TestCase):
    """The panel asks for the line Omarchy's on-screen display may show
    (DEVICES_OSD_LINE): it names nothing a device sent."""

    def said(self, osd_asked, argv, run=None):
        saved = (bridge.bus, bridge.call, bridge.device_name, os.environ.get(bridge.OSD_ENV))
        bridge.bus = lambda: None
        bridge.call = lambda *a, **k: ()
        bridge.device_name = lambda conn, device_id: "Pixel 8"
        if osd_asked:
            os.environ[bridge.OSD_ENV] = "1"
        else:
            os.environ.pop(bridge.OSD_ENV, None)
        out = io.StringIO()
        try:
            with contextlib.redirect_stdout(out):
                (run or bridge.act)(*([argv] if run is None else argv))
        finally:
            bridge.bus, bridge.call, bridge.device_name = saved[:3]
            if saved[3] is None:
                os.environ.pop(bridge.OSD_ENV, None)
            else:
                os.environ[bridge.OSD_ENV] = saved[3]
        return out.getvalue().rstrip("\n")

    def test_the_toast_names_the_device_and_the_display_does_not(self):
        text, _, osd = self.said(True, ["ring", "d1"]).partition(bridge.OSD_MARK)
        self.assertEqual(text, "Ringing Pixel 8")
        self.assertEqual(osd, "Ringing the device")

    def test_a_pairing_answer_names_no_device(self):
        for verb in ("pair", "accept", "reject", "unpair"):
            _, _, osd = self.said(True, [verb, "d1"]).partition(bridge.OSD_MARK)
            self.assertTrue(osd, verb)
            self.assertNotIn("Pixel", osd, verb)

    def test_a_sent_file_is_not_named(self):
        with tempfile.NamedTemporaryFile(suffix=".txt", prefix="holiday-") as f:
            text, _, osd = self.said(True, ["share", "d1", f.name]).partition(bridge.OSD_MARK)
            self.assertIn(os.path.basename(f.name), text)
            self.assertEqual(osd, "Sending a file")

    def test_a_saved_file_is_not_named(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "IMG_1.jpg")
            open(src, "w").close()
            saved = bridge.pictures_dir
            bridge.pictures_dir = lambda: os.path.join(d, "Pictures")
            try:
                with mock.patch.object(bridge, "device_storage_root", lambda device_id: d):
                    text, _, osd = self.said(True, ["dev", src, "Pixel 8"], run=bridge.save_file).partition(bridge.OSD_MARK)
            finally:
                bridge.pictures_dir = saved
        self.assertIn("IMG_1", text)
        self.assertEqual(osd, "Saved to Pictures")

    def test_without_the_ask_the_line_is_plain(self):
        self.assertEqual(self.said(False, ["ring", "d1"]), "Ringing Pixel 8")

    def test_an_error_gives_the_generic_line(self):
        saved = bridge.pick_files
        bridge.pick_files = lambda title: (None, "/home/someone/Pixel 8/secret.txt: denied")
        try:
            out = io.StringIO()
            os.environ[bridge.OSD_ENV] = "1"
            bridge.bus, bridge.call, bridge.device_name = (lambda: None), (lambda *a, **k: ()), (lambda c, d: "Pixel 8")
            with contextlib.redirect_stderr(out):
                bridge.act(["share", "d1"])
        finally:
            os.environ.pop(bridge.OSD_ENV, None)
            bridge.pick_files = saved
        _, _, osd = out.getvalue().rstrip("\n").partition(bridge.OSD_MARK)
        self.assertEqual(osd, "")


class Resync(unittest.TestCase):
    """The sms bridge asks the phone again when the daemon comes back after
    a restart, retrying while the device reconnects."""

    def make(self):
        sms = bridge.Sms.__new__(bridge.Sms)   # no D-Bus: calls are recorded
        sms.calls = []
        sms.fail = 0
        sms.device_id = "resync"
        sms.daemon_owner = lambda: ":1.9"
        cache = tempfile.TemporaryDirectory()
        self.addCleanup(cache.cleanup)
        saved = bridge.state_dir
        bridge.state_dir = lambda: cache.name
        self.addCleanup(setattr, bridge, "state_dir", saved)

        def call(method, args=None, sig=None, timeout=10000):
            if sms.fail > 0:
                sms.fail -= 1
                raise bridge.GLib.Error("not yet")
            sms.calls.append(method)
        sms.call = call
        sms.out = lambda obj: None
        return sms

    def test_daemon_back_triggers_a_request_with_retries(self):
        sms = self.make()
        timers = []
        saved = bridge.GLib.timeout_add_seconds
        bridge.GLib.timeout_add_seconds = lambda sec, fn: timers.append(fn)
        try:
            gone = bridge.GLib.Variant("(sss)", (bridge.BUS_NAME, ":1.5", ""))
            sms.on_owner_changed(None, None, None, None, None, gone)
            self.assertEqual(timers, [], "the daemon going away asks nothing")
            back = bridge.GLib.Variant("(sss)", (bridge.BUS_NAME, "", ":1.9"))
            sms.on_owner_changed(None, None, None, None, None, back)
            sms.fail = 2
            attempt = timers[0]
            self.assertTrue(attempt(), "retry while the device reconnects")
            self.assertTrue(attempt())
            self.assertFalse(attempt(), "stop once the call went through")
            self.assertEqual(sms.calls, ["requestAllConversationThreads"])
        finally:
            bridge.GLib.timeout_add_seconds = saved


class History(unittest.TestCase):
    """How far a conversation goes is learnt only from the answer to a page
    asked for: the daemon's count after any other batch (every thread's
    latest message) is what it holds, not the conversation's length."""

    def make(self):
        sms = bridge.Sms.__new__(bridge.Sms)   # no D-Bus: calls are recorded
        sms.path = "/dev"
        sms.cache, sms.latest, sms.pending, sms.loaded, sms.settle = {}, {}, {}, {}, {}
        sms.calls, sms.sent = [], []
        sms.call = lambda method, args=None, sig=None, timeout=10000: sms.calls.append((method, args))
        sms.out = sms.sent.append
        sms.remember({"thread": 7, "uid": 1, "date": 100})
        return sms

    def loaded(self, sms, tid, count):
        params = bridge.GLib.Variant("(xt)", (tid, count))
        sms.on_signal(None, None, "/dev", None, "conversationLoaded", params)

    def test_a_count_nobody_asked_for_does_not_end_the_history(self):
        sms = self.make()
        self.loaded(sms, 7, 1)          # every thread's latest message
        self.assertEqual(sms.loaded, {})
        saved = bridge.GLib.timeout_add_seconds
        bridge.GLib.timeout_add_seconds = lambda sec, fn: 1
        try:
            sms.load(7, 0, 30)
        finally:
            bridge.GLib.timeout_add_seconds = saved
        self.assertEqual(sms.calls, [("requestConversation", (7, 0, 30))], "the phone is asked for the page")
        self.assertEqual(sms.sent, [], "no answer yet: one message is not the conversation")

    def test_the_answer_to_a_page_says_how_far_it_goes(self):
        sms = self.make()
        sms.pending[7] = [(0, 30, 1)]
        saved = bridge.GLib.source_remove
        bridge.GLib.source_remove = lambda source: True
        try:
            for uid in range(2, 26):
                sms.remember({"thread": 7, "uid": uid, "date": 100 + uid})
            self.loaded(sms, 7, 25)
        finally:
            bridge.GLib.source_remove = saved
        self.assertEqual(sms.loaded, {7: 25})
        [page] = [e for e in sms.sent if e.get("ev") == "messages"]
        self.assertEqual(len(page["messages"]), 25)
        self.assertFalse(page["hasMore"], "all 25 are here")


class DigitsKey(unittest.TestCase):
    def test_last_ten_digits(self):
        self.assertEqual(bridge.digits_key("+1 (514) 555-0123"), "5145550123")
        self.assertEqual(bridge.digits_key("15145550123"), "5145550123")

    def test_short_codes_stay_whole(self):
        self.assertEqual(bridge.digits_key("55555"), "55555")
        self.assertEqual(bridge.digits_key(""), "")


class Contacts(unittest.TestCase):
    def test_names_by_number_from_vcards(self):
        with tempfile.TemporaryDirectory() as home:
            folder = os.path.join(home, ".local/share/kpeoplevcard/kdeconnect-dev1")
            os.makedirs(folder)
            with open(os.path.join(folder, "a.vcf"), "w") as f:
                f.write("BEGIN:VCARD\r\nVERSION:2.1\r\nFN:Alex Example\r\n"
                        "TEL;CELL:+1 514-555-0123\r\nTEL;HOME:5145550199\r\nEND:VCARD\r\n")
            with open(os.path.join(folder, "b.vcf"), "w") as f:
                # A folded line: the continuation starts with a space.
                f.write("BEGIN:VCARD\r\nFN:Sam\r\n  Example\r\nTEL:+15145550150\r\nEND:VCARD\r\n")
            with open(os.path.join(folder, "c.vcf"), "w") as f:
                # vCard 2.1 quoted-printable, a soft break ("=" at the end)
                # inside: "Zoë Ábaco".
                f.write("BEGIN:VCARD\r\nVERSION:2.1\r\nFN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=5A=6F=C3=AB=20=C3=81=\r\n"
                        "=62=61=63=6F\r\nTEL:+15145550177\r\nEND:VCARD\r\n")
            old = os.environ.get("HOME")
            os.environ["HOME"] = home
            try:
                names, entries = bridge.read_contacts("dev1")
            finally:
                if old is not None:
                    os.environ["HOME"] = old
        self.assertEqual(names["5145550123"], "Alex Example")
        self.assertEqual(names["5145550199"], "Alex Example")
        self.assertEqual(names["5145550150"], "Sam Example")
        self.assertEqual(names["5145550177"], "Zoë Ábaco", "quoted-printable, decoded")
        self.assertEqual(len(entries), 4)

    def test_no_folder_means_no_contacts(self):
        with tempfile.TemporaryDirectory() as home:
            old = os.environ.get("HOME")
            os.environ["HOME"] = home
            try:
                self.assertEqual(bridge.read_contacts("missing"), ({}, []))
            finally:
                if old is not None:
                    os.environ["HOME"] = old


class ContactCards(unittest.TestCase):
    """A whole card, for the Contacts page: every detail the device sends,
    each with the word the page puts on it. Made-up people, 555 numbers."""

    CARD = ("BEGIN:VCARD\r\nVERSION:3.0\r\n"
            "N:Rivera;Alex;;;\r\nFN:Alex Rivera\r\nNICKNAME:Al\r\n"
            "ORG:Northwind Press;Design\r\nTITLE:Editor\r\n"
            "TEL;TYPE=CELL,PREF:+1 514-555-0123\r\nTEL;TYPE=WORK:+15145550144\r\n"
            "EMAIL;TYPE=INTERNET,HOME:alex@example.invalid\r\n"
            "ADR;TYPE=HOME:;;12 Rue Example;Montreal;QC;H2X 1Y4;Canada\r\n"
            "URL:https://example.com/alex\r\n"
            "BDAY:1990-05-02\r\nNOTE:Brings the board game\\nAlways late\r\n"
            "END:VCARD\r\n")

    def test_every_detail_with_its_word(self):
        card = bridge.parse_vcard(self.CARD)
        self.assertEqual(card["name"], "Alex Rivera")
        self.assertEqual((card["first"], card["last"]), ("Alex", "Rivera"))
        self.assertEqual(card["nickname"], "Al")
        self.assertEqual(card["org"], "Northwind Press, Design")
        self.assertEqual(card["title"], "Editor")
        self.assertEqual(card["phones"], [{"label": "Mobile", "value": "+1 514-555-0123"},
                                          {"label": "Work", "value": "+15145550144"}])
        self.assertEqual(card["emails"], [{"label": "Home", "value": "alex@example.invalid"}])
        self.assertEqual(card["addresses"],
                         [{"label": "Home", "value": "12 Rue Example, Montreal, QC, H2X 1Y4, Canada"}])
        self.assertEqual(card["websites"], [{"label": "Website", "value": "https://example.com/alex"}])
        self.assertEqual(card["birthday"], "1990-05-02")
        self.assertEqual(card["note"], "Brings the board game\nAlways late", "\\n is a new line")
        self.assertEqual(card["photo"], b"")

    def test_a_detail_opens_only_as_a_link(self):
        self.assertEqual(bridge.contact_link("web", "example.com/alex"), "https://example.com/alex")
        self.assertEqual(bridge.contact_link("web", "http://example.com"), "http://example.com")
        for bad in ("file:///etc/passwd", "javascript:alert(1)", "https://", "example .com", ""):
            self.assertEqual(bridge.contact_link("web", bad), "", bad)
        self.assertEqual(bridge.contact_link("map", "12 Rue Example, Montreal"),
                         "https://www.google.com/maps/search/?api=1&query=12%20Rue%20Example%2C%20Montreal")
        self.assertEqual(bridge.contact_link("mail", "alex@example.invalid"), "mailto:alex@example.invalid")
        self.assertEqual(bridge.contact_link("mail", "alex@example.invalid?body=hi"), "mailto:alex@example.invalid%3Fbody%3Dhi")
        self.assertEqual(bridge.contact_link("mail", "not an address"), "")
        self.assertEqual(bridge.contact_link("phone", "5145550123"), "")

    def test_a_detail_opens_where_omarchy_opens_it(self):
        ran = []
        bridge.contact_open("web", "example.com", launch=ran.append)
        bridge.contact_open("map", "12 Rue Example", launch=ran.append, maps={"name": "Google Maps", "url": "https://maps.google.com"})
        bridge.contact_open("map", "12 Rue Example", launch=ran.append, maps=False)
        bridge.contact_open("mail", "alex@example.invalid", launch=ran.append)
        self.assertEqual([r[0] for r in ran], ["omarchy-launch-browser", "omarchy-launch-webapp",
                                               "omarchy-launch-browser", "uwsm-app"])
        self.assertEqual(ran[3], ["uwsm-app", "--", "xdg-open", "mailto:alex@example.invalid"])
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(bridge.contact_open("web", "file:///etc/passwd", launch=ran.append), bridge.EXIT_FAILED)
        self.assertEqual(len(ran), 4, "nothing launched for what is not a link")

    def test_name_from_its_parts_when_the_card_has_no_full_name(self):
        card = bridge.parse_vcard("BEGIN:VCARD\r\nN:Chen;Sam;;;\r\nTEL:5145550142\r\nEND:VCARD\r\n")
        self.assertEqual(card["name"], "Sam Chen")
        self.assertEqual(card["phones"], [{"label": "Phone", "value": "5145550142"}])

    def test_vcard_21_bare_types_and_quoted_printable(self):
        card = bridge.parse_vcard("BEGIN:VCARD\r\nVERSION:2.1\r\n"
                                  "FN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=5A=6F=C3=AB\r\n"
                                  "TEL;CELL;VOICE:+15145550177\r\nEND:VCARD\r\n")
        self.assertEqual(card["name"], "Zoë")
        self.assertEqual(card["phones"], [{"label": "Mobile", "value": "+15145550177"}])

    def test_a_picture_is_bytes_here_and_decoded_only_in_the_sandbox(self):
        # One pixel, as a card carries it: base64, folded over two lines.
        png = ("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmM"
               "IQAAAABJRU5ErkJggg==")
        card = bridge.parse_vcard("BEGIN:VCARD\r\nFN:Sam Chen\r\nPHOTO;ENCODING=BASE64;TYPE=PNG:%s\r\n %s\r\nEND:VCARD\r\n"
                                  % (png[:40], png[40:]))
        self.assertTrue(card["photo"].startswith(b"\x89PNG"), "the card's own bytes, not a path")

    def test_a_picture_by_address_is_not_read(self):
        card = bridge.parse_vcard("BEGIN:VCARD\r\nFN:Sam Chen\r\nPHOTO;VALUE=URI:https://example.invalid/p.png\r\nEND:VCARD\r\n")
        self.assertEqual(card["photo"], b"")

    def test_where_the_phone_keeps_it(self):
        # Android's lookup key: an `i` or `e` part is synced with an account,
        # an `r` part is on the phone only; a merged contact has both.
        def stored(key):
            return bridge.parse_vcard("BEGIN:VCARD\r\nFN:Sam Chen\r\nX-KDECONNECT-ID-DEV-dev1:%s\r\nEND:VCARD\r\n" % key)["stored"]
        self.assertEqual(stored("2803i3a1b2c3d4e5f6"), "account")
        self.assertEqual(stored("3221r12-2F4D3F3B.2803i3a1b"), "account")
        self.assertEqual(stored("1234e5a2b.3c"), "account")
        self.assertEqual(stored("0r42-4B2D3F3B"), "phone")
        self.assertEqual(stored("812r7-2F3D.0r9-2D"), "phone")
        self.assertEqual(stored("not-a-key"), "")
        self.assertEqual(bridge.parse_vcard("BEGIN:VCARD\r\nFN:Sam Chen\r\nEND:VCARD\r\n")["stored"], "")

    def test_the_page_lists_them_by_name(self):
        with tempfile.TemporaryDirectory() as home:
            folder = os.path.join(home, ".local/share/kpeoplevcard/kdeconnect-dev1")
            os.makedirs(folder)
            with open(os.path.join(folder, "2.vcf"), "w") as f:
                f.write(self.CARD)
            with open(os.path.join(folder, "1.vcf"), "w") as f:
                f.write("BEGIN:VCARD\r\nFN:Sam Chen\r\nTEL;TYPE=CELL:+15145550142\r\nEND:VCARD\r\n")
            old, oldcache = os.environ.get("HOME"), os.environ.get("XDG_CACHE_HOME")
            os.environ["HOME"] = home
            os.environ["XDG_CACHE_HOME"] = os.path.join(home, ".cache")
            try:
                out = bridge.contacts_list("dev1")
            finally:
                if old is not None:
                    os.environ["HOME"] = old
                if oldcache is None:
                    os.environ.pop("XDG_CACHE_HOME", None)
                else:
                    os.environ["XDG_CACHE_HOME"] = oldcache
        self.assertEqual(out["state"], "ready")
        self.assertEqual([c["name"] for c in out["contacts"]], ["Alex Rivera", "Sam Chen"])
        self.assertEqual(out["contacts"][0]["id"], "2", "the card's file, so the page can name it")
        self.assertEqual(out["contacts"][0]["photo"], "", "no picture on this card")

    def test_nothing_synced_is_empty(self):
        with tempfile.TemporaryDirectory() as home:
            old = os.environ.get("HOME")
            os.environ["HOME"] = home
            try:
                out = bridge.contacts_list("missing")
            finally:
                if old is not None:
                    os.environ["HOME"] = old
        self.assertEqual(out["state"], "empty")
        self.assertEqual(out["contacts"], [])


class OmarchyContactsApp(unittest.TestCase):
    """The contacts app Omarchy ships, and only that one: the plugin opens
    it the way Omarchy does."""

    def write(self, folder, name, text):
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, name), "w") as f:
            f.write(text)

    ENTRY = ("[Desktop Entry]\nName=Google Contacts\n"
             "Exec=omarchy-launch-webapp https://contacts.google.com/\nType=Application\n")

    def test_an_entry_omarchy_ships_and_the_user_still_has(self):
        with tempfile.TemporaryDirectory() as tmp:
            share, user = os.path.join(tmp, "share"), os.path.join(tmp, "user")
            self.write(share, "Google Contacts.desktop", self.ENTRY)
            self.write(user, "Google Contacts.desktop", self.ENTRY)
            app = bridge.omarchy_contacts_app(share, user)
        self.assertEqual(app, {"name": "Google Contacts", "url": "https://contacts.google.com/",
                               "find": "https://contacts.google.com/search/{}"})

    def test_a_person_is_found_only_where_the_search_is_known(self):
        self.assertEqual(bridge.contacts_find_url("https://contacts.google.com/"), "https://contacts.google.com/search/{}")
        self.assertEqual(bridge.contacts_find_url("https://contacts.example.invalid/"), "")

    def test_removed_by_the_user_means_no_app(self):
        with tempfile.TemporaryDirectory() as tmp:
            share, user = os.path.join(tmp, "share"), os.path.join(tmp, "user")
            self.write(share, "Google Contacts.desktop", self.ENTRY)
            os.makedirs(user)
            self.assertIsNone(bridge.omarchy_contacts_app(share, user))

    def test_another_contacts_app_is_not_omarchys(self):
        with tempfile.TemporaryDirectory() as tmp:
            share, user = os.path.join(tmp, "share"), os.path.join(tmp, "user")
            os.makedirs(share)
            self.write(user, "Other Contacts.desktop", "[Desktop Entry]\nName=Other Contacts\nExec=other-contacts\n")
            self.assertIsNone(bridge.omarchy_contacts_app(share, user))

    def test_opened_as_omarchy_opens_a_web_app(self):
        launched = []
        saved, bridge.hypr_json = bridge.hypr_json, lambda what: []
        try:
            with contextlib.redirect_stdout(open(os.devnull, "w")):
                bridge.open_contacts_app({"name": "Google Contacts", "url": "https://contacts.google.com/"},
                                         launch=launched.append)
        finally:
            bridge.hypr_json = saved
        self.assertEqual(launched, [["omarchy-launch-webapp", "https://contacts.google.com/"]])

    def test_an_open_web_app_is_focused_not_launched_again(self):
        launched, focused = [], []
        saved = bridge.hypr_json, bridge.focus_window
        bridge.hypr_json = lambda what: [{"class": "chrome-contacts.google.com__-Default", "title": "Google Contacts", "address": "0xabc"}]
        bridge.focus_window = focused.append
        try:
            with contextlib.redirect_stdout(open(os.devnull, "w")):
                bridge.open_contacts_app({"name": "Google Contacts", "url": "https://contacts.google.com/"},
                                         launch=launched.append)
        finally:
            bridge.hypr_json, bridge.focus_window = saved
        self.assertEqual(launched, [])
        self.assertEqual([w["address"] for w in focused], ["0xabc"])

    def test_a_person_is_looked_up_by_a_copied_name_never_an_address(self):
        launched, copied = [], []
        app = {"name": "Google Contacts", "url": "https://contacts.google.com/",
               "find": "https://contacts.google.com/search/{}"}
        saved = bridge.hypr_json
        bridge.hypr_json = lambda what: []
        try:
            with contextlib.redirect_stdout(open(os.devnull, "w")):
                bridge.open_contacts_app(app, launch=launched.append, find="Sam Chen ", copy=copied.append)
                code = bridge.open_contacts_app(dict(app, find=""), launch=launched.append, find="Sam Chen",
                                                copy=copied.append)
        finally:
            bridge.hypr_json = saved
        self.assertEqual(copied, ["Sam Chen"], "the name goes on the clipboard")
        self.assertEqual(launched, [["omarchy-launch-webapp", "https://contacts.google.com/"]],
                         "the app opens on its own address: the name is on no command line")
        self.assertEqual(code, bridge.EXIT_FAILED)

    def test_the_name_goes_over_wl_copy_stdin(self):
        ran = []
        bridge.copy_private("Sam Chen", run=lambda cmd, **kw: ran.append((cmd, kw.get("input"))))
        self.assertEqual(ran, [(["wl-copy", "--sensitive", "--type", "text/plain;charset=utf-8"], b"Sam Chen")])


class ContactVerbsOverStdin(unittest.TestCase):
    """A contact's value and a search arrive on stdin; one in argv is ignored."""

    def setUp(self):
        self.launched = []
        self.saved = bridge.launch_detached, bridge.omarchy_contacts_app, bridge.omarchy_maps_app, bridge.hypr_json
        bridge.launch_detached = self.launched.append
        bridge.hypr_json = lambda what: []
        bridge.omarchy_contacts_app = lambda: {"name": "Google Contacts", "url": "https://contacts.google.com/",
                                                "find": "https://contacts.google.com/search/{}"}
        bridge.omarchy_maps_app = lambda: None

    def tearDown(self):
        bridge.launch_detached, bridge.omarchy_contacts_app, bridge.omarchy_maps_app, bridge.hypr_json = self.saved

    def run_main(self, argv, stdin=""):
        saved, sys.stdin = sys.stdin, io.StringIO(stdin)
        try:
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                return bridge.main(argv)
        finally:
            sys.stdin = saved

    def test_a_search_comes_from_stdin(self):
        copied = []
        with mock.patch.object(bridge, "copy_private", copied.append):
            self.run_main(["contacts-app", "--find"], "Sam Chen\n")
        self.assertEqual(copied, ["Sam Chen"])
        self.assertEqual(self.launched, [["omarchy-launch-webapp", "https://contacts.google.com/"]])

    def test_a_search_in_argv_is_not_searched(self):
        self.run_main(["contacts-app", "--find", "Sam Chen"])
        self.assertEqual(self.launched, [["omarchy-launch-webapp", "https://contacts.google.com/"]])

    def test_a_detail_comes_from_stdin(self):
        self.assertEqual(self.run_main(["contact-open", "mail"], "alex@example.invalid\n"), bridge.EXIT_OK)
        self.assertEqual(self.launched, [["uwsm-app", "--", "xdg-open", "mailto:alex@example.invalid"]])

    def test_a_detail_in_argv_is_not_opened(self):
        self.assertEqual(self.run_main(["contact-open", "mail", "alex@example.invalid"]), bridge.EXIT_FAILED)
        self.assertEqual(self.launched, [])


class AttachmentNames(unittest.TestCase):
    """The daemon saves fetched files without an extension; the bridge links
    them under a typed name so a viewer will open them."""

    def make(self, folder):
        sms = bridge.Sms.__new__(bridge.Sms)   # no D-Bus: only the naming state
        sms.thumbs = folder
        sms.links = os.path.join(folder, "links")
        os.makedirs(sms.links, exist_ok=True)
        sms.file_mimes = {}
        return sms

    def test_links_under_a_typed_name(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = os.path.join(tmp, "PART_1_image_1")
            open(target, "wb").close()
            sms = self.make(tmp)
            sms.file_mimes["PART_1_image_1"] = "image/jpeg"
            link = sms.named(target, "PART_1_image_1")
            self.assertTrue(link.endswith(".jpg"))
            self.assertEqual(os.path.realpath(link), os.path.realpath(target))

    def test_unknown_type_keeps_the_path(self):
        with tempfile.TemporaryDirectory() as tmp:
            sms = self.make(tmp)
            self.assertEqual(sms.named("/x/file", "file"), "/x/file")

    def test_the_extension_comes_from_the_table_never_the_devices_words(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = os.path.join(tmp, "PART_2")
            open(target, "wb").close()
            sms = self.make(tmp)
            for mime in ("x/png.raw", "application/x-evil", "text/../../x", "image/svg+xml"):
                sms.file_mimes["PART_2"] = mime
                self.assertEqual(sms.named(target, "PART_2"), target, mime)
            self.assertEqual(os.listdir(sms.links), [])

    def test_a_name_that_looks_like_a_preview_cannot_replace_one(self):
        """An attachment whose uid names another's preview and whose type is
        one Gio does not know as an image: its link is apart, and the preview
        stays a file the bridge wrote."""
        with tempfile.TemporaryDirectory() as tmp:
            preview = os.path.join(tmp, "preview_1_x.png")
            open(preview, "wb").write(b"decoded here")
            raw = os.path.join(tmp, "daemon-file")
            open(raw, "wb").write(b"#define a_width 8\n")
            sms = self.make(tmp)
            sms.file_mimes["preview_1_x"] = "application/pdf"
            link = sms.named(raw, "preview_1_x")
            self.assertEqual(os.path.dirname(link), sms.links)
            self.assertTrue(bridge.own_file(preview))
            self.assertEqual(open(preview, "rb").read(), b"decoded here")
            sms.file_mimes["preview_1_x.png"] = "image/png"
            self.assertEqual(os.path.dirname(sms.named(raw, "preview_1_x.png")), sms.links)
            self.assertTrue(bridge.own_file(preview))

    def test_named_removes_only_a_link_and_a_preview_link_is_replaced(self):
        with tempfile.TemporaryDirectory() as tmp:
            raw = os.path.join(tmp, "daemon-file")
            open(raw, "wb").write(b"#define a_width 8\n")
            sms = self.make(tmp)
            sms.file_mimes["u"] = "application/pdf"
            keep = os.path.join(sms.links, "u.pdf")
            open(keep, "wb").write(b"a file, not a link")
            self.assertEqual(sms.named(raw, "u"), raw, "a file of someone else's is left")
            self.assertEqual(open(keep, "rb").read(), b"a file, not a link")
            os.remove(keep)
            os.symlink("/nonexistent", keep)
            self.assertEqual(sms.named(raw, "u"), keep, "a link it made goes and is made again")
            self.assertEqual(os.path.realpath(keep), os.path.realpath(raw))
            # An earlier version's link in the previews' folder is not trusted
            old = os.path.join(tmp, "preview_1_x.png")
            os.symlink(raw, old)
            import base64
            entry = sms.attachment((1, "image/png", base64.b64encode(b"not an image").decode(), "x"))
            self.assertFalse(os.path.islink(old), "the link is gone")
            self.assertEqual(entry["thumb"], "")
            self.assertEqual(open(raw, "rb").read(), b"#define a_width 8\n", "the device's file is untouched")


if __name__ == "__main__":
    unittest.main()


class Conversations(unittest.TestCase):
    """A conversation notification's markup from the daemon becomes plain
    {sender, text} pairs; nothing in it is ever interpreted."""

    def test_senders_and_messages(self):
        markup = ("Running late<br/><b>~Alex Rivera</b>\nSee you at six<br/>Bring chairs"
                  "<br/><b>Sam</b>\nOK &amp; thanks \U0001F389")
        self.assertEqual(bridge.parse_conversation(markup), [
            {"sender": "", "text": "Running late"},
            {"sender": "~Alex Rivera", "text": "See you at six"},
            {"sender": "", "text": "Bring chairs"},
            {"sender": "Sam", "text": "OK & thanks \U0001F389"},
        ])

    def test_line_breaks_inside_a_message_stay(self):
        self.assertEqual(bridge.parse_conversation("<b>Sam</b>\nOne\n\nTwo")[0]["text"], "One\n\nTwo")

    def test_markup_in_a_message_stays_text(self):
        # The daemon escapes content, so tags someone typed arrive as entities:
        # they come out as the characters typed, for plain-text display.
        escaped = "&lt;script&gt;alert(1)&lt;/script&gt; &lt;b&gt;x&lt;/b&gt;&lt;br/&gt; &lt;img src=x onerror=y&gt;"
        [m] = bridge.parse_conversation("<b>Eve &lt;/b&gt;</b>\n" + escaped)
        self.assertEqual(m["sender"], "Eve </b>")
        self.assertEqual(m["text"], "<script>alert(1)</script> <b>x</b><br/> <img src=x onerror=y>")

    def test_an_escaped_marker_does_not_split(self):
        self.assertEqual(len(bridge.parse_conversation("a &lt;br/&gt; b")), 1)

    def test_anything_else_is_one_message_as_it_came(self):
        self.assertEqual(bridge.parse_conversation("<b>no close"), [{"sender": "", "text": "<b>no close"}])
        self.assertEqual(bridge.parse_conversation(""), [])

    def test_plain_text_for_one_string(self):
        messages = [{"sender": "Sam", "text": "Hi"}, {"sender": "", "text": "Again"}]
        self.assertEqual(bridge.conversation_text(messages), "Sam: Hi\nAgain")


class Calls(unittest.TestCase):
    """What KDE Connect's callReceived(event, number, contactName) becomes."""

    def test_ringing_and_missed(self):
        self.assertEqual(bridge.call_event("callReceived", "+15145550123", "Alex Rivera", 1000),
                         {"event": "ringing", "number": "+15145550123", "name": "Alex Rivera", "at": 1000})
        self.assertEqual(bridge.call_event("missedCall", "+15145550123", "Alex Rivera", 2000)["event"], "missed")

    def test_a_name_that_is_the_number_is_no_name(self):
        # KDE Connect fills contactName with the number when it knows no name.
        self.assertEqual(bridge.call_event("callReceived", "5550123", "5550123", 0)["name"], "")

    def test_a_name_and_number_are_capped(self):
        long = bridge.call_event("callReceived", "5" * 4000, "A" * 4000, 0)
        self.assertEqual((len(long["number"]), len(long["name"])), (bridge.CAP_SHORT, bridge.CAP_SHORT))

    def test_other_events_are_ignored(self):
        self.assertIsNone(bridge.call_event("talking", "5550123", "", 0))
        self.assertIsNone(bridge.call_event("sms", "5550123", "", 0))


class Received(unittest.TestCase):
    """Files the device sends: newest first, once each, gone when their
    file is gone; text and links are not files."""

    def test_a_file_arrives_and_leaves(self):
        with tempfile.TemporaryDirectory() as d:
            a = os.path.join(d, "report one.pdf")
            open(a, "w").write("x" * 10)
            entries = []
            self.assertTrue(bridge.note_received(entries, "file://" + a.replace(" ", "%20"), 5))
            self.assertEqual(entries[0], {"path": a, "name": "report one.pdf", "size": 10, "at": 5})
            self.assertFalse(bridge.note_received(entries, "https://example.org", 6), "a link is not a file")
            self.assertFalse(bridge.note_received(entries, "file:///nowhere/at/all.txt", 6), "nothing there")
            self.assertTrue(bridge.note_received(entries, "file://" + a, 7))
            self.assertEqual(len(entries), 1, "the same file once")
            self.assertEqual(entries[0]["at"], 7)
            os.remove(a)
            self.assertTrue(bridge.prune_received(entries))
            self.assertEqual(entries, [])

    def test_the_list_is_capped(self):
        with tempfile.TemporaryDirectory() as d:
            entries = []
            for i in range(bridge.RECEIVED_MAX + 3):
                p = os.path.join(d, "f%d" % i)
                open(p, "w").close()
                bridge.note_received(entries, "file://" + p, i)
            self.assertEqual(len(entries), bridge.RECEIVED_MAX)
            self.assertEqual(entries[0]["name"], "f%d" % (bridge.RECEIVED_MAX + 2), "newest first")

    def test_the_file_round_trips(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "received.json")
            bridge.save_received(path, [{"path": "/x", "name": "x", "size": 1, "at": 2}])
            self.assertEqual(bridge.load_received(path)[0]["name"], "x")
            self.assertEqual(bridge.load_received(os.path.join(d, "none.json")), [])


class Photos(unittest.TestCase):
    """The newest photos and videos as the phone's gallery finds them
    (Android's media index): all of shared storage but hidden folders,
    .nomedia folders and apps' private ones; the album is the folder that
    holds the file. A made-up tree here."""

    def tree(self, root, files):
        for i, rel in enumerate(files):
            p = os.path.join(root, rel)
            os.makedirs(os.path.dirname(p), exist_ok=True)
            open(p, "w").close()
            os.utime(p, (1000 + i, 1000 + i))

    def test_the_gallery_newest_first_album_by_folder(self):
        with tempfile.TemporaryDirectory() as root:
            wa = "Android/media/com.whatsapp/WhatsApp/Media/"
            self.tree(root, ["DCIM/Camera/a.jpg", "Pictures/Screenshots/b.png", "DCIM/Camera/clip.MP4",
                             wa + "WhatsApp Video/v.mp4", wa + "WhatsApp Video/Sent/s.mp4", "Download/d.jpg",
                             "DCIM/Camera/notes.txt", "DCIM/Camera/.hidden.jpg", "DCIM/.thumbnails/t.jpg",
                             wa + "WhatsApp Images/Private/.nomedia", wa + "WhatsApp Images/Private/p.jpg",
                             "Android/data/app/x.jpg", "Android/obb/app/y.jpg"])
            found, albums, _, complete = bridge.scan_media([root])
            self.assertTrue(complete)
            self.assertEqual([(p["name"], p["album"]) for p in found],
                             [("d.jpg", "Download"), ("s.mp4", "Sent"), ("v.mp4", "WhatsApp Video"), ("clip.MP4", "Camera"),
                              ("b.png", "Screenshots"), ("a.jpg", "Camera")],
                             "newest first; media only; hidden, .nomedia and Android/data, obb left out")
            self.assertEqual([p["video"] for p in found], [False, True, True, True, False, False])
            links = bridge.album_links(albums, 3)
            self.assertEqual([(l["name"], l["count"]) for l in links], [("Camera", 2), ("Download", 1), ("Screenshots", 1)],
                             "the biggest first, then by name")
            self.assertEqual(os.path.relpath(links[0]["path"], root), "DCIM/Camera")

    def test_a_folder_whose_date_did_not_change_is_not_listed_again(self):
        with tempfile.TemporaryDirectory() as root:
            self.tree(root, ["DCIM/Camera/a.jpg", "Pictures/b.jpg"])
            _, _, folders, _ = bridge.scan_media([root])
            listed = []
            saved = bridge.os.scandir
            bridge.os.scandir = lambda path: (listed.append(os.path.relpath(path, root)), saved(path))[1]
            try:
                self.tree(root, ["Pictures/c.jpg"])
                os.utime(os.path.join(root, "Pictures"), ns=(10**18, 10**18))
                found, _, _, _ = bridge.scan_media([root], folders)
            finally:
                bridge.os.scandir = saved
            self.assertEqual(listed, ["Pictures"], "only the folder that changed")
            self.assertEqual(sorted(p["name"] for p in found), ["a.jpg", "b.jpg", "c.jpg"])

    def test_out_of_time_known_folders_count_and_new_ones_wait(self):
        with tempfile.TemporaryDirectory() as root:
            self.tree(root, ["DCIM/Camera/a.jpg"])
            _, _, folders, _ = bridge.scan_media([root])
            self.tree(root, ["Movies/m.mp4"])
            late = iter([0] + [100] * 50)
            found, _, _, complete = bridge.scan_media([root], folders, clock=lambda: next(late), seconds=1)
            self.assertEqual([p["name"] for p in found], ["a.jpg"], "what was known stays")
            self.assertFalse(complete)
            found, _, _, complete = bridge.scan_media([root], folders)
            self.assertEqual(sorted(p["name"] for p in found), ["a.jpg", "m.mp4"])
            self.assertTrue(complete)

    def test_a_root_inside_another_is_read_once(self):
        with tempfile.TemporaryDirectory() as root:
            self.tree(root, ["DCIM/Camera/a.jpg"])
            found, _, _, _ = bridge.scan_media([os.path.join(root, "DCIM", "Camera"), root])
            self.assertEqual([(p["name"], p["album"]) for p in found], [("a.jpg", "Camera")])

    def test_without_sshfs_it_says_so(self):
        saved = bridge.shutil.which
        bridge.shutil.which = lambda name: None
        try:
            self.assertEqual(bridge.photos("p1"), {"ok": False, "missing": "sshfs"})
        finally:
            bridge.shutil.which = saved

    def test_a_mount_reported_up_that_is_not_one_is_a_failed_mount(self):
        with tempfile.TemporaryDirectory() as point:
            replies = {"mountPoint": [point], "getDirectories": [{point: ""}], "getMountError": [""],
                       "unmount": [None], "mountAndWait": [True]}
            asked = []
            with mock.patch.object(bridge.shutil, "which", return_value="/usr/bin/sshfs"), \
                 mock.patch.object(bridge, "bus", return_value=mock.Mock(call_sync=lambda *a: mock.Mock(unpack=lambda: (True,)))), \
                 mock.patch.object(bridge, "call", side_effect=lambda conn, path, iface, method, *rest: asked.append(method) or replies[method]), \
                 mock.patch.object(bridge, "is_mount_point", return_value=False), \
                 mock.patch.object(bridge, "mount_alive", return_value=True):
                got = bridge.photos("p1")
        self.assertIs(got["ok"], False, "an empty folder that answers is not an empty gallery")
        self.assertIs(got["dead"], True)
        self.assertTrue(got["error"])
        self.assertEqual(asked.count("mountAndWait"), 1, "mounted again once before giving up")

    def test_a_real_mount_is_read(self):
        with tempfile.TemporaryDirectory() as point:
            replies = {"mountPoint": [point], "getDirectories": [{point: ""}], "getMountError": [""]}
            with mock.patch.object(bridge.shutil, "which", return_value="/usr/bin/sshfs"), \
                 mock.patch.object(bridge, "bus", return_value=mock.Mock(call_sync=lambda *a: mock.Mock(unpack=lambda: (True,)))), \
                 mock.patch.object(bridge, "call", side_effect=lambda conn, path, iface, method, *rest: replies[method]), \
                 mock.patch.object(bridge, "state_dir", return_value=point), \
                 mock.patch.object(bridge, "is_mount_point", return_value=True), \
                 mock.patch.object(bridge, "mount_alive", return_value=True):
                got = bridge.photos("p1")
        self.assertIs(got["ok"], True)
        self.assertEqual(got["photos"], [])


class Remount(unittest.TestCase):
    """The auto-fix `remount` brings the storage back, and never reports a
    dead mount as mounted (#638)."""

    def fake(self, mounted_after, dead, mount_ok=True):
        """KDE Connect's sftp over D-Bus and the commands it is checked with:
        `dead` is whether the old sshfs is still there and not answering."""
        state = {"dead": dead, "mounted": False}
        ran = []

        def call(conn, path, iface, method, *rest):
            ran.append(method)
            if method == "mountAndWait":
                state["mounted"] = mount_ok and mounted_after and not state["dead"]
                return [mount_ok]
            return {"mountPoint": ["/run/user/1000/p1"], "unmount": [None]}[method]

        def run(argv, **kw):
            ran.append(argv[0] if argv[0] != "timeout" else argv[2])
            if argv[0] == "fusermount3":
                state["dead"] = False
                return mock.Mock(returncode=0)
            if argv[2] == "findmnt":
                return mock.Mock(returncode=0 if state["dead"] or state["mounted"] else 1)
            return mock.Mock(returncode=0 if state["mounted"] else 1)
        return call, run, ran

    def test_a_dead_mount_left_after_unmount_is_cleared_then_mounted(self):
        call, run, ran = self.fake(mounted_after=True, dead=True)
        with mock.patch.object(bridge, "call", side_effect=call):
            self.assertTrue(bridge.remount("p1", conn=object(), run=run))
        self.assertLess(ran.index("unmount"), ran.index("fusermount3"))
        self.assertLess(ran.index("fusermount3"), ran.index("mountAndWait"))

    def test_a_clean_unmount_needs_no_lazy_unmount(self):
        call, run, ran = self.fake(mounted_after=True, dead=False)
        with mock.patch.object(bridge, "call", side_effect=call):
            self.assertTrue(bridge.remount("p1", conn=object(), run=run))
        self.assertNotIn("fusermount3", ran)

    def test_mounted_by_kde_connect_but_dead_is_a_failure(self):
        call, run, ran = self.fake(mounted_after=False, dead=False)
        with mock.patch.object(bridge, "call", side_effect=call):
            self.assertFalse(bridge.remount("p1", conn=object(), run=run), "mountAndWait said true over nothing")

    def test_a_failed_mount_is_a_failure(self):
        call, run, ran = self.fake(mounted_after=True, dead=False, mount_ok=False)
        with mock.patch.object(bridge, "call", side_effect=call):
            self.assertFalse(bridge.remount("p1", conn=object(), run=run))

    def test_the_fix_says_so_when_it_did_not_mount(self):
        with mock.patch.object(bridge, "remount", return_value=False), \
             contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(bridge.device_fix("remount", "p1"), bridge.EXIT_FAILED)


class FeaturesFiles(unittest.TestCase):
    """KDE Connect keeps the last mount failure's text; `features` reports it
    only while the storage is not mounted (#638)."""

    def files(self, mounted):
        replies = {"loadedPlugins": [["kdeconnect_sftp"]], "isPluginEnabled": [True], "isMounted": [mounted],
                   "getMountError": ["an old failure"], "activeNotifications": [[]]}
        with mock.patch.object(bridge, "props", return_value={"supportedPlugins": ["kdeconnect_sftp"]}), \
             mock.patch.object(bridge, "call", side_effect=lambda conn, path, iface, method, *rest: replies[method]), \
             mock.patch.object(bridge, "device_network", return_value=None):
            return bridge.device_features("p1", conn=object())["files"]

    def test_mounted_says_no_old_error(self):
        self.assertEqual(self.files(True)["error"], "")

    def test_not_mounted_keeps_the_error(self):
        self.assertEqual(self.files(False)["error"], "an old failure")


class LastSeen(unittest.TestCase):
    """Where a paired device was last connected, kept for its away page."""

    def dev(self, reachable, address="192.168.1.20"):
        return {"id": "p1", "paired": True, "reachable": reachable, "links": ["LAN"], "addresses": [address]}

    def test_connected_then_away(self):
        seen = {}
        self.assertTrue(bridge.note_seen(seen, [self.dev(True)], 1000), "first sight is written")
        self.assertFalse(bridge.note_seen(seen, [self.dev(True)], 2000), "the same place a second later is not")
        self.assertEqual(seen["p1"]["at"], 2000, "but its time moves on in memory")
        self.assertTrue(bridge.note_seen(seen, [self.dev(False)], 3000), "leaving is written")
        snap = bridge.with_seen({"devices": [self.dev(False)]}, seen)
        self.assertEqual(snap["devices"][0]["lastSeen"], {"link": "LAN", "address": "192.168.1.20", "at": 2000})

    def test_a_connected_device_is_written_every_few_minutes(self):
        seen = {}
        bridge.note_seen(seen, [self.dev(True)], 0)
        self.assertFalse(bridge.note_seen(seen, [self.dev(True)], bridge.SEEN_SAVE_MS - 1))
        self.assertTrue(bridge.note_seen(seen, [self.dev(True)], bridge.SEEN_SAVE_MS))

    def test_a_new_address_is_written(self):
        seen = {}
        bridge.note_seen(seen, [self.dev(True)], 0)
        self.assertTrue(bridge.note_seen(seen, [self.dev(True, "10.0.0.5")], 10))

    def test_connected_or_unknown_carries_nothing(self):
        seen = {}
        bridge.note_seen(seen, [self.dev(True)], 0)
        self.assertIsNone(bridge.with_seen({"devices": [self.dev(True)]}, seen)["devices"][0]["lastSeen"])
        self.assertIsNone(bridge.with_seen({"devices": [dict(self.dev(False), id="other")]}, seen)["devices"][0]["lastSeen"])

    def test_a_stopped_daemon_says_whether_this_computer_was_set_up_before(self):
        seen = {}
        bridge.note_seen(seen, [self.dev(True)], 0)
        with mock.patch.object(bridge.shutil, "which", return_value="/usr/bin/kdeconnect-cli"):
            self.assertTrue(bridge.with_seen({"daemon": False, "devices": []}, seen)["setUp"])
            self.assertFalse(bridge.with_seen({"daemon": False, "devices": []}, {})["setUp"], "no device ever reached: the first run")
            self.assertNotIn("setUp", bridge.with_seen({"daemon": True, "devices": []}, seen))
        with mock.patch.object(bridge.shutil, "which", return_value=None):
            self.assertFalse(bridge.with_seen({"daemon": False, "devices": []}, seen)["setUp"], "not installed: the first run")

    def test_the_file_round_trips(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "last-seen.json")
            bridge.save_seen(path, {"p1": {"link": "LAN", "address": "192.168.1.20", "at": 5}})
            self.assertEqual(bridge.load_seen(path)["p1"]["at"], 5)
            self.assertEqual(bridge.load_seen(os.path.join(d, "missing.json")), {})


class Search(unittest.TestCase):
    """Look again: the daemon's discovery broadcast, and nothing else."""

    def test_search_asks_the_daemon_to_announce_itself(self):
        calls = []
        saved = (bridge.bus, bridge.call)
        bridge.bus = lambda: object()
        bridge.call = lambda conn, path, iface, method, *rest: calls.append((path, iface, method, rest))
        try:
            with contextlib.redirect_stdout(open(os.devnull, "w")):
                self.assertEqual(bridge.fix("search"), bridge.EXIT_OK)
        finally:
            bridge.bus, bridge.call = saved
        self.assertEqual(calls, [(bridge.ROOT, bridge.IFACE + ".daemon", "forceOnNetworkChange", ())])


class PhotoCacheAndSave(unittest.TestCase):
    """The last photo list shown at once, and a photo saved in Pictures."""

    def test_the_cached_list_keeps_photos_whose_thumbnail_is_here(self):
        with tempfile.TemporaryDirectory() as d:
            saved = bridge.state_dir
            bridge.state_dir = lambda: d
            try:
                cache = bridge.photos_cache("p1")
                thumb = os.path.join(cache, "t1.jpg")
                open(thumb, "w").close()
                bridge.save_received(os.path.join(cache, bridge.PHOTO_LIST),
                                     [{"name": "a.jpg", "thumb": thumb}, {"name": "b.jpg", "thumb": os.path.join(cache, "gone.jpg")}])
                got = bridge.cached_photos("p1")
                self.assertEqual([p["name"] for p in got["photos"]], ["a.jpg"])
                self.assertTrue(got["cached"])
                self.assertEqual(bridge.cached_photos("p2"), {"ok": False, "none": True})
            finally:
                bridge.state_dir = saved

    def test_a_saved_photo_keeps_its_date_and_is_saved_once(self):
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.object(bridge, "device_storage_root", lambda device_id: d):
            saved = bridge.pictures_dir
            bridge.pictures_dir = lambda: os.path.join(d, "Pictures")
            try:
                src = os.path.join(d, "IMG_1.jpg")
                open(src, "w").write("x")
                os.utime(src, (1000, 1000))
                with contextlib.redirect_stdout(open(os.devnull, "w")):
                    self.assertEqual(bridge.save_file("dev", src, "Pixel 8"), bridge.EXIT_OK)
                    self.assertEqual(bridge.save_file("dev", src, "Pixel 8"), bridge.EXIT_OK)
                folder = os.path.join(d, "Pictures", "Pixel 8")
                self.assertEqual(os.listdir(folder), ["IMG_1.jpg"], "the same file is not saved twice")
                self.assertEqual(os.path.getmtime(os.path.join(folder, "IMG_1.jpg")), 1000, "with its own date")
                open(src, "w").write("another")
                with contextlib.redirect_stdout(open(os.devnull, "w")):
                    bridge.save_file("dev", src, "Pixel 8")
                self.assertEqual(sorted(os.listdir(folder)), ["IMG_1 (2).jpg", "IMG_1.jpg"], "another file beside it")
            finally:
                bridge.pictures_dir = saved


def has_gdkpixbuf():
    try:
        import gi
        gi.require_version("GdkPixbuf", "2.0")
        from gi.repository import GdkPixbuf  # noqa: F401
        return True
    except (ImportError, ValueError):
        return False


def sandbox_works():
    if not (shutil.which("bwrap") and shutil.which("ffmpeg") and shutil.which("ffmpegthumbnailer")):
        return False
    return subprocess.run(["bwrap", "--unshare-all", "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib", "/lib",
                           "--symlink", "usr/lib64", "/lib64", "--", "/usr/bin/true"], capture_output=True).returncode == 0


class SandboxedThumbs(unittest.TestCase):
    """A file from the device is decoded only in a sandbox; what the shell
    loads is a JPEG written here from its pixels."""

    def test_the_sandbox_shows_only_the_one_file(self):
        args = bridge.sandbox_args(["/usr/bin/ffmpegthumbnailer"], {"/run/user/1/dev/v.mp4": "/in/video"}, "/c/work")
        self.assertEqual(args[0], "bwrap")
        for flag in ("--unshare-all", "--die-with-parent", "--new-session", "--clearenv"):
            self.assertIn(flag, args)
        binds = [args[i + 1] for i, a in enumerate(args) if a in ("--bind", "--ro-bind", "--ro-bind-try")]
        self.assertEqual(sorted(binds), sorted(["/usr", "/etc/ld.so.cache", "/run/user/1/dev/v.mp4", "/c/work"]),
                         "nothing of the user's but the file and the work folder")
        i = args.index("/run/user/1/dev/v.mp4")
        self.assertEqual(args[i - 1], "--ro-bind", "the file is read-only")

    def test_a_video_without_the_sandbox_gets_no_thumbnail(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "v.mp4")
            open(src, "w").write("x")
            saved = bridge.shutil.which
            bridge.shutil.which = lambda name: None
            try:
                self.assertFalse(bridge.make_thumb(src, os.path.join(d, "t.jpg"), video=True))
            finally:
                bridge.shutil.which = saved
            self.assertEqual(sorted(os.listdir(d)), ["v.mp4"], "nothing left behind")

    def test_a_photo_too_big_gets_none(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "big.jpg")
            open(src, "w").write("x" * 100)
            saved = bridge.THUMB_MAX_BYTES
            bridge.THUMB_MAX_BYTES = 10
            try:
                self.assertFalse(bridge.make_thumb(src, os.path.join(d, "t.jpg")))
            finally:
                bridge.THUMB_MAX_BYTES = saved

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_a_photo_becomes_a_new_square_jpeg(self):
        from gi.repository import GdkPixbuf
        with tempfile.TemporaryDirectory() as d:
            src, dst = os.path.join(d, "IMG.png"), os.path.join(d, "t.jpg")
            for alpha in (False, True):  # a PNG screenshot has alpha; JPEG has none
                pix = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, alpha, 8, 600, 300)
                pix.fill(0x3366ccff)
                pix.savev(src, "png", [], [])
                self.assertTrue(bridge.make_thumb(src, dst), "alpha %s" % alpha)
                self.assertEqual(open(dst, "rb").read(2), b"\xff\xd8", "a JPEG of ours")
                out = GdkPixbuf.Pixbuf.new_from_file(dst)
                self.assertEqual((out.get_width(), out.get_height()), (256, 256))

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_something_that_is_not_an_image_gets_none(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "IMG.jpg")
            open(src, "wb").write(b"\xff\xd8not really")
            self.assertFalse(bridge.make_thumb(src, os.path.join(d, "t.jpg")))
            self.assertFalse(os.path.exists(os.path.join(d, "t.jpg.part")))

    @unittest.skipUnless(has_gdkpixbuf() and sandbox_works(), "bwrap, ffmpeg, ffmpegthumbnailer")
    def test_a_video_frame_comes_out_of_the_sandbox(self):
        with tempfile.TemporaryDirectory() as d:
            src, dst = os.path.join(d, "VID.mp4"), os.path.join(d, "t.jpg")
            subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=duration=2:size=320x240:rate=10",
                            "-pix_fmt", "yuv420p", src], check=True)
            self.assertTrue(bridge.make_thumb(src, dst, video=True))
            self.assertEqual(open(dst, "rb").read(2), b"\xff\xd8")
            self.assertEqual(sorted(os.listdir(d)), ["VID.mp4", "t.jpg"], "the work folder is gone")


class SafeImages(unittest.TestCase):
    """Every other image from the device (icons, art, previews, received
    pictures) is shown only as a copy decoded in the sandbox."""

    def png(self, path, w, h, alpha=False):
        from gi.repository import GdkPixbuf
        pix = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, alpha, 8, w, h)
        pix.fill(0x3366cc80 if alpha else 0x3366ccff)
        pix.savev(path, "png", [], [])

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_a_copy_fits_its_box_and_keeps_alpha(self):
        from gi.repository import GdkPixbuf
        with tempfile.TemporaryDirectory() as d:
            src, dst = os.path.join(d, "icon.png"), os.path.join(d, "out.png")
            self.png(src, 400, 200, alpha=True)
            self.assertTrue(bridge.fit_image(src, dst, 96))
            out = GdkPixbuf.Pixbuf.new_from_file(dst)
            self.assertEqual((out.get_width(), out.get_height(), out.get_has_alpha()), (96, 48, True))

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_made_once_while_the_source_is_the_same(self):
        with tempfile.TemporaryDirectory() as d:
            src, folder = os.path.join(d, "art.png"), os.path.join(d, "safe")
            os.makedirs(folder)
            self.png(src, 300, 300)
            made = []
            saved = bridge.fit_image
            bridge.fit_image = lambda s_, dst, box: (made.append(dst), saved(s_, dst, box))[1]
            try:
                first = bridge.safe_image(src, 128, folder)
                self.assertEqual(bridge.safe_image(src, 128, folder), first)
            finally:
                bridge.fit_image = saved
            self.assertEqual(len(made), 1)
            self.assertTrue(first.startswith(folder) and first.endswith(".png"))

    def test_nothing_for_what_is_missing_too_big_or_not_an_image(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(bridge.safe_image(os.path.join(d, "none.png"), 96, d), "")
            big = os.path.join(d, "big.png")
            open(big, "w").write("x" * 100)
            saved = bridge.SAFE_SOURCE_MAX
            bridge.SAFE_SOURCE_MAX = 10
            try:
                self.assertEqual(bridge.safe_image(big, 96, d), "")
            finally:
                bridge.SAFE_SOURCE_MAX = saved
            if has_gdkpixbuf():
                bad = os.path.join(d, "bad.png")
                open(bad, "wb").write(b"\x89PNG not really")
                self.assertEqual(bridge.safe_image(bad, 96, d), "")

    def test_the_cache_drops_the_least_recently_used(self):
        with tempfile.TemporaryDirectory() as d:
            for i, name in enumerate(["a.png", "b.png", "c.png"]):
                p = os.path.join(d, name)
                open(p, "w").write("x" * 10)
                os.utime(p, (1000 + i, 1000 + i))
            bridge.trim_files(d, 25)
            self.assertEqual(sorted(os.listdir(d)), ["b.png", "c.png"])

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_a_picture_messages_preview_is_a_copy_not_the_bytes(self):
        import base64
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "p.png")
            self.png(src, 640, 480)
            reader = bridge.Sms.__new__(bridge.Sms)
            reader.thumbs = d
            entry = reader.attachment((7, "image/jpeg", base64.b64encode(open(src, "rb").read()).decode(), "u1"))
            self.assertTrue(entry["thumb"].startswith(os.path.join(d, "preview_")))
            self.assertNotEqual(open(entry["thumb"], "rb").read(), open(src, "rb").read(), "written here, not as it came")
            self.assertFalse([n for n in os.listdir(d) if n.endswith(".raw")], "the phone's bytes are gone")
            junk = reader.attachment((8, "image/jpeg", base64.b64encode(b"not an image").decode(), "u2"))
            self.assertEqual(junk["thumb"], "", "no preview: the view shows the attachment's kind")


class ImageCachesAreOwnFiles(unittest.TestCase):
    """A path an Image reads from a cache is a regular file the bridge wrote:
    a link at the name (to the device's own bytes) is never returned."""

    def link(self, folder, name, target):
        path = os.path.join(folder, name)
        os.symlink(target, path)
        return path

    def test_own_file(self):
        with tempfile.TemporaryDirectory() as d:
            real = os.path.join(d, "real")
            open(real, "wb").write(b"x")
            self.assertTrue(bridge.own_file(real))
            self.assertFalse(bridge.own_file(self.link(d, "link", real)))
            self.assertFalse(bridge.own_file(os.path.join(d, "missing")))
            self.assertFalse(bridge.own_file(d))

    def test_safe_copies_and_the_full_picture(self):
        with tempfile.TemporaryDirectory() as d:
            raw = os.path.join(d, "device-file")
            open(raw, "wb").write(b"#define a_width 8\n")
            st = os.stat(raw)
            folder = os.path.join(d, "safe")
            os.makedirs(folder)
            key = "%s|%d|%d|%d" % (raw, st.st_size, int(st.st_mtime), 128)
            dst = self.link(folder, bridge.hashlib.sha1(key.encode()).hexdigest()[:24] + ".png", raw)
            self.assertNotEqual(bridge.safe_image(raw, 128, folder=folder), dst)
            cache = os.path.join(d, "open")
            os.makedirs(cache)
            key = bridge.hashlib.sha1(("%s|%d|%d" % (raw, st.st_size, int(st.st_mtime))).encode()).hexdigest()[:16]
            os.makedirs(os.path.join(cache, key))
            target = self.link(os.path.join(cache, key), "device-file.jpg", raw)
            self.assertNotEqual(bridge.safe_full_picture(raw, cache=cache), target)

    def test_a_contact_photo(self):
        with tempfile.TemporaryDirectory() as d:
            raw = os.path.join(d, "device-file")
            data = b"#define a_width 8\n"
            open(raw, "wb").write(data)
            dst = self.link(d, bridge.hashlib.sha1(data).hexdigest()[:24] + ".png", raw)
            self.assertNotEqual(bridge.contact_photo("p1", data, folder=d), dst)

    def test_the_gallery_and_the_apps(self):
        with tempfile.TemporaryDirectory() as d:
            raw = os.path.join(d, "device-file")
            open(raw, "wb").write(b"#define a_width 8\n")
            thumb = self.link(d, "t.jpg", raw)
            saved = bridge.photos_cache
            bridge.photos_cache = lambda device_id: d
            try:
                bridge.save_received(os.path.join(d, bridge.PHOTO_LIST), [{"thumb": thumb, "path": raw}])
                self.assertEqual(bridge.cached_photos("p1"), {"ok": False, "none": True})
            finally:
                bridge.photos_cache = saved

    def test_a_previews_link_is_not_a_cached_preview(self):
        with tempfile.TemporaryDirectory() as d:
            raw = os.path.join(d, "device-file")
            open(raw, "wb").write(b"#define a_width 8\n")
            reader = bridge.Sms.__new__(bridge.Sms)
            reader.thumbs = d
            import base64
            path = self.link(d, "preview_1_u.png", raw)
            entry = reader.attachment((1, "image/png", base64.b64encode(b"not an image").decode(), "u"))
            self.assertNotEqual(entry["thumb"], path)
            self.assertFalse(os.path.islink(path))


class FetchedAttachments(unittest.TestCase):
    """A picture message's picture opens from a copy made in the sandbox,
    never as the phone's bytes; anything else opens as itself."""

    def reader(self, d):
        r = bridge.Sms.__new__(bridge.Sms)
        r.thumbs, r.file_mimes, r.requested = d, {}, set()
        r.links = os.path.join(d, "links")
        os.makedirs(r.links, exist_ok=True)
        r.sent = []
        r.out = r.sent.append
        return r

    def png(self, path):
        from gi.repository import GdkPixbuf
        pix = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, True, 8, 40, 30)
        pix.fill(0x3366cc80)
        pix.savev(path, "png", [], [])

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_a_picture_opens_as_a_copy_made_in_the_sandbox(self):
        from gi.repository import GdkPixbuf
        with tempfile.TemporaryDirectory() as d:
            saved = bridge.state_dir
            bridge.state_dir = lambda: os.path.join(d, "state")
            try:
                src = os.path.join(d, "PART_1_image")  # the daemon saves without an extension
                pix = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, True, 8, 300, 200)
                pix.fill(0x3366cc80)
                pix.savev(src, "png", [], [])
                r = self.reader(d)
                r.file_mimes["PART_1_image"] = "image/heic"
                r.requested.add("PART_1_image")
                ev = r.arrived(src, "PART_1_image")
                self.assertEqual(ev["ev"], "attachment")
                self.assertTrue(ev["path"].startswith(os.path.join(d, "state", "open")) and ev["path"].endswith(".jpg"))
                self.assertEqual(open(ev["path"], "rb").read(2), b"\xff\xd8", "a JPEG written here")
                out = GdkPixbuf.Pixbuf.new_from_file(ev["path"])
                self.assertEqual((out.get_width(), out.get_height()), (300, 200), "full size, never enlarged")
                r.requested.add("PART_1_image")
                self.assertEqual(r.arrived(src, "PART_1_image")["path"], ev["path"], "made once")
                open(src, "wb").write(b"\x89PNG not really")
                os.utime(src, (5000, 5000))
                r.requested.add("PART_1_image")
                bad = r.arrived(src, "PART_1_image")
                self.assertEqual(bad["ev"], "error", "not readable: not opened at all")
            finally:
                bridge.state_dir = saved

    def test_anything_else_opens_as_itself(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "PART_2_video")
            open(src, "w").write("x")
            r = self.reader(d)
            r.file_mimes["PART_2_video"] = "video/mp4"
            r.requested.add("PART_2_video")
            ev = r.arrived(src, "PART_2_video")
            self.assertEqual(ev["ev"], "attachment")
            self.assertEqual(ev["safe"], False)
            self.assertTrue(ev["path"].endswith(".mp4"), "under a name with its type")

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_an_attachment_nobody_asked_for_is_not_opened(self):
        with tempfile.TemporaryDirectory() as d:
            saved = bridge.state_dir
            bridge.state_dir = lambda: os.path.join(d, "state")
            try:
                src = os.path.join(d, "PART_9_other")
                self.png(src)
                r = self.reader(d)
                r.requested.add("PART_1_image")   # something else is pending
                self.assertIsNone(r.arrived(src, "PART_9_other"), "a name never asked for")
                r.path = "/dev"
                r.on_signal(None, None, "/dev", None, "attachmentReceived", bridge.GLib.Variant("(ss)", (src, "PART_9_other")))
                self.assertEqual(r.sent, [], "no event at all: nothing for the panel to open")
                self.assertFalse(os.path.exists(os.path.join(d, "state", "open")), "and no copy made")
                r.requested.add("PART_9_other")
                self.assertEqual(r.arrived(src, "PART_9_other")["ev"], "attachment")
                self.assertIsNone(r.arrived(src, "PART_9_other"), "one request, one opening")
            finally:
                bridge.state_dir = saved

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_a_picture_with_no_recorded_type_still_opens_in_the_sandbox(self):
        with tempfile.TemporaryDirectory() as d:
            saved = bridge.state_dir
            bridge.state_dir = lambda: os.path.join(d, "state")
            try:
                src = os.path.join(d, "PART_3_file")
                self.png(src)
                r = self.reader(d)
                r.requested.add("PART_3_file")   # asked for, the type unknown
                ev = r.arrived(src, "PART_3_file")
                self.assertEqual(ev["safe"], True)
                self.assertTrue(ev["path"].startswith(os.path.join(d, "state", "open")) and ev["path"].endswith(".jpg"))
                self.assertEqual(open(ev["path"], "rb").read(2), b"\xff\xd8", "a JPEG written here, not the phone's PNG")
                r.file_mimes["PART_4_file"] = "video/mp4"   # a type that lies
                r.requested.add("PART_4_file")
                lie = os.path.join(d, "PART_4_file")
                self.png(lie)
                self.assertEqual(r.arrived(lie, "PART_4_file")["safe"], True, "what it holds decides")
            finally:
                bridge.state_dir = saved

    def test_no_sandbox_no_picture(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "PART_5_file")
            open(src, "wb").write(b"\xff\xd8\xff\xe0" + b"\0" * 40)
            r = self.reader(d)
            r.requested.add("PART_5_file")
            saved = (bridge.state_dir, bridge.fit_image)
            bridge.state_dir = lambda: os.path.join(d, "state")
            bridge.fit_image = lambda *a, **k: False
            try:
                self.assertEqual(r.arrived(src, "PART_5_file")["ev"], "error")
            finally:
                bridge.state_dir, bridge.fit_image = saved


class OpenFromDevice(unittest.TestCase):
    """A file from the device opens from a local copy, kept while unchanged;
    the cache drops the oldest copies past its limit."""

    def setUp(self):
        # The copy runs here, where the test's replacements reach it; the
        # child itself is checked in StorageChild.
        patch = mock.patch.object(bridge, "storage_child", lambda args, **kw: bridge.storage_run(args))
        patch.start()
        self.addCleanup(patch.stop)
        # The device's mount is the temporary folder each test works in.
        mount = mock.patch.object(bridge, "device_storage_root", lambda device_id: tempfile.gettempdir())
        mount.start()
        self.addCleanup(mount.stop)


    def test_copied_once_and_again_when_changed(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "VID_1.mp4")
            open(src, "w").write("abc")
            os.utime(src, (1000, 1000))
            cache = os.path.join(d, "cache")
            os.makedirs(cache)
            first = bridge.local_copy(src, d, cache)
            self.assertEqual(os.path.basename(first), "VID_1.mp4", "under its own name")
            self.assertEqual(open(first).read(), "abc")
            self.assertEqual(os.path.getmtime(first), 1000)
            os.utime(first, (1000, 1000))
            open(first, "w").write("xyz")  # same size: taken as the same file
            os.utime(first, (1000, 1000))
            self.assertEqual(open(bridge.local_copy(src, d, cache)).read(), "xyz", "not copied again")
            open(src, "w").write("abcd")
            os.utime(src, (2000, 2000))
            self.assertEqual(open(bridge.local_copy(src, d, cache)).read(), "abcd", "copied again once it changed")

    def test_a_link_to_a_file_of_this_computer_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            outside = os.path.join(d, "outside.txt")
            open(outside, "w").write("not the device's")
            mount = os.path.join(d, "mount")
            os.makedirs(mount)
            link = os.path.join(mount, "VID_1.mp4")
            os.symlink(outside, link)
            cache = os.path.join(d, "cache")
            os.makedirs(cache)
            with self.assertRaises(OSError):
                bridge.local_copy(link, mount, cache)
            self.assertEqual(os.listdir(cache), [], "nothing written")

    def test_a_folder_that_leaves_the_mount_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            other = os.path.join(d, "elsewhere")
            os.makedirs(other)
            open(os.path.join(other, "a.mp4"), "w").write("x")
            mount = os.path.join(d, "mount")
            os.makedirs(mount)
            os.symlink(other, os.path.join(mount, "DCIM"))
            cache = os.path.join(d, "cache")
            os.makedirs(cache)
            with self.assertRaises(OSError):
                bridge.local_copy(os.path.join(mount, "DCIM", "a.mp4"), mount, cache)
            self.assertEqual(os.listdir(cache), [])

    def test_a_folder_swapped_for_a_link_after_the_check_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            other = os.path.join(d, "elsewhere")
            os.makedirs(other)
            open(os.path.join(other, "a.mp4"), "w").write("not the device's")
            mount = os.path.join(d, "mount")
            os.makedirs(os.path.join(mount, "DCIM"))
            open(os.path.join(mount, "DCIM", "a.mp4"), "w").write("the device's")
            cache = os.path.join(d, "cache")
            os.makedirs(cache)
            real = os.open

            def swap_then_open(path, *args, **kwargs):
                if path.endswith("a.mp4"):
                    os.rename(os.path.join(mount, "DCIM"), os.path.join(mount, "DCIM.old"))
                    os.symlink(other, os.path.join(mount, "DCIM"))
                return real(path, *args, **kwargs)
            bridge.os.open = swap_then_open
            try:
                with self.assertRaises(OSError) as raised:
                    bridge.local_copy(os.path.join(mount, "DCIM", "a.mp4"), mount, cache)
            finally:
                bridge.os.open = real
            self.assertEqual(raised.exception.errno, errno.EXDEV)
            self.assertEqual(os.listdir(cache), [], "nothing written")

    def test_a_file_larger_than_the_cache_allows_is_refused_before_copying(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "big.mp4")
            open(src, "wb").write(b"x" * 100)
            cache = os.path.join(d, "cache")
            os.makedirs(cache)
            with self.assertRaises(OSError):
                bridge.local_copy(src, d, cache, limit=99)
            self.assertEqual(os.listdir(cache), [], "nothing written")
            self.assertTrue(os.path.exists(bridge.local_copy(src, d, cache, limit=100)))

    def test_a_file_that_grows_while_copied_stops_at_the_limit(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "grows.mp4")
            open(src, "wb").write(b"x" * 10)
            cache = os.path.join(d, "cache")
            os.makedirs(cache)
            real = os.fstat

            def small(fd):
                st = real(fd)
                return os.stat_result((st.st_mode, st.st_ino, st.st_dev, st.st_nlink, st.st_uid, st.st_gid,
                                       5, st.st_atime, st.st_mtime, st.st_ctime))
            bridge.os.fstat = small
            try:
                with self.assertRaises(OSError):
                    bridge.local_copy(src, d, cache, limit=8)
            finally:
                bridge.os.fstat = real
            folder = [os.path.join(cache, f) for f in os.listdir(cache)]
            self.assertEqual([os.listdir(f) for f in folder], [[]], "no part file left")

    def test_a_pipe_is_not_a_file(self):
        with tempfile.TemporaryDirectory() as d:
            fifo = os.path.join(d, "pipe.mp4")
            os.mkfifo(fifo)
            cache = os.path.join(d, "cache")
            os.makedirs(cache)
            with self.assertRaises(OSError):
                bridge.local_copy(fifo, d, cache)

    def test_the_cache_drops_the_oldest(self):
        with tempfile.TemporaryDirectory() as d:
            cache = os.path.join(d, "cache")
            os.makedirs(cache)
            for i, name in enumerate(["a.mp4", "b.mp4", "c.mp4"]):
                src = os.path.join(d, name)
                open(src, "w").write("x" * 10)
                bridge.local_copy(src, d, cache, limit=25)
                folder = os.path.dirname(bridge.local_copy(src, d, cache, limit=25))
                os.utime(folder, (1000 + i, 1000 + i))
            bridge.trim_cache(cache, 25)
            left = sorted(f for folder in os.listdir(cache) for f in os.listdir(os.path.join(cache, folder)))
            self.assertEqual(left, ["b.mp4", "c.mp4"])

    def test_opening_with_local_opens_the_copy(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "VID_1.mp4")  # a picture goes the sandboxed way (OpenPicturesSafely)
            open(src, "w").write("x")
            saved = (bridge.state_dir, bridge.default_app)
            bridge.state_dir = lambda: os.path.join(d, "state")
            bridge.default_app = lambda path: object()
            ran = []
            try:
                self.assertEqual(bridge.open_file(src, launch=ran.append, local="dev"), bridge.EXIT_OK)
            finally:
                bridge.state_dir, bridge.default_app = saved
            self.assertEqual(ran[0][:4], ["uwsm-app", "--", "gio", "open"])
            self.assertTrue(ran[0][4].startswith(os.path.join(d, "state", "open")), "the copy, not the device's file")


class StorageChild(unittest.TestCase):
    """The device's storage is read only in a child that is given up when it
    stops answering (#536): a mount that stops answering mid-copy blocks its
    reader in the kernel, where no timeout reaches."""

    def child(self, code):
        return [sys.executable, "-c", code]

    def test_a_child_that_stops_answering_is_given_up(self):
        started = bridge.time.monotonic()
        with self.assertRaises(OSError) as raised:
            bridge.storage_child(["open", "/x/a.mp4"], stall=1, cmd=self.child(
                "import sys, time; print('+', flush=True); time.sleep(60)"))
        self.assertEqual(raised.exception.errno, errno.ETIMEDOUT)
        self.assertLess(bridge.time.monotonic() - started, 10, "given up, never waited on")

    def test_a_copy_that_keeps_moving_is_waited_for(self):
        code = ("import json, time\n"
                "for _ in range(8):\n    print('+', flush=True); time.sleep(0.3)\n"
                "print(json.dumps({'ok': True, 'path': '/cache/a.mp4'}))")
        self.assertEqual(bridge.storage_child(["open", "/x/a.mp4"], stall=1, cmd=self.child(code)), "/cache/a.mp4")

    def test_the_child_error_comes_back_as_its_own(self):
        code = "import json; print(json.dumps({'ok': False, 'errno': 2, 'error': 'gone'}))"
        with self.assertRaises(OSError) as raised:
            bridge.storage_child(["open", "/x/a.mp4"], cmd=self.child(code))
        self.assertEqual(raised.exception.errno, errno.ENOENT)

    def test_the_child_copies_and_saves(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "VID_1.mp4")
            open(src, "w").write("abc")
            pictures = os.path.join(d, "Pictures")
            os.makedirs(pictures)
            with mock.patch.dict(os.environ, {"XDG_CACHE_HOME": os.path.join(d, "cache")}):
                copy = bridge.storage_child(["open", d, src])
                self.assertTrue(copy.startswith(os.path.join(d, "cache")), "in the cache")
                self.assertEqual(open(copy).read(), "abc")
                saved = bridge.storage_child(["save", d, src, pictures])
                self.assertEqual(saved, os.path.join(pictures, "VID_1.mp4"))
                self.assertIsNone(bridge.storage_child(["save", d, src, pictures]), "saved once")

    def test_nothing_reads_the_storage_in_the_bridge_own_process(self):
        def reads(*args, **kwargs):
            raise AssertionError("the device's storage read in the bridge's own process")
        asked = []

        def stalled(args, **kwargs):
            asked.append(args[0])
            raise OSError(errno.ETIMEDOUT, "The device's storage does not answer")
        path = "/run/user/1/kdeconnect/dev/DCIM/a.mp4"
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.object(bridge, "open_in_storage", reads), \
                mock.patch.object(bridge, "local_copy", reads), \
                mock.patch.object(bridge, "save_copy", reads), \
                mock.patch.object(bridge, "device_storage_root", lambda device_id: "/run/user/1/kdeconnect/dev"), \
                mock.patch.object(bridge, "storage_child", stalled), \
                mock.patch.object(bridge, "pictures_dir", lambda: os.path.join(d, "Pictures")), \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(bridge.open_file(path, launch=reads, local="dev"), bridge.EXIT_FAILED)
            self.assertEqual(bridge.copy_file(path, local="dev", run=reads), bridge.EXIT_FAILED)
            self.assertEqual(bridge.save_file("dev", path, "Pixel 8"), bridge.EXIT_FAILED)
        self.assertEqual(asked, ["open", "open", "save"])

    def stalling_child(self, args):
        """The bridge's own storage child, its read of the device's file
        answering one chunk and then never again, as a mount that stops
        answering mid-copy does."""
        code = ("import importlib.machinery, importlib.util, sys, time\n"
                "loader = importlib.machinery.SourceFileLoader('b', %r)\n"
                "b = importlib.util.module_from_spec(importlib.util.spec_from_loader('b', loader))\n"
                "loader.exec_module(b)\n"
                "class Stalls:\n"
                "    def __init__(self, path, root): self.f, self.reads = open(path, 'rb'), 0\n"
                "    def fileno(self): return self.f.fileno()\n"
                "    def read(self, n):\n"
                "        self.reads += 1\n"
                "        if self.reads > 1: time.sleep(600)\n"
                "        return self.f.read(4)\n"
                "    def __enter__(self): return self\n"
                "    def __exit__(self, *exc): self.f.close()\n"
                "b.open_in_storage = Stalls\n"
                "sys.exit(b.storage_copy(sys.argv[1:]))\n") % os.path.abspath(BRIDGE)
        return [sys.executable, "-c", code] + list(args)

    def test_a_copy_killed_on_a_stall_leaves_nothing(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "IMG.jpg")
            open(src, "wb").write(b"x" * 100)
            pictures = os.path.join(d, "Pictures")
            os.makedirs(pictures)
            with mock.patch.dict(os.environ, {"XDG_CACHE_HOME": os.path.join(d, "cache")}):
                for args in (["save", d, src, pictures], ["open", d, src]):
                    with self.assertRaises(OSError, msg=args[0]) as raised:
                        bridge.storage_child(args, stall=1, cmd=self.stalling_child(args))
                    self.assertEqual(raised.exception.errno, errno.ETIMEDOUT)
                folder = bridge.storage_part(["open", d, src])
                self.assertEqual(os.listdir(pictures), [], "no part file left in Pictures")
                self.assertEqual(os.listdir(folder), [], "no part file left in the open cache")

    def test_only_the_writer_s_part_file_is_removed(self):
        with tempfile.TemporaryDirectory() as d:
            mine = os.path.join(d, ".IMG.jpg.abc.part")
            theirs = [os.path.join(d, "IMG.jpg"), os.path.join(d, "sub", ".a.part"), os.path.join(d, ".notes")]
            os.makedirs(os.path.join(d, "sub"))
            for path in [mine] + theirs:
                open(path, "w").write("x")
            out = "".join("part %s\n" % bridge.json.dumps(p) for p in [mine] + theirs + ["/etc/hostname"])
            bridge.remove_part(out.encode() + b"part {\n+\n", ["save", d, "/x/IMG.jpg", d])
            self.assertFalse(os.path.exists(mine))
            self.assertTrue(all(os.path.exists(p) for p in theirs))


class OpenPicturesSafely(unittest.TestCase):
    """A picture from the device (the gallery, a received one) opens as a
    copy decoded in the sandbox; anything else as itself."""

    def setUp(self):
        # The copy runs here, where the test's replacements reach it; the
        # child itself is checked in StorageChild.
        patch = mock.patch.object(bridge, "storage_child", lambda args, **kw: bridge.storage_run(args))
        patch.start()
        self.addCleanup(patch.stop)
        # The device's mount is the temporary folder each test works in.
        mount = mock.patch.object(bridge, "device_storage_root", lambda device_id: tempfile.gettempdir())
        mount.start()
        self.addCleanup(mount.stop)


    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_a_received_picture_opens_as_a_copy(self):
        from gi.repository import GdkPixbuf
        with tempfile.TemporaryDirectory() as d:
            saved = (bridge.state_dir, bridge.default_app)
            bridge.state_dir = lambda: os.path.join(d, "state")
            bridge.default_app = lambda path: object()
            ran = []
            try:
                src = os.path.join(d, "IMG_1.png")
                pix = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, False, 8, 40, 30)
                pix.fill(0x3366ccff)
                pix.savev(src, "png", [], [])
                self.assertEqual(bridge.open_file(src, launch=ran.append, from_device=True), bridge.EXIT_OK)
                opened = ran[0][4]
                self.assertTrue(opened.startswith(os.path.join(d, "state", "open")) and opened.endswith(".jpg"))
                notes = os.path.join(d, "notes.txt")
                open(notes, "w").write("x")
                bridge.open_file(notes, launch=ran.append, from_device=True)
                self.assertEqual(ran[1][4], notes, "not a picture: as itself")
                bad = os.path.join(d, "bad.jpg")
                open(bad, "wb").write(b"\xff\xd8 not really")
                with contextlib.redirect_stdout(open(os.devnull, "w")):
                    self.assertEqual(bridge.open_file(bad, launch=ran.append, from_device=True), bridge.EXIT_FAILED)
                self.assertEqual(len(ran), 2, "not readable: not opened")
            finally:
                bridge.state_dir, bridge.default_app = saved

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_a_picture_under_any_name_opens_as_a_copy(self):
        """The gate looks at what the file holds: no name (none, .bin, .txt)
        sends a picture around the sandbox."""
        from gi.repository import GdkPixbuf
        with tempfile.TemporaryDirectory() as d:
            saved = (bridge.state_dir, bridge.default_app, bridge.fit_image)
            bridge.state_dir = lambda: os.path.join(d, "state")
            bridge.default_app = lambda path: object()
            try:
                for name in ("PART_1_image", "x.bin", "x.txt"):
                    for flag in ({"from_device": True}, {"local": "dev"}):
                        src = os.path.join(d, name)
                        pix = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, False, 8, 40, 30)
                        pix.fill(0x3366ccff)
                        pix.savev(src, "png", [], [])
                        ran = []
                        self.assertEqual(bridge.open_file(src, launch=ran.append, **flag), bridge.EXIT_OK)
                        self.assertTrue(ran[0][4].startswith(os.path.join(d, "state", "open")) and ran[0][4].endswith(".jpg"),
                                        "%s %s: the sandboxed copy, not the device's file" % (name, flag))
                src = os.path.join(d, "no_sandbox")
                open(src, "wb").write(b"\xff\xd8\xff\xe0" + b"\0" * 40)
                bridge.fit_image = lambda *a, **k: False
                ran = []
                with contextlib.redirect_stdout(open(os.devnull, "w")):
                    code = bridge.open_file(src, launch=ran.append, from_device=True)
                self.assertEqual((code, ran), (bridge.EXIT_FAILED, []), "no sandbox: no picture, never the device's bytes")
            finally:
                bridge.state_dir, bridge.default_app, bridge.fit_image = saved

    def test_a_name_that_makes_gio_open_a_picture_goes_the_sandboxed_way(self):
        """GIO opens .svg, .svgz and .jp2 as pictures by their name, whatever
        the first bytes say; none of them reaches `gio open` unsandboxed."""
        prolog = b"<?xml version='1.0'?><!-- " + b"x" * 400 + b" --><svg xmlns='http://www.w3.org/2000/svg'/>"
        with tempfile.TemporaryDirectory() as d:
            saved = (bridge.state_dir, bridge.default_app, bridge.fit_image)
            bridge.state_dir = lambda: os.path.join(d, "state")
            bridge.default_app = lambda path: object()
            bridge.fit_image = lambda *a, **k: False
            try:
                for name, body in (("a.svg", prolog), ("a.svgz", b"\x1f\x8b\x08\x00 not really"),
                                   ("a.jp2", b"\0\0\0\x0cjP  \r\n\x87\n")):
                    src = os.path.join(d, name)
                    open(src, "wb").write(body)
                    self.assertTrue(bridge.looks_like_picture(src), name)
                    for flag in ({"from_device": True}, {"local": "dev"}):
                        ran = []
                        with contextlib.redirect_stdout(open(os.devnull, "w")):
                            code = bridge.open_file(src, launch=ran.append, **flag)
                        self.assertEqual((code, ran), (bridge.EXIT_FAILED, []), "%s %s: no sandbox, never the device's bytes" % (name, flag))
                notes = os.path.join(d, "notes.txt")
                open(notes, "w").write("plain text")
                self.assertFalse(bridge.looks_like_picture(notes))
            finally:
                bridge.state_dir, bridge.default_app, bridge.fit_image = saved

    def test_a_fetched_svg_under_another_type_does_not_reach_gio_unsandboxed(self):
        """The recorded type is the sender's: `application/svg` links the file
        as .svg, and the gate then treats it as the picture GIO opens."""
        prolog = b"<?xml version='1.0'?><!-- " + b"x" * 400 + b" --><svg xmlns='http://www.w3.org/2000/svg'/>"
        with tempfile.TemporaryDirectory() as d:
            saved = (bridge.state_dir, bridge.default_app, bridge.fit_image)
            bridge.state_dir = lambda: os.path.join(d, "state")
            bridge.default_app = lambda path: object()
            bridge.fit_image = lambda *a, **k: False
            try:
                r = bridge.Sms.__new__(bridge.Sms)
                r.thumbs, r.file_mimes, r.requested = d, {"PART_7_file": "application/svg"}, {"PART_7_file"}
                r.links = os.path.join(d, "links")
                os.makedirs(r.links)
                src = os.path.join(d, "PART_7_file")
                open(src, "wb").write(prolog)
                ev = r.arrived(src, "PART_7_file")
                self.assertEqual(ev["ev"], "attachment")
                ran = []
                with contextlib.redirect_stdout(open(os.devnull, "w")):
                    code = bridge.open_file(ev["path"], launch=ran.append, from_device=True)
                self.assertEqual((code, ran), (bridge.EXIT_FAILED, []))
            finally:
                bridge.state_dir, bridge.default_app, bridge.fit_image = saved

    def test_a_file_over_the_storage_link_is_read_from_its_copy(self):
        """What is sniffed is the file that is opened: the copy made here, not
        the device's file, which could change between two reads."""
        with tempfile.TemporaryDirectory() as d:
            saved = (bridge.state_dir, bridge.default_app, bridge.looks_like_picture)
            bridge.state_dir = lambda: os.path.join(d, "state")
            bridge.default_app = lambda path: object()
            sniffed = []
            bridge.looks_like_picture = lambda path: sniffed.append(path) or False
            try:
                src = os.path.join(d, "notes.txt")
                open(src, "w").write("plain text")
                ran = []
                self.assertEqual(bridge.open_file(src, launch=ran.append, local="dev"), bridge.EXIT_OK)
                self.assertEqual(sniffed, [ran[0][4]])
                self.assertTrue(sniffed[0].startswith(os.path.join(d, "state", "open")))
            finally:
                bridge.state_dir, bridge.default_app, bridge.looks_like_picture = saved


class CopyFileThroughTheGate(unittest.TestCase):
    """Copying a file from the device to the clipboard goes through the same
    gate as opening it: a copy here, what it holds decides, a picture leaves
    only as the sandbox's JPEG, anything else as a file here."""

    def setUp(self):
        # The copy runs here, where the test's replacements reach it; the
        # child itself is checked in StorageChild.
        patch = mock.patch.object(bridge, "storage_child", lambda args, **kw: bridge.storage_run(args))
        patch.start()
        self.addCleanup(patch.stop)
        # The device's mount is the temporary folder each test works in.
        mount = mock.patch.object(bridge, "device_storage_root", lambda device_id: tempfile.gettempdir())
        mount.start()
        self.addCleanup(mount.stop)


    SANDBOX_JPEG = b"\xff\xd8\xff\xe0 made in the sandbox"

    def setup_paths(self, d):
        saved = (bridge.state_dir, bridge.fit_image)
        bridge.state_dir = lambda: os.path.join(d, "state")

        def fit(src, dst, box, fmt="png"):
            open(dst, "wb").write(self.SANDBOX_JPEG)
            return True
        bridge.fit_image = fit
        return saved

    def runner(self, sent):
        def run(cmd, stdin=None, input=None, **kwargs):
            sent.append((cmd, stdin.read() if stdin else input))
        return run

    def copy(self, path, **flags):
        sent = []
        with contextlib.redirect_stdout(open(os.devnull, "w")):
            code = bridge.copy_file(path, run=self.runner(sent), **flags)
        return code, sent

    def test_a_picture_by_name_with_other_bytes_leaves_as_the_sandbox_copy(self):
        with tempfile.TemporaryDirectory() as d:
            saved = self.setup_paths(d)
            try:
                src = os.path.join(d, "IMG_1.png")
                open(src, "wb").write(b"II*\x00 not a png at all, a TIFF")
                code, sent = self.copy(src, local="dev")
                self.assertEqual(code, bridge.EXIT_OK)
                self.assertEqual(sent, [(["wl-copy", "--type", "image/jpeg"], self.SANDBOX_JPEG)],
                                 "the sandbox's JPEG, never the device's bytes")
            finally:
                bridge.state_dir, bridge.fit_image = saved

    def test_a_link_to_a_file_of_this_computer_copies_nothing(self):
        with tempfile.TemporaryDirectory() as d:
            saved = self.setup_paths(d)
            try:
                outside = os.path.join(d, "outside.txt")
                open(outside, "w").write("not the device's")
                link = os.path.join(d, "notes.txt")
                os.symlink(outside, link)
                code, sent = self.copy(link, local="dev")
                self.assertEqual((code, sent), (bridge.EXIT_FAILED, []))
                self.assertEqual(bridge.open_file(link, launch=lambda cmd: None, local="dev"), bridge.EXIT_FAILED)
            finally:
                bridge.state_dir, bridge.fit_image = saved

    def test_a_picture_that_does_not_decode_copies_nothing(self):
        with tempfile.TemporaryDirectory() as d:
            saved = self.setup_paths(d)
            bridge.fit_image = lambda *a, **k: False
            try:
                for name in ("a.jpg", "a.png", "a.webp", "a.svg", "no_extension"):
                    src = os.path.join(d, name)
                    open(src, "wb").write(b"\xff\xd8\xff\xe0" + b"\0" * 40)
                    code, sent = self.copy(src, local="dev")
                    self.assertEqual((code, sent), (bridge.EXIT_FAILED, []), name)
            finally:
                bridge.state_dir, bridge.fit_image = saved

    def test_a_file_that_is_not_a_picture_leaves_as_its_copy_here(self):
        with tempfile.TemporaryDirectory() as d:
            saved = self.setup_paths(d)
            try:
                src = os.path.join(d, "mount", "notes.txt")
                os.makedirs(os.path.dirname(src))
                open(src, "w").write("plain text")
                code, sent = self.copy(src, local="dev")
                self.assertEqual(code, bridge.EXIT_OK)
                self.assertEqual([c for c, _ in sent], [["wl-copy", "--type", "text/uri-list"]])
                uri = sent[0][1].decode().strip()
                self.assertTrue(uri.startswith("file://" + os.path.join(d, "state", "open")), uri)
                self.assertNotIn("mount", uri, "never a path on the storage link")
            finally:
                bridge.state_dir, bridge.fit_image = saved

    def test_the_gate_is_read_from_the_copy_not_the_source(self):
        with tempfile.TemporaryDirectory() as d:
            saved = self.setup_paths(d) + (bridge.looks_like_picture,)
            sniffed = []
            bridge.looks_like_picture = lambda path: sniffed.append(path) or False
            try:
                src = os.path.join(d, "a.txt")
                open(src, "w").write("x")
                self.copy(src, local="dev")
                self.assertEqual(len(sniffed), 1)
                self.assertTrue(sniffed[0].startswith(os.path.join(d, "state", "open")))
            finally:
                bridge.state_dir, bridge.fit_image, bridge.looks_like_picture = saved

    @unittest.skipUnless(has_gdkpixbuf(), "GdkPixbuf")
    def test_a_real_picture_under_another_name_is_decoded_in_the_sandbox(self):
        from gi.repository import GdkPixbuf
        with tempfile.TemporaryDirectory() as d:
            saved = (bridge.state_dir,)
            bridge.state_dir = lambda: os.path.join(d, "state")
            try:
                src = os.path.join(d, "IMG_2.webp")
                pix = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, False, 8, 40, 30)
                pix.fill(0x3366ccff)
                pix.savev(src, "png", [], [])
                code, sent = self.copy(src, local="dev")
                if code != bridge.EXIT_OK:
                    self.skipTest("no sandbox for pictures here")
                self.assertEqual(sent[0][0], ["wl-copy", "--type", "image/jpeg"])
                self.assertEqual(sent[0][1][:2], b"\xff\xd8")
                self.assertNotEqual(sent[0][1], open(src, "rb").read())
            finally:
                (bridge.state_dir,) = saved

    def test_a_missing_file_says_it_is_gone(self):
        code, sent = self.copy("/nonexistent/none.png", local="dev")
        self.assertEqual((code, sent), (bridge.EXIT_FAILED, []))


class ReceivedFolderWatch(unittest.TestCase):
    """The folders of received files are watched: a rename is followed, a
    delete or move-away goes at once; a watch the system refuses changes
    nothing (the 30 s existence check still works)."""

    def test_a_rename_is_followed(self):
        entries = [{"path": "/d/a.pdf", "name": "a.pdf"}, {"path": "/d/b.txt", "name": "b.txt"}]
        self.assertTrue(bridge.rename_received(entries, "/d/a.pdf", "/d/report.pdf"))
        self.assertEqual(entries[0], {"path": "/d/report.pdf", "name": "report.pdf"})
        self.assertFalse(bridge.rename_received(entries, "/d/none", "/d/x"))
        self.assertFalse(bridge.rename_received(entries, "/d/b.txt", ""), "no new name: not a rename")

    def test_a_refused_watch_is_skipped_silently(self):
        def refuse(folder, callback):
            raise bridge.GLib.Error("Too many open files")
        watch = bridge.FolderWatch(lambda *a: None, make_monitor=refuse)
        with contextlib.redirect_stderr(open(os.devnull, "w")) as err:
            watch.sync({"/d"})
        self.assertEqual(watch.monitors, {})

    def test_watches_follow_the_folders_that_hold_listed_files(self):
        made, cancelled = [], []

        class Fake:
            def __init__(self, folder):
                self.folder = folder

            def cancel(self):
                cancelled.append(self.folder)

        def make(folder, callback):
            made.append(folder)
            return Fake(folder)

        watch = bridge.FolderWatch(lambda *a: None, make_monitor=make)
        watch.sync({"/a", "/b", ""})
        self.assertEqual(sorted(made), ["/a", "/b"], "one watch per folder; none for an empty path")
        watch.sync({"/b"})
        self.assertEqual(cancelled, ["/a"], "a folder no longer holding a listed file is let go")
        watch.sync({"/b"})
        self.assertEqual(sorted(made), ["/a", "/b"], "an existing watch is kept, not made again")

    def test_a_real_folder_reports_a_rename_and_a_delete(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "a.pdf")
            open(src, "w").close()
            events = []
            watch = bridge.FolderWatch(lambda kind, path, new: events.append((kind, os.path.basename(path), os.path.basename(new))))
            watch.sync({d})
            ctx = bridge.GLib.MainContext.default()

            def pump(until):
                deadline = bridge.GLib.get_monotonic_time() + 2000000
                while not until() and bridge.GLib.get_monotonic_time() < deadline:
                    ctx.iteration(False)

            os.rename(src, os.path.join(d, "report.pdf"))
            pump(lambda: any(e[0] == "renamed" for e in events))
            self.assertIn(("renamed", "a.pdf", "report.pdf"), events)
            os.remove(os.path.join(d, "report.pdf"))
            pump(lambda: any(e[0] == "gone" for e in events))
            self.assertIn(("gone", "report.pdf", ""), events)
            watch.sync(set())
            self.assertEqual(watch.monitors, {})


class OpenFile(unittest.TestCase):
    """A file opens in its app as the desktop sees it (GIO, following a
    type's parents), through uwsm-app; with no app, it is shown in Files."""

    def run_open(self, path, app):
        launched = []
        saved = bridge.default_app
        bridge.default_app = lambda p: app
        try:
            with contextlib.redirect_stdout(open(os.devnull, "w")), contextlib.redirect_stderr(open(os.devnull, "w")):
                code = bridge.open_file(path, launch=launched.append)
        finally:
            bridge.default_app = saved
        return code, launched

    def test_with_an_app_it_opens_through_uwsm(self):
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "a b#1.json")
            open(f, "w").close()
            code, launched = self.run_open(f, object())
            self.assertEqual(code, bridge.EXIT_OK)
            self.assertEqual(launched, [["uwsm-app", "--", "gio", "open", f]])

    def test_without_an_app_it_is_shown_in_files(self):
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "a b#1.xyz")
            open(f, "w").close()
            code, launched = self.run_open(f, None)
            self.assertEqual(code, bridge.EXIT_CANCELLED)
            self.assertEqual(launched[0][:4], ["uwsm-app", "--", "nautilus", "--select"])
            self.assertTrue(launched[0][4].endswith("/a%20b%231.xyz"), "each part encoded apart")

    def test_a_gone_file_opens_nothing(self):
        code, launched = self.run_open("/nowhere/at/all.pdf", object())
        self.assertEqual((code, launched), (bridge.EXIT_FAILED, []))

    def test_json_is_text_to_gio(self):
        self.assertTrue(bridge.Gio.content_type_is_a("application/json", "text/plain"),
                        "why GIO finds a text editor for JSON where xdg-open finds nothing")


class Screen(unittest.TestCase):
    """The device's screen and apps over adb: reading adb's and scrcpy's
    output, finding the device, and what runs. Nothing reaches a device."""

    PHONE = {"id": "p1", "name": "Pixel 8", "addresses": ["192.168.1.20"]}

    def setUp(self):
        run = tempfile.mkdtemp()
        patch = mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": run})
        patch.start()
        self.addCleanup(patch.stop)
        self.addCleanup(shutil.rmtree, run, True)

    def test_a_close_with_no_watcher_removes_the_log(self):
        title = bridge.screen_title("Pixel 8")
        log = bridge.screen_log(title)
        for window in ({"address": "0xabc"}, None):
            with open(log, "w") as f:
                f.write("[server] INFO: DisplayMonitor: 1080x2400 [rotation=0] -> 2400x1080 [rotation=1]\n")
            ran = []
            with mock.patch.object(bridge, "screen_device", return_value=self.PHONE), \
                 mock.patch.object(bridge, "find_window", return_value=window), \
                 mock.patch.object(bridge.subprocess, "run", side_effect=lambda args, **kw: ran.append(args)):
                self.assertEqual(bridge.screen_close("p1"), bridge.EXIT_OK)
            self.assertFalse(os.path.exists(log), "the log goes with the window: %s" % window)
            self.assertEqual(len(ran), 1 if window else 0, "the window is closed only when there is one")
        with mock.patch.object(bridge, "screen_device", return_value=self.PHONE), \
             mock.patch.object(bridge, "find_window", return_value=None):
            self.assertEqual(bridge.screen_close("p1"), bridge.EXIT_OK, "no log, no window: still fine")

    def test_scrcpy_version(self):
        self.assertEqual(bridge.scrcpy_version("scrcpy 4.1 <https://github.com/Genymobile/scrcpy>"), (4, 1))
        self.assertEqual(bridge.scrcpy_version(""), ())

    def test_adb_devices(self):
        text = ("List of devices attached\n"
                "192.168.1.20:37099      device product:shiba model:Pixel_8 device:shiba transport_id:2\n"
                "0A1B2C3D               unauthorized usb:1-2 transport_id:3\n\n")
        self.assertEqual(bridge.parse_adb_devices(text), [
            {"serial": "192.168.1.20:37099", "state": "device", "usb": False, "model": "Pixel 8"},
            {"serial": "0A1B2C3D", "state": "unauthorized", "usb": True, "model": ""}])

    def test_scrcpy_apps_short_and_long_names(self):
        text = ("[server] INFO: List of apps:\n"
                " * Settings                       com.android.settings\n"
                " - Messages                       com.google.android.apps.messaging\n"
                " - A name of thirty characters or more\n"
                "                                  org.example.longname\n")
        self.assertEqual(bridge.parse_scrcpy_apps(text), [
            {"name": "Settings", "package": "com.android.settings", "system": True},
            {"name": "Messages", "package": "com.google.android.apps.messaging", "system": False},
            {"name": "A name of thirty characters or more", "package": "org.example.longname", "system": False}])

    def test_pairing_qr_is_androids_format(self):
        self.assertEqual(bridge.pairing_qr("sceny-abc", "pw"), "WIFI:T:ADB;S:sceny-abc;P:pw;;")

    def test_pairing_password_is_never_in_an_argument_list(self):
        runs = []

        def fake_run(args, **kwargs):
            runs.append((list(args), kwargs.get("input")))
            return subprocess.CompletedProcess(args, 0, "Successfully paired to 192.168.1.20:37099 [guid=adb-0A1B2C3D-xYz]\n", "")

        saved = (bridge.subprocess.run, bridge.screen_tools, bridge.mdns_services, bridge.screen_record)
        bridge.subprocess.run = fake_run
        bridge.screen_tools = lambda: {"ok": True}
        bridge.mdns_services = lambda: [{"name": n, "kind": "pairing", "host": "192.168.1.20", "port": 37099}
                                        for n in names]
        bridge.screen_record = lambda *a, **k: {}
        names = []
        events = []
        real_urandom = os.urandom
        try:
            bridge.os.urandom = lambda n: b"\x01" * n
            names.append("sceny-" + bridge.base64.b32encode(b"\x01" * 5).decode().lower().rstrip("="))
            password = bridge.base64.b32encode(b"\x01" * 10).decode().lower().rstrip("=")
            bridge.screen_pair("p1", wait=1, sleep=lambda s: None, emit=events.append)
        finally:
            bridge.os.urandom = real_urandom
            bridge.subprocess.run, bridge.screen_tools, bridge.mdns_services, bridge.screen_record = saved
        self.assertIn("paired", [e["ev"] for e in events])
        pair = [(args, text) for args, text in runs if args[:2] == ["adb", "pair"]]
        self.assertEqual(len(pair), 1)
        self.assertEqual(pair[0][1], password + "\n", "adb is given the code on stdin")
        qr = [(args, text) for args, text in runs if args[0] == "qrencode"]
        self.assertIn(password, qr[0][1], "qrencode is given the code on stdin")
        for args, _ in runs:
            self.assertFalse(any(password in a for a in args), "the password is on no command line: %r" % args)

    def test_wifi_matches_by_address(self):
        devices = [{"serial": "192.168.1.30:5555", "state": "device", "usb": False, "model": ""},
                   {"serial": "192.168.1.20:37099", "state": "device", "usb": False, "model": ""}]
        self.assertEqual(bridge.match_adb(self.PHONE, devices, []), ("192.168.1.20:37099", "wifi", "device"))

    def test_wifi_matches_an_mdns_serial_through_its_host(self):
        devices = [{"serial": "adb-0A1B2C3D-xYz._adb-tls-connect._tcp", "state": "device", "usb": False, "model": ""}]
        mdns = [{"name": "adb-0A1B2C3D-xYz", "kind": "connect", "host": "192.168.1.20", "port": 37099}]
        self.assertEqual(bridge.match_adb(self.PHONE, devices, mdns)[1], "wifi")

    def test_a_connected_device_is_found_without_browsing_the_network(self):
        devices = [{"serial": "192.168.1.30:5555", "state": "device", "usb": False, "model": ""},
                   {"serial": "192.168.1.20:41234", "state": "device", "usb": False, "model": ""}]
        self.assertEqual(bridge.fast_adb_match(self.PHONE, devices, "0A1B2C3D"), ("192.168.1.20:41234", "wifi", "device"),
                         "at its verified address: a new port is still it")
        self.assertEqual(bridge.fast_adb_match(self.PHONE, devices, ""), (None, "", ""), "never set up: the browse finds it")
        offline = [dict(devices[1], state="offline")]
        self.assertEqual(bridge.fast_adb_match(self.PHONE, offline, "0A1B2C3D"), (None, "", ""), "not connected: the browse")

    def test_usb_matches_by_name_and_another_device_does_not(self):
        devices = [{"serial": "0A1B2C3D", "state": "device", "usb": True, "model": "Pixel 7"}]
        self.assertEqual(bridge.match_adb(self.PHONE, devices, [], {"0A1B2C3D": "Pixel 8"}), ("0A1B2C3D", "usb", "device"))
        self.assertEqual(bridge.match_adb(self.PHONE, devices, [], {"0A1B2C3D": "Tablet"}), (None, "", ""))
        self.assertEqual(bridge.match_adb(self.PHONE, devices, [], {"0A1B2C3D": "Pixel 8"}, serial="FFFF"),
                         ("0A1B2C3D", "usb", "device"), "a remembered serial no entry has: still by its name")

    def test_the_devices_own_serial_from_mdns_and_pairing(self):
        self.assertEqual(bridge.serial_of_service("adb-0A1B2C3D-xYz"), "0A1B2C3D")
        self.assertEqual(bridge.serial_of_service("adb-0A1B2C3D-xYz._adb-tls-connect._tcp"), "0A1B2C3D")
        self.assertEqual(bridge.serial_of_service("sceny-abc"), "")
        self.assertEqual(bridge.paired_serial("Successfully paired to 192.168.1.20:41011 [guid=adb-0A1B2C3D-xYz]"), "0A1B2C3D")
        self.assertEqual(bridge.paired_serial("Failed: wrong password"), "")

    def test_a_wifi_entry_is_the_device_only_at_its_verified_address(self):
        """An identity anyone on the network can announce or answer (an mDNS
        name, getprop) is not the device: only KDE Connect's addresses are."""
        vpn = dict(self.PHONE, addresses=["100.70.1.2"], name="Galaxy")
        mdns = [{"name": "adb-0A1B2C3D-xYz", "kind": "connect", "host": "192.168.1.20", "port": 37099}]
        wifi = {"serial": "192.168.1.20:37099", "state": "device", "usb": False, "model": "SM S918W"}
        named = {"serial": "adb-0A1B2C3D-xYz._adb-tls-connect._tcp", "state": "device", "usb": False, "model": ""}
        usb = {"serial": "0A1B2C3D", "state": "device", "usb": True, "model": "SM S918W"}
        for serial in ("", "0A1B2C3D"):
            self.assertEqual(bridge.match_adb(vpn, [wifi, named], mdns, serial=serial), (None, "", ""),
                             "its serial, announced or answered, at an address KDE Connect did not verify")
        self.assertEqual(bridge.match_adb(vpn, [wifi, usb], mdns, serial="0A1B2C3D")[1], "usb", "the cable first")
        self.assertEqual(bridge.match_adb(vpn, [usb], [], serial="FFFF")[0], None, "another phone on the cable")
        here = dict(vpn, addresses=["100.70.1.2", "192.168.1.20"])
        moved = dict(wifi, serial="192.168.1.20:40001")
        self.assertEqual(bridge.match_adb(here, [moved], mdns, serial="0A1B2C3D")[0], "192.168.1.20:40001",
                         "a new port at the verified address is still it")
        self.assertEqual(bridge.match_adb(here, [named], mdns)[0], named["serial"], "an mDNS serial through its host")
        liar = mdns + [{"name": "adb-0A1B2C3D-xYz", "kind": "connect", "host": "192.0.2.66", "port": 37000}]
        self.assertEqual(bridge.match_adb(here, [named], liar), (None, "", ""),
                         "the same name announced from a foreign host too: adb may have resolved either")

    def test_hostile_announcements_get_no_adb_connect(self):
        """B1: the device's serial announced from a host KDE Connect never
        verified is not connected to, and a connected foreign host answering
        the right serial is not the device."""
        ran = []
        hostile = [{"name": "adb-0A1B2C3D-xYz", "kind": "connect", "host": "192.0.2.66", "port": 37000}]
        foreign = {"serial": "192.0.2.66:37000", "state": "device", "usb": False, "model": "Pixel_8"}
        saved = (bridge.mdns_services, bridge.adb, bridge.network_record, bridge.screen_record)
        bridge.mdns_services = lambda: hostile
        bridge.network_record = lambda *a, **k: {}
        bridge.screen_record = lambda *a, **k: {"port": "37000"}

        def adb(args, **kwargs):
            ran.append(args)
            return 0, "192.0.2.66:37000 device" if args[:1] == ["devices"] else "0A1B2C3D"
        bridge.adb = adb
        try:
            status = {}
            result = bridge.browse_adb_match(self.PHONE, [], "0A1B2C3D", status)
            self.assertIsNone(result[0])
            self.assertFalse(status["seen"])
            self.assertFalse([a for a in ran if a[:1] == ["connect"]], "no adb connect to the foreign host: %r" % ran)
            self.assertEqual(bridge.fast_adb_match(self.PHONE, [foreign], "0A1B2C3D"), (None, "", ""),
                             "connected already, and it answers the serial: not the device")
            ran.clear()
            ok = [dict(hostile[0], host="192.168.1.20", port=37099)]
            bridge.mdns_services = lambda: ok
            bridge.browse_adb_match(self.PHONE, [], "0A1B2C3D", {})
            self.assertEqual([a for a in ran if a[:1] == ["connect"]], [["connect", "192.168.1.20:37099"]])
        finally:
            bridge.mdns_services, bridge.adb, bridge.network_record, bridge.screen_record = saved

    def test_the_mesh_address_is_trusted_by_how_it_was_found(self):
        """B1: a mesh peer matched by name alone is not an adb address."""
        phone = dict(self.PHONE, addresses=["192.168.1.20"])
        saved = bridge.network_record
        try:
            for how, trusted in (("address", True), ("picked", True), ("name", False), ("", False)):
                bridge.network_record = lambda *a, how=how, **k: {"address": "100.64.0.9", "how": how}
                self.assertEqual("100.64.0.9" in bridge.trusted_addresses(phone), trusted, how)
            bridge.network_record = lambda *a, **k: {"address": "100.64.0.9"}
            self.assertEqual(bridge.trusted_addresses(dict(phone, addresses=["100.64.0.9"])), ["100.64.0.9"])
        finally:
            bridge.network_record = saved

    def test_docking_rule(self):
        self.assertEqual(bridge.title_regex("Pixel (8) · Screen"), "^Pixel \\(8\\) · Screen$")
        lua = bridge.dock_rule_lua("screen:p1:", "Pixel 8 · Screen", 0.4664, 35, True)
        for part in ('float = true', 'pin = true', 'tag = "+pop"', '"(monitor_h*0.7*0.4664)"', '"(monitor_w-monitor_h*0.7*0.4664-10)"', '"(45)"',
                     'match = { title = "^Pixel 8 · Screen$" }', 'old:set_enabled(false)'):
            self.assertIn(part, lua)
        tiled = bridge.dock_rule_lua("screen:p1:", "Pixel 8 · Screen", 0.4664, 35, False)
        self.assertIn("old:set_enabled(false)", tiled)
        self.assertNotIn("hl.window_rule", tiled, "tiled: the rule only ends")

    def test_an_open_window_is_brought_forward_not_opened_twice(self):
        saved = (bridge.screen_device, bridge.find_window, bridge.screen_status)
        launched = []
        bridge.screen_device = lambda i: {"id": i, "name": "Pixel 8"}
        bridge.find_window = lambda t: {"address": "0xabc", "title": t} if t == "Pixel 8 · Screen" else None
        bridge.screen_status = lambda i: self.fail("no status needed")
        try:
            with contextlib.redirect_stdout(open(os.devnull, "w")):
                self.assertEqual(bridge.screen_open("p1", launch=launched.append), bridge.EXIT_OK)
        finally:
            bridge.screen_device, bridge.find_window, bridge.screen_status = saved
        self.assertEqual(launched, [["true"]], "the window is focused by its address; nothing new runs")

    def test_a_hostile_title_is_one_literal_element_and_no_omarchy_launcher_gets_it(self):
        title = "a /tmp/x/* b'$(id)' \u00b7 Pixel 8"
        launched, calls = [], []
        saved = bridge.find_window, bridge.launch_detached, bridge.subprocess.Popen, bridge.subprocess.run
        bridge.find_window = lambda t: None
        bridge.launch_detached = launched.append
        bridge.subprocess.Popen = lambda cmd, *a, **k: calls.append(cmd)
        bridge.subprocess.run = lambda cmd, *a, **k: calls.append(cmd)
        try:
            bridge.launch_or_focus(title, ["uwsm-app", "--", "scrcpy", "--window-title", title])
            bridge.find_window = lambda t: {"address": "0xabc", "title": t}
            bridge.launch_or_focus(title, ["true"])
        finally:
            bridge.find_window, bridge.launch_detached, bridge.subprocess.Popen, bridge.subprocess.run = saved
        self.assertEqual(launched, [["uwsm-app", "--", "scrcpy", "--window-title", title]])
        self.assertEqual(calls, [["hyprctl", "dispatch", 'hl.dsp.focus({ window = "address:0xabc" })']])
        for cmd in launched + calls:
            self.assertFalse(any("launch-or-focus" in str(part) for part in cmd), "no evaluating Omarchy launcher")

    def test_the_bridge_never_calls_an_evaluating_omarchy_launcher(self):
        source = open(os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "bin", "kdeconnect-bridge")).read()
        code = [line for line in source.splitlines() if not line.lstrip().startswith("#")]
        self.assertEqual([line for line in code if re.search(r'"omarchy-launch-or-focus(-webapp)?"', line)], [])

    def test_a_package_name_is_checked_where_the_window_opens(self):
        saved = bridge.screen_device
        bridge.screen_device = lambda i: self.fail("a bad package stops first")
        try:
            for bad in ("x'; id", "--new-display", "a b.c", "com.\u0661.x", "nodots", "com..x"):
                with contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(bridge.screen_open("p1", bad), bridge.EXIT_FAILED, bad)
                    self.assertEqual(bridge.screen_sound("p1", "here", bad), bridge.EXIT_FAILED, bad)
        finally:
            bridge.screen_device = saved

    def test_the_display_as_it_is_now(self):
        self.assertEqual(bridge.parse_display("  init=1080x2316 450dpi cur=2316x1080 app=2148x1080"), (2316, 1080), "rotated")
        self.assertEqual(bridge.parse_display("", "Physical size: 1440x3088\nOverride size: 1080x2316"), (1080, 2316))
        self.assertEqual(bridge.parse_display("", ""), (0, 0))

    def test_any_device_fits_the_box(self):
        self.assertEqual(bridge.fit_display((1080, 2316), 1152, 1008), (470, 1008), "a phone meets the height")
        self.assertEqual(bridge.fit_display((2560, 1600), 1152, 1008), (1152, 720), "a tablet in landscape meets the width")
        w, h = bridge.fit_display((2176, 1812), 1152, 1008)
        self.assertTrue(w <= 1152 and h <= 1008 and abs(w / h - 2176 / 1812) < 0.01, "an open foldable keeps its shape")
        self.assertEqual(bridge.fit_display((0, 0), 1152, 1008)[1], 1008, "unknown: a phone's shape")

    def test_dock_geometry(self):
        mon = {"x": 2560, "y": 0, "width": 2560, "height": 1440, "scale": 1, "reserved": [0, 35, 0, 0]}
        self.assertEqual(bridge.dock_geometry(mon, (1080, 2316)), (470, 1008, 4640, 45))
        self.assertEqual(bridge.dock_geometry(mon, (1080, 2316), (1900, 40, 470, 1008)), (470, 1008, 4460, 40), "the panel's card")
        self.assertEqual(bridge.parse_rect("1900,40,470,1008"), (1900, 40, 470, 1008))
        self.assertIsNone(bridge.parse_rect("1,2,3"))

    TOP = {"barPos": "top", "screenW": 2560, "screenH": 1440, "barW": 2560, "barH": 35, "gap": 5, "margin": 5,
           "anchorX": 2200, "anchorY": 0, "anchorW": 40, "anchorH": 35}

    def test_dock_rect_matches_the_panels(self):
        """The same cases as Model.dockRect's test: the two must agree."""
        self.assertEqual(bridge.dock_rect(self.TOP, (1080, 2316)), (2220 - 235, 40, 470, 1008))
        self.assertEqual(bridge.dock_rect(self.TOP, (2560, 1600))[2:], (1152, 720))
        self.assertEqual(bridge.dock_rect(self.TOP, (2560, 1600))[0], 2560 - 1152 - 5)
        self.assertEqual(bridge.dock_rect(dict(self.TOP, barPos="bottom"), (1080, 2316))[1], 1440 - 35 - 1008 - 5)

    def test_a_moved_window_turns_in_place_in_the_devices_shape(self):
        mon = {"width": 2560, "height": 1440, "scale": 1, "reserved": [0, 35, 0, 0]}
        portrait, landscape = (1080, 2316), (2316, 1080)
        home = bridge.dock_rect(self.TOP, landscape)
        self.assertEqual(bridge.placement(self.TOP, home, landscape, portrait, mon), bridge.dock_rect(self.TOP, portrait),
                         "docked under the chip: docked again")
        # Made large in landscape, then turned upright: too tall for the
        # screen, so smaller, still the device's shape, and on the screen.
        big = (-171, 37, 2728, 1269)
        x, y, w, h = bridge.placement(self.TOP, big, landscape, portrait, mon)
        self.assertAlmostEqual(w / h, 1080 / 2316, delta=0.005)
        self.assertTrue(x >= 5 and y >= 35 + 5 and x + w <= 2560 - 5 and y + h <= 1440 - 5, (x, y, w, h))
        # Moved, not resized: the same size against the docked one, kept centred.
        moved = (800, 300) + home[2:]
        x, y, w, h = bridge.placement(self.TOP, moved, landscape, portrait, mon)
        self.assertEqual((w, h), bridge.dock_rect(self.TOP, portrait)[2:])
        self.assertEqual((x + w // 2, y + h // 2), (800 + home[2] // 2, min(300 + home[3] // 2, 1440 - 5 - h // 2)))

    def test_refit_puts_the_window_inside_the_cards_border(self):
        mons = [{"id": 1, "x": 2560, "y": 0}]
        card = bridge.dock_rect(self.TOP, (1080, 2316))
        x, y, w, h = card
        win = {"address": "0xabc", "monitor": 1, "at": [2560 + x + 2, y + 2], "size": [w - 4, h - 4]}
        self.assertEqual(bridge.refit(win, card, mons, 2), [], "already there, inside its 2 px border")
        self.assertEqual(bridge.resting(win, mons, 2), card)
        turned = bridge.dock_rect(self.TOP, (2316, 1080))
        moves = bridge.refit(win, turned, mons, 2)
        tx, ty, tw, th = turned
        self.assertEqual(moves, ['hl.dsp.window.resize({ window = "address:0xabc", x = %d, y = %d })' % (tw - 4, th - 4),
                                 'hl.dsp.window.move({ window = "address:0xabc", x = %d, y = %d })' % (2560 + tx + 2, ty + 2)])

    def test_scrcpy_says_the_display_changed_before_the_picture(self):
        line = "[server] VERBOSE: DisplayMonitor: 1080x2316 [rotation=0] -> 2316x1080 [rotation=1]"
        self.assertEqual(bridge.parse_display_change(line), ((1080, 2316, 0), (2316, 1080, 1)))
        self.assertIsNone(bridge.parse_display_change("[server] VERBOSE: DisplayMonitor: 1080x2316 [rotation=0] (unchanged)"))

    def test_same_shape_allows_a_rounded_side(self):
        self.assertTrue(bridge.same_shape((1080, 2316), (1088, 2320)))
        self.assertFalse(bridge.same_shape((1080, 2316), (2316, 1080)))

    def test_a_stale_lock_is_not_a_watcher(self):
        with tempfile.TemporaryDirectory() as d:
            lock = os.path.join(d, "w.pid")
            open(lock, "w").write(str(os.getpid()))   # alive, but this test is no watcher
            self.assertFalse(bridge.watch_running(lock))
            self.assertFalse(bridge.watch_running(os.path.join(d, "none.pid")))

    def test_a_stretched_grab_is_not_the_new_picture(self):
        def ppm(w, h, f):
            return (w, h, bytes(v for y in range(h) for x in range(w) for v in f(x / w, y / h)))
        portrait = ppm(20, 40, lambda u, v: (int(255 * u), int(255 * v), 40))
        stretched = ppm(40, 20, lambda u, v: (int(255 * u), int(255 * v), 40))
        turned = ppm(40, 20, lambda u, v: (int(255 * v), int(255 * u), 200))
        self.assertTrue(bridge.looks_stretched(portrait, stretched))
        self.assertFalse(bridge.looks_stretched(portrait, turned))
        self.assertFalse(bridge.looks_stretched(None, turned), "no old still: nothing to compare")

    def test_a_tile_takes_the_phones_width_from_either_side(self):
        def layout(inverted):
            state = {"w": 1261}
            calls = []
            def run(lua):
                dx = int(re.search(r"x = (-?\d+)", lua).group(1))
                calls.append(dx)
                state["w"] += -dx if inverted else dx   # the right-hand tile moves the other way
            return state, calls, run
        for inverted in (False, True):
            state, calls, run = layout(inverted)
            win = {"address": "0xabc", "title": "Pixel 8 · Screen", "size": [1261, 1381], "floating": False}
            look = lambda: {"size": [state["w"], 1381]}
            self.assertTrue(bridge.fit_tile(win, (1080, 2316), run=run, look=look, sleep=lambda s: None, monitor_width=2560))
            self.assertEqual(state["w"], round(1381 * 1080 / 2316), "inverted=%s" % inverted)
        alone = {"address": "0xabc", "title": "x", "size": [2536, 1381], "floating": False}
        self.assertFalse(bridge.fit_tile(alone, (1080, 2316), run=lambda lua: None, look=lambda: alone, sleep=lambda s: None, monitor_width=2560))
        state, calls, run = layout(False)
        turned = {"address": "0xabc", "title": "x", "size": [644, 1381], "floating": False}
        state["w"] = 644
        bridge.fit_tile(turned, (2316, 1080), run=run, look=lambda: {"size": [state["w"], 1381]}, sleep=lambda s: None, monitor_width=2560)
        self.assertEqual(state["w"], 1280, "landscape: back to half the monitor, never more")
        self.assertFalse(bridge.fit_tile(dict(alone, floating=True), (1080, 2316)), "docked: not a tile")

    def test_the_keys_are_this_machines(self):
        omarchy = [{"modmask": 64, "key": "F", "description": "Full screen", "dispatcher": "__lua", "arg": "27"},
                   {"modmask": 64, "key": "O", "description": "Pop window out (float & pin)", "dispatcher": "__lua", "arg": "39"}]
        self.assertEqual(bridge.bound_keys(omarchy), {"fullscreen": ["Super", "F"], "pop": ["Super", "O"]})
        rebound = [{"modmask": 72, "key": "p", "description": "", "dispatcher": "exec", "arg": "omarchy-hyprland-window-pop"},
                   {"modmask": 64, "key": "Return", "description": "", "dispatcher": "fullscreen", "arg": "0"}]
        self.assertEqual(bridge.bound_keys(rebound), {"pop": ["Super", "Alt", "P"], "fullscreen": ["Super", "Return"]})
        self.assertEqual(bridge.bound_keys([]), {}, "nothing bound: nothing told")

    def test_the_display_in_one_line(self):
        self.assertEqual(bridge.parse_display("cur=2316x1080\nSurfaceOrientation: 1"), (2316, 1080))

    def test_scrcpy_says_the_shape(self):
        self.assertEqual(bridge.parse_texture("INFO: Texture: 2316x1080"), (2316, 1080))
        self.assertIsNone(bridge.parse_texture("INFO: Renderer: opengl"))
        cmd = bridge.screen_command("S1", "Pixel 8 · Screen", log="/tmp/x y.log")
        self.assertEqual(cmd[:2] + cmd[4:6], ["uwsm-app", "--", "sh", "-c"])
        self.assertTrue(cmd[6].startswith('stdbuf -oL -eL "$0" "$@" 2>&1 | grep --line-buffered -E '), cmd[4])
        self.assertTrue(cmd[6].endswith(">>'/tmp/x y.log'"), "the log path is quoted")
        self.assertNotIn("exec", cmd[6])
        self.assertEqual(cmd[7:10], ["scrcpy", "--serial", "S1"])

    def test_turn_or_morph(self):
        self.assertEqual(bridge.turn_of((1080, 2316), (2316, 1080), 0, 1), ("turn", -90),
                         "rotation 1: the drawing turned clockwise, so the device turned counter-clockwise")
        self.assertEqual(bridge.turn_of((1080, 2316), (2316, 1080), 0, 3), ("turn", 90), "turned clockwise")
        self.assertEqual(bridge.turn_of((2316, 1080), (1080, 2316), 1, 0), ("turn", 90), "back upright: the other way")
        self.assertEqual(bridge.turn_of((1080, 2316), (1080, 2316), 0, 2), ("turn", 180), "upside down: a half turn in place")
        self.assertEqual(bridge.turn_of((1080, 2316), (2316, 1080)), ("turn", -90), "rotation unknown")
        self.assertEqual(bridge.turn_of((904, 2316), (1812, 2176)), ("morph", 0), "unfolded")
        self.assertEqual(bridge.turn_of((1812, 2176), (904, 2316)), ("morph", 0), "folded")

    def test_rule_at_the_cards_place(self):
        lua = bridge.dock_rule_lua("screen:p1:", "Pixel 8 · Screen", 0.47, 35, True, (1900, 40, 470, 1008))
        self.assertIn("size = { 470, 1008 }, move = { 1900, 40 }", lua)
        self.assertIn('animation = "popin 100%"', lua, "a fade in and out, no scaling")
        self.assertIn('tag = "-default-opacity"', lua, "opaque: out of Omarchy's default opacity")
        self.assertIn('opacity = "1 1"', lua)

    def test_the_screen_and_an_app(self):
        self.assertEqual(bridge.screen_command("S1", "Pixel 8 · Screen"),
                         ["uwsm-app", "--", "env", "ADB_SERVER_SOCKET=" + bridge.adb_server(),
                          "scrcpy", "--serial", "S1", "--window-title", "Pixel 8 · Screen"])
        self.assertEqual(bridge.screen_title("Pixel 8"), "Pixel 8 · Screen")
        self.assertEqual(bridge.screen_title("Pixel 8", "Messages"), "Messages · Pixel 8")
        app = bridge.screen_command("S1", "Messages · Pixel 8", "com.example.app", {"flex": True})
        self.assertIn("--new-display", app)
        self.assertIn("--start-app=com.example.app", app)
        self.assertIn("--flex-display", app)
        self.assertNotIn("--flex-display", bridge.screen_command("S1", "x", "com.example.app", {"flex": False}))

    def test_install_asks_for_the_packages_through_pkexec(self):
        ran = []
        saved = bridge.subprocess.run
        def fake(cmd, **kw):
            # Nothing installed yet; pacman would install the three.
            if cmd[:2] == ["pacman", "-Q"]:
                return subprocess.CompletedProcess(cmd, 1, "", "")
            if cmd[:2] == ["pacman", "-Sp"]:
                return subprocess.CompletedProcess(cmd, 0, "\n".join(p + " 1.0" for p in cmd[5:]), "")
            ran.append(cmd)
            return subprocess.CompletedProcess(cmd, 0, "", "")
        bridge.subprocess.run = fake
        try:
            with contextlib.redirect_stdout(open(os.devnull, "w")):
                shown = bridge.root_plan("screen")
                self.assertEqual(bridge.fix("screen", shown["hash"]), bridge.EXIT_OK)
        finally:
            bridge.subprocess.run = saved
        self.assertEqual(ran, [["/usr/bin/pkexec", "/usr/bin/env", "PATH=%s:/usr/bin:/bin" % bridge.OMARCHY_BIN,
                                os.path.join(bridge.OMARCHY_BIN, "omarchy-pkg-add"), "scrcpy", "android-tools", "android-udev"]],
                         "Omarchy's pkg add, as root, only what was shown; Avahi is Omarchy's already")

    def test_the_card_names_what_one_package_needs(self):
        saved = bridge.subprocess.run
        def fake(cmd, **kw):
            # Only android-udev is missing; pacman brings one more with it.
            if cmd[:2] == ["pacman", "-Q"]:
                return subprocess.CompletedProcess(cmd, 1 if cmd[2] == "android-udev" else 0, "", "")
            if cmd[:2] == ["pacman", "-Sp"]:
                return subprocess.CompletedProcess(cmd, 0, "android-udev 1.0\nlibexample 1.0", "")
            return subprocess.CompletedProcess(cmd, 0, "", "")
        bridge.subprocess.run = fake
        try:
            screen = bridge.root_plan("screen")
            ready = bridge.root_plan("ready", rules=[], ifaces=[], fw={"active": False})
        finally:
            bridge.subprocess.run = saved
        for plan in (screen, ready):
            self.assertIn("Those include what android-udev needs to run", plan["actions"])
        self.assertEqual(bridge.dependencies_line(["scrcpy", "android-udev"]),
                         "Those include what scrcpy, android-udev need to run")

    def start_daemon_with(self, unit_ok, running_after):
        ran, spawned = [], []
        saved = (bridge.subprocess.run, bridge.subprocess.Popen, bridge.daemon_running, bridge.bus, bridge.shutil.which, bridge.time.sleep, bridge.os.path.exists)
        up = [False]
        def fake_run(cmd, **kw):
            ran.append(cmd[2:])
            if cmd[2:] == ["start", bridge.DAEMON_UNIT] and unit_ok:
                up[0] = running_after
            return subprocess.CompletedProcess(cmd, 0 if (cmd[2] != "start" or unit_ok) else 5, "", "")
        def fake_popen(cmd, **kw):
            spawned.append(cmd)
            up[0] = running_after
        bridge.subprocess.run = fake_run
        bridge.subprocess.Popen = fake_popen
        bridge.daemon_running = lambda conn: up[0]
        bridge.bus = lambda: None
        bridge.shutil.which = lambda name: "/usr/bin/" + name
        bridge.time.sleep = lambda s: None
        bridge.os.path.exists = lambda path: path == "/usr/bin/kdeconnectd"
        try:
            with contextlib.redirect_stdout(open(os.devnull, "w")):
                code = bridge.fix("start")
        finally:
            (bridge.subprocess.run, bridge.subprocess.Popen, bridge.daemon_running, bridge.bus,
             bridge.shutil.which, bridge.time.sleep, bridge.os.path.exists) = saved
        return code, ran, spawned

    def test_start_reloads_the_user_manager_before_the_unit(self):
        code, ran, spawned = self.start_daemon_with(True, True)
        self.assertEqual(code, bridge.EXIT_OK)
        self.assertEqual(ran, [["daemon-reload"], ["start", bridge.DAEMON_UNIT]],
                         "the unit pacman just installed is unknown until the manager reloads")
        self.assertEqual(spawned, [])

    def test_start_falls_back_to_the_daemon_itself(self):
        code, ran, spawned = self.start_daemon_with(False, True)
        self.assertEqual(code, bridge.EXIT_OK)
        self.assertEqual(spawned, [["/usr/bin/kdeconnectd"]], "Arch ships it in /usr/bin, not /usr/lib")

    def test_start_fails_when_the_daemon_never_appears(self):
        code, ran, spawned = self.start_daemon_with(False, False)
        self.assertEqual(code, bridge.EXIT_FAILED)

    def restart_with(self, fake, osd=True):
        saved = (bridge.subprocess.run, os.environ.get(bridge.OSD_ENV))
        bridge.subprocess.run = fake
        if osd:
            os.environ[bridge.OSD_ENV] = "1"
        else:
            os.environ.pop(bridge.OSD_ENV, None)
        err = io.StringIO()
        try:
            with contextlib.redirect_stderr(err):
                code = bridge.fix("restart")
        finally:
            bridge.subprocess.run = saved[0]
            os.environ.pop(bridge.OSD_ENV, None)
            if saved[1] is not None:
                os.environ[bridge.OSD_ENV] = saved[1]
        return code, err.getvalue()

    def test_a_failed_restart_says_the_plugins_line(self):
        # The sandbox has no user bus: systemctl's words are the detail (#754).
        seen = {}
        def fake(cmd, **kw):
            seen.update(kw)
            return subprocess.CompletedProcess(cmd, 1, "", "Failed to connect to user scope bus via local transport: No such file or directory\n")
        code, said = self.restart_with(fake)
        self.assertEqual(code, bridge.EXIT_FAILED)
        self.assertTrue(seen.get("capture_output"), "systemctl inherits stderr, the toast, unless captured")
        self.assertEqual(said, "Could not restart KDE Connect" + bridge.DETAIL_MARK
                         + "Failed to connect to user scope bus via local transport: No such file or directory"
                         + bridge.OSD_MARK + "Could not restart KDE Connect\n")
        code, said = self.restart_with(fake, osd=False)
        self.assertEqual(said, "Could not restart KDE Connect (Failed to connect to user scope bus via local transport: No such file or directory)\n",
                         "at a command line the reason follows the line")

    def test_a_restart_that_hangs_says_the_plugins_line(self):
        def fake(cmd, **kw):
            raise subprocess.TimeoutExpired(cmd, 30)
        code, said = self.restart_with(fake)
        self.assertEqual(code, bridge.EXIT_FAILED)
        self.assertTrue(said.startswith("Could not restart KDE Connect" + bridge.DETAIL_MARK), said)

    def test_avahi_finds_the_device(self):
        text = ("+;wlan0;IPv4;adb-0A1B2C3D-xYz;_adb-tls-connect._tcp;local\n"
                "=;wlan0;IPv4;adb-0A1B2C3D-xYz;_adb-tls-connect._tcp;local;Pixel-8.local;192.168.1.20;37099;\n"
                "=;wlan0;IPv6;adb-0A1B2C3D-xYz;_adb-tls-connect._tcp;local;Pixel-8.local;fe80::1;37099;\n"
                "=;wlan0;IPv4;sceny-abc;_adb-tls-pairing._tcp;local;Pixel-8.local;192.168.1.20;41011;\n")
        self.assertEqual(bridge.parse_avahi(text), [
            {"name": "adb-0A1B2C3D-xYz", "kind": "connect", "host": "192.168.1.20", "port": 37099},
            {"name": "sceny-abc", "kind": "pairing", "host": "192.168.1.20", "port": 41011}])

    def test_the_record_survives(self):
        with tempfile.TemporaryDirectory() as d:
            saved = bridge.state_dir
            bridge.state_dir = lambda: d
            try:
                self.assertEqual(bridge.screen_record("p1"), {})
                bridge.screen_record("p1", {"paired": True, "at": 5})
                self.assertTrue(bridge.screen_record("p1")["paired"])
            finally:
                bridge.state_dir = saved


class SaveFolderIsOneFolderInPictures(unittest.TestCase):
    """The device names the folder Save writes into; the bridge makes it one
    plain folder in Pictures whatever the name."""

    def saved_where(self, device_name):
        with tempfile.TemporaryDirectory() as d:
            mount = os.path.join(d, "home", "mount")
            pictures = os.path.join(d, "home", "Pictures")
            os.makedirs(mount)
            src = os.path.join(mount, "a.jpg")
            open(src, "w").write("x")
            with mock.patch.object(bridge, "storage_child", lambda args, **kw: bridge.storage_run(args)), \
                    mock.patch.object(bridge, "device_storage_root", lambda device_id: mount), \
                    mock.patch.object(bridge, "pictures_dir", lambda: pictures), \
                    contextlib.redirect_stdout(io.StringIO()):
                code = bridge.save_file("dev", src, device_name)
            found = [os.path.relpath(os.path.join(top, f), d)
                     for top, _dirs, files in os.walk(d) for f in files if f == "a.jpg"]
            return code, sorted(found)

    def test_a_name_never_leaves_pictures(self):
        mount = os.path.join("home", "mount", "a.jpg")
        for name, folder in (("..", "Device"), (".", "Device"), (".hidden", "hidden"),
                             ("a/../..", "a_.._.."), ("../..", "_.."), ("..\\x", "_x"),
                             (" ..Pixel 8 ", "Pixel 8"), ("Pixel\n8\x1b", "Pixel8"), ("", "Device")):
            with self.subTest(name=name):
                self.assertEqual(self.saved_where(name),
                                 (bridge.EXIT_OK, sorted([mount, os.path.join("home", "Pictures", folder, "a.jpg")])))

    def test_a_folder_name_is_one_short_component(self):
        for name in ("..", ".", ".hidden", "a/../..", "\x00", "é" * 200, ". .", "‮.."):
            with self.subTest(name=name):
                folder = bridge.save_folder_name(name)
                self.assertNotIn("/", folder)
                self.assertFalse(folder.startswith("."))
                self.assertLessEqual(len(folder.encode("utf-8")), bridge.SAVE_FOLDER_MAX)
                self.assertTrue(folder)
        self.assertEqual(bridge.save_folder_name("Pixel 8"), "Pixel 8")


class SaveFileStaysOnTheMount(unittest.TestCase):
    """Saving a file from the device reads it as opening one does."""

    def setUp(self):
        # The copy runs here, where the test's replacements reach it; the
        # child itself is checked in StorageChild.
        patch = mock.patch.object(bridge, "storage_child", lambda args, **kw: bridge.storage_run(args))
        patch.start()
        self.addCleanup(patch.stop)
        # The device's mount is the temporary folder each test works in.
        mount = mock.patch.object(bridge, "device_storage_root", lambda device_id: tempfile.gettempdir())
        mount.start()
        self.addCleanup(mount.stop)


    def save(self, make, name="IMG_1.jpg"):
        with tempfile.TemporaryDirectory() as d:
            mount = os.path.join(d, "mount")
            os.makedirs(mount)
            outside = os.path.join(d, "outside.txt")
            open(outside, "w").write("not the device's")
            path = make(mount, outside, name)
            saved = bridge.pictures_dir, bridge.device_storage_root
            bridge.pictures_dir = lambda: os.path.join(d, "Pictures")
            bridge.device_storage_root = lambda device_id: mount
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    code = bridge.save_file("dev", path, "Pixel 8")
            finally:
                bridge.pictures_dir, bridge.device_storage_root = saved
            folder = os.path.join(d, "Pictures", "Pixel 8")
            return code, os.listdir(folder) if os.path.isdir(folder) else []

    def test_a_file_on_the_mount_is_saved(self):
        def make(mount, outside, name):
            path = os.path.join(mount, name)
            open(path, "w").write("x")
            return path
        self.assertEqual(self.save(make), (bridge.EXIT_OK, ["IMG_1.jpg"]))

    def test_a_link_to_a_file_outside_is_not_saved(self):
        def make(mount, outside, name):
            path = os.path.join(mount, name)
            os.symlink(outside, path)
            return path
        self.assertEqual(self.save(make), (bridge.EXIT_FAILED, []))

    def test_a_file_in_a_linked_folder_is_not_saved(self):
        def make(mount, outside, name):
            elsewhere = os.path.join(os.path.dirname(mount), "elsewhere")
            os.makedirs(elsewhere)
            open(os.path.join(elsewhere, name), "w").write("x")
            os.symlink(elsewhere, os.path.join(mount, "DCIM"))
            return os.path.join(mount, "DCIM", name)
        self.assertEqual(self.save(make), (bridge.EXIT_FAILED, []))

    def test_a_pipe_is_not_saved_and_does_not_block(self):
        def make(mount, outside, name):
            path = os.path.join(mount, name)
            os.mkfifo(path)
            return path
        self.assertEqual(self.save(make), (bridge.EXIT_FAILED, []))


class FailsPartWay:
    """A file from the device whose read fails after its first chunk, as a
    mount that stops answering mid-copy does."""

    def __init__(self, f):
        self.f, self.reads = f, 0

    def fileno(self):
        return self.f.fileno()

    def read(self, n):
        self.reads += 1
        if self.reads > 1:
            raise OSError(errno.EIO, "The device's storage does not answer")
        return self.f.read(min(n, 4))

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.f.close()


class BoundedCopy(unittest.TestCase):
    """Every copy out of the device's storage goes through one writer
    (#768): a byte limit checked while reading, a temporary file removed on
    any failure, the final name only once the copy is complete."""

    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.d)
        self.mount = os.path.join(self.d, "mount")
        self.out = os.path.join(self.d, "Pictures")
        os.makedirs(self.mount)
        os.makedirs(self.out)

    def device_file(self, body, name="VID_1.mp4"):
        path = os.path.join(self.mount, name)
        open(path, "wb").write(body)
        return path

    def lying_size(self, size):
        real = os.fstat

        def fstat(fd):
            st = real(fd)
            return os.stat_result((st.st_mode, st.st_ino, st.st_dev, st.st_nlink, st.st_uid, st.st_gid,
                                   size, st.st_atime, st.st_mtime, st.st_ctime))
        return mock.patch.object(bridge.os, "fstat", fstat)

    def test_a_save_over_the_limit_leaves_nothing(self):
        src = self.device_file(b"x" * 100)
        with self.assertRaises(OSError) as raised:
            bridge.save_copy(src, self.out, self.mount, limit=99)
        self.assertEqual(raised.exception.errno, errno.EFBIG)
        self.assertEqual(os.listdir(self.out), [])
        self.assertEqual(bridge.save_copy(src, self.out, self.mount, limit=100), os.path.join(self.out, "VID_1.mp4"))

    def test_a_save_that_grows_past_the_limit_while_read_leaves_nothing(self):
        src = self.device_file(b"x" * 100)
        with self.lying_size(5), self.assertRaises(OSError) as raised:
            bridge.save_copy(src, self.out, self.mount, limit=50)
        self.assertEqual(raised.exception.errno, errno.EFBIG)
        self.assertEqual(os.listdir(self.out), [], "refused while reading, not by the size the device gave")

    def test_a_save_whose_read_fails_part_way_leaves_nothing(self):
        src = self.device_file(b"x" * 100)
        opened = lambda path, root: FailsPartWay(open(path, "rb"))
        with mock.patch.object(bridge, "open_in_storage", opened), self.assertRaises(OSError):
            bridge.save_copy(src, self.out, self.mount)
        self.assertEqual(os.listdir(self.out), [], "no part file, and no file under the final name")
        self.assertEqual(bridge.save_copy(src, self.out, self.mount), os.path.join(self.out, "VID_1.mp4"),
                         "the next save takes the name, not name (2)")

    def test_an_open_whose_read_fails_part_way_leaves_nothing(self):
        src = self.device_file(b"x" * 100)
        cache = os.path.join(self.d, "cache")
        os.makedirs(cache)
        opened = lambda path, root: FailsPartWay(open(path, "rb"))
        with mock.patch.object(bridge, "open_in_storage", opened), self.assertRaises(OSError):
            bridge.local_copy(src, self.mount, cache)
        self.assertEqual([os.listdir(os.path.join(cache, f)) for f in os.listdir(cache)], [[]])

    def test_an_open_that_grows_past_the_limit_while_read_leaves_nothing(self):
        src = self.device_file(b"x" * 100)
        cache = os.path.join(self.d, "cache")
        os.makedirs(cache)
        with self.lying_size(5), self.assertRaises(OSError) as raised:
            bridge.local_copy(src, self.mount, cache, limit=50)
        self.assertEqual(raised.exception.errno, errno.EFBIG)
        self.assertEqual([os.listdir(os.path.join(cache, f)) for f in os.listdir(cache)], [[]])

    def test_a_save_never_goes_over_a_file_that_appeared_meanwhile(self):
        src = self.device_file(b"the device's")
        target = os.path.join(self.out, "VID_1.mp4")
        with open(src, "rb") as source:
            open(target, "w").write("the user's")
            with self.assertRaises(FileExistsError):
                bridge.copy_bounded(source, target, 100, replace=False)
        self.assertEqual(os.listdir(self.out), ["VID_1.mp4"])
        self.assertEqual(open(target).read(), "the user's")

    def test_a_saved_copy_has_the_umask_mode(self):
        src = self.device_file(b"x" * 10)
        os.chmod(src, 0o600)
        for mask in (0o022, 0o077, 0o002):
            with self.subTest(umask=oct(mask)), mock.patch.object(bridge, "process_umask", lambda: mask):
                target = bridge.save_copy(src, self.out, self.mount)
                self.assertEqual(stat.S_IMODE(os.stat(target).st_mode), 0o666 & ~mask)
                os.remove(target)

    def test_the_umask_is_read_and_left_as_it_was(self):
        old = os.umask(0o027)
        try:
            self.assertEqual(bridge.process_umask(), 0o027)
            self.assertEqual(os.umask(0o027), 0o027)
        finally:
            os.umask(old)

    def test_an_opened_copy_stays_private(self):
        src = self.device_file(b"x" * 10)
        cache = os.path.join(self.d, "cache")
        os.makedirs(cache)
        copy = bridge.local_copy(src, self.mount, cache)
        self.assertEqual(stat.S_IMODE(os.stat(copy).st_mode), 0o600)

    def test_the_save_limit_is_stated(self):
        self.assertEqual(bridge.SAVE_MAX, 4 << 30)


class StorageRoot(unittest.TestCase):
    """The root of a read of the device's storage is the device's own active
    mount, required, never found from the path being read (#768)."""

    def test_open_in_storage_needs_a_root(self):
        with tempfile.NamedTemporaryFile() as f:
            with self.assertRaises(TypeError):
                bridge.open_in_storage(f.name)
            for root in (None, "", "relative/mount"):
                with self.assertRaises(OSError, msg=repr(root)):
                    bridge.open_in_storage(f.name, root)

    def test_the_whole_computer_is_never_a_root(self):
        with tempfile.NamedTemporaryFile() as f:
            for root in ("/", "/.", "//", "/tmp/.."):
                with self.assertRaises(OSError, msg=root) as raised:
                    bridge.open_in_storage(f.name, root)
                self.assertEqual(raised.exception.errno, errno.EXDEV)

    def test_a_path_outside_the_root_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            mount = os.path.join(d, "mount")
            os.makedirs(mount)
            outside = os.path.join(d, "outside.txt")
            open(outside, "w").write("not the device's")
            for path in (outside, os.path.join(mount, "..", "outside.txt"), os.path.join(d, "mount2", "a")):
                with self.assertRaises(OSError, msg=path) as raised:
                    bridge.open_in_storage(path, mount)
                self.assertEqual(raised.exception.errno, errno.EXDEV)

    def conn(self, point=None, error=False):
        """A connection whose daemon answers `point` as the mount point."""
        conn = object()

        def call(c, path, iface, method, *rest):
            self.assertIs(c, conn)
            self.asked.append((path, iface, method))
            if error:
                raise bridge.GLib.Error("no such device")
            return (point,)
        self.asked = []
        patch = mock.patch.object(bridge, "call", call)
        patch.start()
        self.addCleanup(patch.stop)
        return conn

    def runs(self, ok):
        class Done:
            returncode = 0 if ok else 1
        return lambda cmd, **kw: Done()

    def test_the_root_is_the_device_s_own_mount(self):
        root = bridge.device_storage_root("dev1", self.conn("/run/user/1/dev1"), self.runs(True))
        self.assertEqual(root, "/run/user/1/dev1")
        self.assertEqual(self.asked, [(bridge.device_path("dev1") + "/sftp", bridge.IFACE + ".device.sftp", "mountPoint")])

    def test_no_active_mount_is_refused(self):
        cases = {"no device": ("", {"point": "/run/user/1/dev1"}, True),
                 "no such device": ("dev1", {"error": True}, True),
                 "no mount point": ("dev1", {"point": ""}, True),
                 "the root of the computer": ("dev1", {"point": "/"}, True),
                 "the root by another name": ("dev1", {"point": "/tmp/.."}, True),
                 "the root by two slashes": ("dev1", {"point": "//"}, True),
                 "a relative point": ("dev1", {"point": "run/dev1"}, True),
                 "not mounted or not answering": ("dev1", {"point": "/run/user/1/dev1"}, False)}
        for what, (device, daemon, mounted) in cases.items():
            with self.assertRaises(OSError, msg=what) as raised:
                bridge.device_storage_root(device, self.conn(**daemon), self.runs(mounted))
            self.assertEqual(raised.exception.errno, errno.ENODEV, what)

    def test_the_mount_is_never_touched_in_the_bridge_own_process(self):
        point = "/run/user/1/dev1"
        asked = []
        real_lstat, real_stat = os.lstat, os.stat

        def guard(real):
            def stat(path, *args, **kwargs):
                if os.fspath(path).startswith(point):
                    raise AssertionError("the mount point stat in the bridge's own process")
                return real(path, *args, **kwargs)
            return stat

        def run(cmd, **kw):
            asked.append(cmd)

            class Done:
                returncode = 0
            return Done()
        with mock.patch.object(bridge.os, "lstat", guard(real_lstat)), \
                mock.patch.object(bridge.os, "stat", guard(real_stat)):
            self.assertEqual(bridge.device_storage_root("dev1", self.conn(point), run), point)
        self.assertTrue(asked and all(cmd[:2] == ["timeout", "3"] for cmd in asked), "asked only in children")

    def test_every_verb_asks_the_device_for_its_root(self):
        asked = []

        def root(device_id):
            asked.append(device_id)
            raise OSError(errno.ENODEV, "The device's storage is not mounted")
        reads = mock.Mock(side_effect=AssertionError("read with no device mount"))
        with mock.patch.object(bridge, "device_storage_root", root), \
                mock.patch.object(bridge, "storage_child", reads), \
                mock.patch.object(bridge, "pictures_dir", lambda: tempfile.gettempdir()), \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(bridge.main(["save-file", "dev1", "/etc/hostname", "Pixel 8"]), bridge.EXIT_FAILED)
            self.assertEqual(bridge.main(["open-file", "/etc/hostname", "--local", "dev1"]), bridge.EXIT_FAILED)
            self.assertEqual(bridge.main(["copy-file", "/etc/hostname", "--local", "dev1"]), bridge.EXIT_FAILED)
            self.assertEqual(bridge.main(["open-file", "/etc/hostname", "--local"]), bridge.EXIT_FAILED)
            self.assertEqual(bridge.main(["copy-file", "/etc/hostname", "--local", "--from-device"]), bridge.EXIT_FAILED)
            self.assertEqual(bridge.main(["save-file", "/etc/hostname", "Pixel 8"]), bridge.EXIT_FAILED)
        self.assertEqual(asked, ["dev1"] * 3)
        reads.assert_not_called()

    def test_the_child_refuses_a_copy_without_a_root(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "a.mp4")
            open(src, "w").write("x")
            for args in (["open", src], ["save", src, d], ["open", "/", src], ["save", "", src, d]):
                with self.assertRaises(OSError, msg=args):
                    bridge.storage_run(args)

    def test_a_copy_without_a_root_is_refused(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "a.mp4")
            open(src, "w").write("x")
            out = os.path.join(d, "out")
            os.makedirs(out)
            for root in ("", "/", None):
                with self.assertRaises(OSError, msg=repr(root)):
                    bridge.local_copy(src, root, os.path.join(d, "cache"))
                with self.assertRaises(OSError, msg=repr(root)):
                    bridge.save_copy(src, out, root)
            self.assertEqual(os.listdir(out), [])

    def test_opening_copies_no_link_and_nothing_past_the_limit(self):
        with tempfile.TemporaryDirectory() as d:
            mount, cache = os.path.join(d, "mount"), os.path.join(d, "cache")
            os.makedirs(mount)
            os.makedirs(cache)
            outside = os.path.join(d, "outside.txt")
            open(outside, "w").write("not the device's")
            link = os.path.join(mount, "VID_1.mp4")
            os.symlink(outside, link)
            with self.assertRaises(OSError):
                bridge.local_copy(link, mount, cache)
            big = os.path.join(mount, "VID_2.mp4")
            open(big, "w").write("x" * 30)
            with self.assertRaises(OSError):
                bridge.local_copy(big, mount, cache, limit=25)
            self.assertEqual([f for folder in os.listdir(cache) for f in os.listdir(os.path.join(cache, folder))], [])


class StorageWritesGoThroughTheWriter(unittest.TestCase):
    """A lint (#768): what is read from the device's storage reaches this
    computer's disk only through `copy_bounded`. Each function that opens
    the storage (`open_in_storage`) gives it a root, writes nothing itself,
    and hands the open file to `copy_bounded` and nowhere else (its size
    through `os.fstat(source.fileno())` aside). `open_in_storage` is named
    only as that call, `with open_in_storage(path, root) as source` in a
    plain `def`: a reference held, passed or reached any other way (a
    lambda, an `async def`, an attribute, a string) could route around the
    writer."""

    WRITES = {"write", "writelines", "sendfile", "copy_file_range", "splice", "copyfileobj", "copyfile",
              "copy", "copy2", "link", "replace", "rename", "symlink", "truncate"}

    def problems(self, text, name="bin/kdeconnect-bridge"):
        tree = ast.parse(text)
        found = []
        direct = {id(item.context_expr.func) for fn in ast.walk(tree) if isinstance(fn, ast.FunctionDef)
                  for w in ast.walk(fn) if isinstance(w, ast.With) for item in w.items
                  if isinstance(item.context_expr, ast.Call) and isinstance(item.context_expr.func, ast.Name)
                  and item.context_expr.func.id == "open_in_storage"}
        for n in ast.walk(tree):
            named = (isinstance(n, ast.Name) and n.id == "open_in_storage") \
                or (isinstance(n, ast.Attribute) and n.attr == "open_in_storage") \
                or (isinstance(n, ast.Constant) and n.value == "open_in_storage") \
                or (isinstance(n, ast.alias) and "open_in_storage" in (n.name, n.asname)) \
                or (isinstance(n, ast.AsyncFunctionDef) and n.name == "open_in_storage")
            if named and id(n) not in direct:
                found.append("%s:%d open_in_storage named other than as `with open_in_storage(...) as`"
                             % (name, getattr(n, "lineno", 0)))
        for fn in ast.walk(tree):
            if not isinstance(fn, ast.FunctionDef):
                continue
            if fn.name == "open_in_storage":
                params = fn.args.args
                defaults = dict(zip([a.arg for a in params][-len(fn.args.defaults):], fn.args.defaults)) if fn.args.defaults else {}
                if "root" not in [a.arg for a in params] or "root" in defaults:
                    found.append("%s:%d open_in_storage must take a required root" % (name, fn.lineno))
                continue
            opens = [c for c in ast.walk(fn) if isinstance(c, ast.Call) and getattr(c.func, "id", "") == "open_in_storage"]
            if not opens:
                continue
            for c in opens:
                if len(c.args) < 2 and not any(k.arg == "root" for k in c.keywords):
                    found.append("%s:%d open_in_storage without a root" % (name, c.lineno))
            sources = {item.optional_vars.id for w in ast.walk(fn) if isinstance(w, ast.With)
                       for item in w.items if isinstance(item.optional_vars, ast.Name)
                       and isinstance(item.context_expr, ast.Call) and getattr(item.context_expr.func, "id", "") == "open_in_storage"}
            if len(sources) != len(opens):
                found.append("%s:%d %s opens the storage outside a `with ... as`" % (name, fn.lineno, fn.name))
            allowed = set()
            for c in ast.walk(fn):
                if not isinstance(c, ast.Call):
                    continue
                callee = c.func.id if isinstance(c.func, ast.Name) else c.func.attr if isinstance(c.func, ast.Attribute) else ""
                if callee == "copy_bounded" and c.args and isinstance(c.args[0], ast.Name):
                    allowed.add(id(c.args[0]))
                if callee == "fileno" and isinstance(c.func.value, ast.Name):
                    allowed.add(id(c.func.value))
                if callee in self.WRITES or (callee == "open" and isinstance(c.func, ast.Attribute)):
                    found.append("%s:%d %s writes (%s) beside the storage; only copy_bounded writes it" % (name, c.lineno, fn.name, callee))
                if callee == "open" and isinstance(c.func, ast.Name):
                    found.append("%s:%d %s opens a file beside the storage; only copy_bounded writes it" % (name, c.lineno, fn.name))
            for n in ast.walk(fn):
                if isinstance(n, ast.Name) and n.id in sources and isinstance(n.ctx, ast.Load) and id(n) not in allowed:
                    found.append("%s:%d %s uses the device's file (%s) other than through copy_bounded" % (name, n.lineno, fn.name, n.id))
        return found

    def test_the_bridge_writes_storage_data_only_through_the_writer(self):
        self.assertEqual(self.problems(open(BRIDGE).read()), [])

    def test_the_writer_is_used(self):
        text = open(BRIDGE).read()
        users = {fn.name for fn in ast.walk(ast.parse(text)) if isinstance(fn, ast.FunctionDef)
                 and any(isinstance(c, ast.Call) and getattr(c.func, "id", "") == "copy_bounded" for c in ast.walk(fn))}
        self.assertEqual(users, {"save_copy", "local_copy"})

    def test_the_lint_sees_each_way_around_the_writer(self):
        cases = {
            "the old save": "def save_copy(path, folder):\n    with open_in_storage(path, r) as source:\n        with open(t, 'xb') as out:\n            out.write(source.read())\n",
            "no root": "def a(path):\n    with open_in_storage(path) as source:\n        return copy_bounded(source, t, 1)\n",
            "a default root": "def open_in_storage(path, root=None):\n    pass\n",
            "a copy beside it": "def a(path):\n    with open_in_storage(path, r) as source:\n        shutil.copyfileobj(source, out)\n",
            "read and handed on": "def a(path):\n    with open_in_storage(path, r) as source:\n        data = source.read()\n        return copy_bounded(source, t, 1)\n",
            "not in a with": "def a(path):\n    source = open_in_storage(path, r)\n    return copy_bounded(source, t, 1)\n",
            "a rename beside it": "def a(path):\n    with open_in_storage(path, r) as source:\n        copy_bounded(source, t, 1)\n        os.rename(t, u)\n",
            "held under another name": "def a(path):\n    f = open_in_storage\n    with f(path, r) as source:\n        source.read()\n",
            "passed on": "def a(path):\n    return helper(open_in_storage, path)\n",
            "in a lambda": "opened = lambda path: open_in_storage(path, r)\n",
            "in an async def": "async def a(path):\n    with open_in_storage(path, r) as source:\n        source.read()\n",
            "at module level": "with open_in_storage(p, r) as source:\n    data = source.read()\n",
            "as an attribute": "def a(path):\n    with bridge.open_in_storage(path, r) as source:\n        source.read()\n",
            "by its name": "def a(path):\n    with globals()['open_in_storage'](path, r) as source:\n        source.read()\n",
            "imported under another name": "from bridge import open_in_storage as o\n",
        }
        for what, text in cases.items():
            self.assertTrue(self.problems(text), what)
        self.assertEqual(self.problems("def a(path):\n    with open_in_storage(path, r) as source:\n"
                                       "        st = os.fstat(source.fileno())\n        return copy_bounded(source, t, 1)\n"), [])


class OwnAddressesStayTheUsers(unittest.TestCase):
    def test_an_address_the_user_had_is_not_recorded_as_the_plugins(self):
        self.assertEqual(bridge.given_address(["10.0.0.5"], "", "10.0.0.5"), "")

    def test_an_address_the_plugin_added_before_is_still_its_own(self):
        self.assertEqual(bridge.given_address(["10.0.0.5"], "10.0.0.5", "10.0.0.5"), "10.0.0.5")

    def test_a_new_address_is_the_plugins(self):
        self.assertEqual(bridge.given_address(["10.0.0.5"], "", "100.64.0.9"), "100.64.0.9")

    def test_no_address_records_nothing(self):
        self.assertEqual(bridge.given_address([], "", ""), "")


class Hardening(unittest.TestCase):
    def test_root_starts_from_the_absolute_pkexec(self):
        self.assertEqual(bridge.as_root(["/bin/true"])[0], "/usr/bin/pkexec")

    def test_a_number_that_is_not_finite_is_the_default(self):
        import struct
        for bits in (struct.unpack("<I", struct.pack("<f", float(v)))[0] for v in ("inf", "-inf", "nan")):
            self.assertEqual(bridge.num((bridge.T_FLOAT, bits, None), 7.0), 7.0)
        self.assertEqual(bridge.num((bridge.T_FLOAT, struct.unpack("<I", struct.pack("<f", 2.5))[0], None)), 2.5)

    def test_the_pairing_wait_ends_on_the_clock_not_on_the_sleeps(self):
        saved = bridge.subprocess.run, bridge.screen_tools, bridge.mdns_services, bridge.adb
        bridge.subprocess.run = lambda *a, **k: subprocess.CompletedProcess(a, 0, "", "")
        bridge.screen_tools = lambda: {"ok": True}
        bridge.mdns_services = lambda: []
        bridge.adb = lambda *a, **k: (0, "")
        ticks, naps, events = iter(range(0, 10000)), [], []
        try:
            code = bridge.screen_pair("p1", wait=30, sleep=naps.append, emit=events.append,
                                      clock=lambda: next(ticks))
        finally:
            bridge.subprocess.run, bridge.screen_tools, bridge.mdns_services, bridge.adb = saved
        self.assertEqual(code, bridge.EXIT_CANCELLED)
        self.assertLessEqual(len(naps), 31, "a sleep that returns at once cannot lengthen the wait")

    def pair_then_connect(self, taken_on):
        """screen_pair with a device that drops the first `taken_on - 1`
        connects in the TLS handshake (adb then does not list it), as a device
        does before it trusts the key it was just paired with."""
        saved = bridge.subprocess.run, bridge.screen_tools, bridge.mdns_services, bridge.adb, bridge.screen_record
        name = "sceny-" + bridge.base64.b32encode(b"\x01" * 5).decode().lower().rstrip("=")
        connects, held, events = [], [], []

        def fake_adb(args, **kwargs):
            if args[0] == "pair":
                return 0, "Successfully paired to 192.168.1.20:37099 [guid=adb-0A1B2C3D-xYz]\n"
            if args[0] == "connect":
                connects.append(args[1])
                if len(connects) >= taken_on:
                    held.append(args[1])
                return 0, "connected to %s\n" % args[1]
            if args[0] == "devices":
                return 0, "List of devices attached\n" + "".join("%s device\n" % s for s in held)
            return 0, ""

        bridge.subprocess.run = lambda *a, **k: subprocess.CompletedProcess(a, 0, "", "")
        bridge.screen_tools = lambda: {"ok": True}
        bridge.mdns_services = lambda: [{"name": name, "kind": "pairing", "host": "192.168.1.20", "port": 37099},
                                        {"name": "adb-0A1B2C3D-xYz", "kind": "connect", "host": "192.168.1.20", "port": 41234}]
        bridge.adb = fake_adb
        bridge.screen_record = lambda *a, **k: {}
        real_urandom, ticks = os.urandom, iter(range(0, 10000))
        try:
            bridge.os.urandom = lambda n: b"\x01" * n
            code = bridge.screen_pair("p1", wait=30, sleep=lambda s: None, emit=events.append,
                                      clock=lambda: next(ticks))
        finally:
            bridge.os.urandom = real_urandom
            bridge.subprocess.run, bridge.screen_tools, bridge.mdns_services, bridge.adb, bridge.screen_record = saved
        return code, [e["ev"] for e in events], connects

    def test_a_connect_the_device_drops_after_pairing_is_made_again(self):
        code, evs, connects = self.pair_then_connect(taken_on=2)
        self.assertEqual(code, bridge.EXIT_OK)
        self.assertEqual(evs[-2:], ["paired", "connected"])
        self.assertEqual(connects, ["192.168.1.20:41234"] * 2)

    def test_connected_only_when_adb_holds_the_device(self):
        code, evs, connects = self.pair_then_connect(taken_on=10 ** 6)
        self.assertEqual(code, bridge.EXIT_FAILED)
        self.assertEqual(evs[-2:], ["paired", "error"], "never connected: never said so")
        self.assertLessEqual(len(connects), bridge.CONNECT_WAIT_SEC + 1, "the wait ends on the clock")


class AskingThePhoneForEveryConversation(unittest.TestCase):
    def make(self, owner=":1.9"):
        sms = bridge.Sms.__new__(bridge.Sms)
        sms.device_id = "ask"
        sms.owner = owner
        sms.calls = []
        sms.call = lambda method, *a, **k: sms.calls.append(method)
        sms.daemon_owner = lambda: sms.owner
        cache = tempfile.TemporaryDirectory()
        self.addCleanup(cache.cleanup)
        saved = bridge.state_dir
        bridge.state_dir = lambda: cache.name
        self.addCleanup(setattr, bridge, "state_dir", saved)
        return sms

    def test_the_second_ask_within_the_window_is_not_made(self):
        sms = self.make()
        sms.ask_all_threads()
        sms.ask_all_threads()
        sms.ask_all_threads()
        self.assertEqual(sms.calls, ["requestAllConversationThreads"])

    def test_a_restarted_daemon_is_asked_again(self):
        sms = self.make()
        sms.ask_all_threads()
        sms.owner = ":1.10"
        sms.ask_all_threads()
        self.assertEqual(len(sms.calls), 2)

    def test_the_ask_is_made_again_after_the_window(self):
        self.make().ask_all_threads()
        bridge.sms_ask_done("ask", ":1.9", now=1000.0)
        self.assertFalse(bridge.sms_ask_due("ask", ":1.9", now=1000.0 + bridge.SMS_ASK_MIN_SEC - 1))
        self.assertTrue(bridge.sms_ask_due("ask", ":1.9", now=1000.0 + bridge.SMS_ASK_MIN_SEC))

    def test_each_device_has_its_own_window(self):
        a, b = self.make(), self.make()
        b.device_id = "other"
        a.ask_all_threads()
        b.ask_all_threads()
        self.assertEqual((len(a.calls), len(b.calls)), (1, 1))
