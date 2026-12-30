"""skyroom store: SystemTest's purchases, tested with Products.storekit (docs/system.md)."""
import glob
import os
import plistlib
import shutil
import tempfile
import time
import unittest

from system import AppTest, skyroom, skyroom_json

PRODUCTS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "Products.storekit")


class Purchases(AppTest):
    def setUp(self):
        self.launch(arguments=("-show", "store"))
        if skyroom_json("store", self.app)[0]:   # the tests before have left no file
            self.store("use", PRODUCTS)
            self.launch(arguments=("-show", "store"))   # one that ran before hears of purchases only after a while
        self.store("ask-to-buy", "off")
        self.store("fail", "off")
        self.store("clear")   # the next transaction is 0

    def store(self, *args):
        status, value = skyroom_json("store", self.app, *args)
        self.assertEqual(status, 0, value)
        return value

    def bought(self):
        return [t["product"] for t in self.store()["transactions"]]

    def owned(self):
        self.events()
        self.tap("List purchases")
        self.wait_until(lambda: any(line.startswith("owned:") for line in self.peek()))
        return [line for line in self.events() if line.startswith("owned:")][-1]

    def peek(self):
        return [line[7:] for line in self.log().splitlines() if line.startswith("event: ")][self.seen:]

    def test_products(self):
        self.assertEqual([(p["id"], p["type"], p["price"]) for p in self.store()["products"]],
                         [("coffee", "Consumable", "0.99"), ("pro", "NonConsumable", "7.99"), ("monthly", "RecurringSubscription", "1.99")])
        self.tap("List purchases")
        self.assertIn('products: ["coffee $0.99", "monthly $1.99", "pro $7.99"]', self.wait("owned: []"))

    def test_buying_in_the_app(self):
        self.tap("Buy pro")
        self.wait("bought pro in Xcode")
        self.assertEqual(self.bought(), ["pro"])
        self.assertIn("pro is bought already", self.do("store", "buy", "pro", status=1))
        self.assertIn("pro", self.do("store"))
        self.store("refund", "pro")
        self.wait("update pro revoked")
        self.assertEqual(self.owned(), "owned: []")
        self.assertIn("refunded", self.store()["transactions"][0])

    def test_buying_outside(self):
        self.store("buy", "monthly")
        self.wait("update monthly")
        self.assertEqual(self.owned(), 'owned: ["monthly"]')
        self.store("renew", "monthly")
        self.assertEqual(self.bought(), ["monthly", "monthly"])
        self.store("expire", "monthly")
        self.wait_until(lambda: self.owned() == "owned: []", 30, every=1)   # storekitd asks again after a while

    def test_launched_again_at_the_same_date(self):
        for _ in range(2):
            self.launch("--clock", "manual", "--date", "2031-05-06T07:08:00Z", arguments=("-show", "store"))
            start = time.time()
            self.store()
        self.assertLess(time.time() - start, 5, "StoreKit's check can't be seen, as it notes the same time")

    def test_asking_to_buy(self):
        self.store("ask-to-buy", "on")
        self.tap("Buy pro")
        self.wait("pro is pending")
        self.assertTrue(self.store()["transactions"][0]["pending"])
        self.store("approve", "pro")
        self.wait("update pro")
        self.tap("Buy coffee")
        self.wait("coffee is pending")
        self.store("decline", "coffee")
        self.assertIn("no transaction coffee that waits", self.do("store", "approve", "coffee", status=1))

    def test_failing(self):
        self.store("fail", "on")
        self.tap("Buy pro")
        self.wait("pro failed")
        self.tap("Restore purchases")
        self.wait("restore failed")
        self.store("fail", "cancel")
        self.tap("Buy pro")
        self.wait("pro cancelled")
        self.tap("Restore purchases")
        self.wait("restore cancelled")
        self.store("fail", "off")
        self.tap("Restore purchases")
        self.wait("restored")
        self.tap("Buy pro")
        self.wait("bought pro in Xcode")

    def test_the_app_transaction(self):
        self.tap("App transaction")
        self.wait("app 1, at first 1 of 1970-01-01T00:00:00Z in Xcode")   # what StoreKit testing in Xcode gives

    def test_a_new_launch(self):
        self.store("buy", "pro")
        self.launch(arguments=("-show", "store"))
        self.assertEqual(self.owned(), 'owned: ["pro"]')

    def test_off(self):
        self.store("off")
        self.assertIn("has no .storekit file", self.do("store", status=1))
        self.assertIn("has no .storekit file", self.do("store", "buy", "pro", status=1))
        self.tap("List purchases")
        self.assertIn("products: []", self.wait("owned: []"))
        self.store("use", PRODUCTS)
        self.tap("Buy pro")
        self.wait("bought pro in Xcode")

    def test_profiles(self):
        self.store("buy", "pro")
        self.launch("-p", "store-other", arguments=("-show", "store"))
        self.addCleanup(skyroom, "profiles", "delete", self.app, "store-other")
        self.assertIn("has no .storekit file", self.do("store", status=1))
        self.store("use", PRODUCTS)
        self.assertEqual(self.owned(), "owned: []")
        self.store("buy", "monthly")
        self.launch(arguments=("-show", "store"))
        self.assertEqual(self.bought(), ["pro"])
        self.assertEqual(self.owned(), 'owned: ["pro"]')

    def test_while_closed(self):
        self.tap("Buy pro")
        self.wait("bought pro in Xcode")
        self.assertEqual(skyroom("quit", self.app).returncode, 0)
        self.store("refund", "pro")
        self.assertEqual(self.store("buy", "monthly")["transactions"][1]["product"], "monthly")
        self.store("fail", "on")
        self.launch(arguments=("-show", "store"))
        self.tap("List purchases")
        self.wait('owned: ["monthly"]')
        self.tap("Buy pro")
        self.wait("pro failed")
        self.tap("Restore purchases")
        self.wait("restore failed")
        skyroom("quit", self.app)
        self.store("off")
        self.assertIn("has no .storekit file", self.do("store", status=1))
        self.assertIn("No app", skyroom("store", "NoSuchApp").stderr)

    def test_mistakes(self):
        self.assertIn("no product tea, only coffee, pro, monthly", self.do("store", "buy", "tea", status=1))
        self.assertIn("no transaction pro", self.do("store", "refund", "pro", status=1))
        self.assertIn("isn't a .storekit file", self.do("store", "use", __file__, status=1))
        self.assertIn("store can't sell", self.do("store", "sell", "pro", status=1))
        self.assertIn("is on, cancel or off", self.do("store", "fail", "maybe", status=1))
        self.assertIn("is on or off", self.do("store", "ask-to-buy", "cancel", status=1))
        self.assertIn("buy what?", self.do("store", "buy", status=2))

    def test_vendor(self):
        self.tap("Vendor")
        self.wait_until(self.peek)
        vendor = self.events()[-1]
        self.assertRegex(vendor, r"^vendor [0-9A-F-]{36}$")
        self.launch(arguments=("-show", "store"))
        self.tap("Vendor")
        self.wait(vendor)


