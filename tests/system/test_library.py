"""skyroom addmedia and privacy: the photo library and the contacts, which the runtime's own daemons keep, and what an app
is told about the types of files (docs/system.md)."""
import os
import re
import struct
import tempfile
import unittest
import zlib

from system import AppTest, skyroom_json

VCARD = "BEGIN:VCARD\r\nVERSION:3.0\r\nN:Novak;{0};;;\r\nFN:{0} Novak\r\nEND:VCARD\r\n"


def png(width, height):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = (b"\0" + b"\xff\0\0" * width) * height
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">2I5B", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


class Library(AppTest):
    def setUp(self):
        self.launch(arguments=("-show", "library"))
        for service in "contacts", "photos", "photos-add":
            self.do("privacy", "reset", service)
        self.events()
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = directory.name

    def file(self, name, content):
        path = os.path.join(self.directory, name)
        with open(path, "wb") as f:
            f.write(content)
        return path

    def tell(self, button, last, seconds=20):
        """what the app says once the button is tapped, up to a line that starts with `last`"""
        self.tap(button)
        got = []
        def done():
            got.extend(self.events())
            return any(line.startswith(last) for line in got)
        self.wait_until(done, seconds)
        return got

    def photos(self):
        said = self.tell("Photos", "photos: ", 60)   # the first one in a profile has assetsd make the library
        count = int(re.search(r"photos: (\d+)", "\n".join(said))[1])
        if count:
            self.wait_until(lambda: "event: image: " in self.log().rpartition("event: photos: ")[2])
            self.events()
        return count

    def test_health(self):
        said = self.tell("Use Health", "health: ")   # it may not ask whether there is any
        self.assertEqual(said, ["health ask: true", "health save: true", "health read: true", "health birthday: true", "health: at once"])
        self.assertEqual(self.tell("Is there Health", "health "), ["health available: false"])
        self.assertEqual(self.log().count("SkyRoom has no Health"), 1)

    def test_contacts(self):
        status, added = skyroom_json("addmedia", self.app, self.file("two.vcf", (VCARD.format("Eva") + VCARD.format("Adam")).encode()))
        self.assertEqual((status, added), (0, {"contacts": 2, "photos": 0, "videos": 0}))
        said = self.tell("Contacts", "contacts: ")
        self.assertEqual(said[0], "contacts status 0")   # adding them wasn't the app's doing
        self.assertIn("Adam", said[1])
        self.assertIn("Eva", said[1])
        self.assertEqual(self.tell("Contacts", "contacts: ")[0], "contacts status 3")

    def test_revoked(self):
        self.do("privacy", "revoke", "contacts")
        self.do("privacy", "revoke", "photos")
        self.assertEqual(self.tell("Contacts", "no contacts"), ["contacts status 2", "no contacts: CNErrorDomain 100"])
        said = self.tell("Photos", "photos: ")
        self.assertEqual(said, ["photos status 2", "photos allowed 2", "photos: 0, videos: 0"])

    def test_photos(self):
        before = self.photos()
        self.assertEqual(skyroom_json("addmedia", self.app, self.file("a.png", png(30, 20)))[1]["photos"], 1)
        said = self.tell("Photos", "image: ")
        self.assertRegex(said[2], f"^photos: {before + 1}, ")
        self.assertIn("last: 30 x 20", said)
        self.assertEqual(said[-1], "image: loaded")
        self.tell("Save a photo", "saved")
        self.assertEqual(self.photos(), before + 2)

    def camera_roll(self):
        listing = ('objc.send(objc.send("NSFileManager", "defaultManager"), "subpathsAtPath:",'
                   ' objc.send(objc.send(objc.send("NSProcessInfo", "processInfo"), "environment"), "objectForKey:",'
                   ' "SIMULATOR_SHARED_RESOURCES_DIRECTORY") + "/Media/DCIM")')
        return self.eval(listing)

    def test_mistakes(self):
        before = self.camera_roll()
        self.assertIn("can't be read", self.do("addmedia", "/nowhere.jpg", status=1))
        self.assertIn("is no image, video or vCard", self.do("addmedia", self.file("a.txt", b"a"), status=1))
        self.assertIn("a.png wasn't added", self.do("addmedia", self.file("a.png", b"a"), status=1))
        self.assertIn("a.mov wasn't added", self.do("addmedia", self.file("a.mov", b"a"), status=1))
        self.assertEqual(self.camera_roll(), before, "the library would import it from there later")
        self.assertIn("a.vcf wasn't added", self.do("addmedia", self.file("a.vcf", b"a"), status=1))

    def test_types(self):
        self.assertEqual(self.tell("Types", "types: com.tabonx.skyroom"), [
            "types: public.jpeg image/jpeg image true audio false",
            "types: true",
            "types: com.adobe.pdf public.html true",
            "types: com.tabonx.skyroom.cake dyn.ah62d4rv4ge80655yrby0633rrbu1gppyrby1g true true",
            "types: nothing-has-this -",
            "types: com.canon.cr2-raw-image true",
            "old types: public.jpeg image/jpeg image true audio false",
            "old types: dyn.age80655yf31063k not.one",
            "old types: dyn.ah62d4r34ge80y6dh"])


if __name__ == "__main__":
    unittest.main()