if __name__ == "__main__":
    unittest.main()


SCHEME = """<Scheme><LaunchAction>
  <BuildableProductRunnable><BuildableReference BuildableName="{app}.app"/></BuildableProductRunnable>
  <StoreKitConfigurationFileReference identifier="../../Shop/{file}.storekit"/>
</LaunchAction></Scheme>"""


class SchemePurchases(AppTest):
    """An app in DerivedData whose scheme has a StoreKit file."""

    def setUp(self):
        folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, folder)
        derived, project = os.path.join(folder, "Derived"), os.path.join(folder, "Test.xcodeproj")
        built = self.products
        self.products = os.path.join(derived, "Build", "Products", "Debug-iphonesimulator")
        shutil.copytree(os.path.join(built, f"{self.app}.app"), os.path.join(self.products, f"{self.app}.app"), symlinks=True)
        with open(os.path.join(derived, "info.plist"), "wb") as f:
            plistlib.dump({"WorkspacePath": project}, f)
        schemes = os.path.join(project, "xcshareddata", "xcschemes")
        os.makedirs(schemes)
        self.scheme = os.path.join(schemes, f"{self.app}.xcscheme")
        for name, app, file in (("Another", "Another", "Missing"), ("A", self.app, "Missing"), (self.app, self.app, "Products")):
            with open(os.path.join(schemes, f"{name}.xcscheme"), "w") as f:
                f.write(SCHEME.format(app=app, file=file))
        self.file = os.path.join(folder, "Shop", "Products.storekit")
        os.mkdir(os.path.dirname(self.file))
        shutil.copy(PRODUCTS, self.file)
        self.addCleanup(skyroom, "profiles", "delete", self.app, "store-scheme")
        self.launch_again()

    def launch_again(self):
        self.launch("-p", "store-scheme", arguments=("-show", "store"))

    def price(self, price):
        with open(PRODUCTS) as f, open(self.file, "w") as edited:
            edited.write(f.read().replace("7.99", price))

    def listed(self):
        self.tap("List purchases")
        return next(line for line in self.wait("owned: []") if line.startswith("products:"))

    def test_buying_at_the_first_launch(self):
        self.tap("Buy pro")
        self.wait("bought pro in Xcode")

    def test_an_edited_file(self):
        self.assertIn("pro $7.99", self.listed())
        self.price("5.99")
        self.launch_again()
        self.assertIn("pro $5.99", self.listed())

    def test_store_has_the_last_word(self):
        self.do("store", "use", PRODUCTS)
        self.price("5.99")
        self.launch_again()
        self.assertIn("pro $7.99", self.listed())
        self.do("store", "off")
        self.launch_again()
        self.assertEqual(self.listed(), "products: []")

    def test_off_before_the_scheme_has_a_file(self):
        os.remove(self.file)
        skyroom("quit", self.app)
        skyroom("profiles", "delete", self.app, "store-scheme")
        self.launch_again()
        self.do("store", "off")
        self.price("5.99")
        self.launch_again()
        self.assertEqual(self.listed(), "products: []")

    def test_a_file_that_storekitd_refuses(self):
        for broken in ("{}", '{"products": 1}'):
            with open(self.file, "w") as f:
                f.write(broken)
            self.launch_again()
            self.price("5.99")
            self.launch_again()
            self.assertIn("pro $5.99", self.listed())

    def test_a_setup_that_was_interrupted(self):
        skyroom("quit", self.app)
        taken = glob.glob(f"{os.environ['SKYROOM_DATA']}/Containers/Data/Profiles/*/store-scheme/Library/SkyRoom/StoreKit/*/scheme")
        self.assertEqual(len(taken), 1)
        open(taken[0], "w").close()
        self.launch_again()
        self.assertIn("pro $7.99", self.listed())

    def test_a_scheme_without_a_file_any_more(self):
        os.remove(self.scheme)
        self.launch_again()
        self.assertEqual(self.listed(), "products: []")
