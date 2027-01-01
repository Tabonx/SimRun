"""Apple's own apps that need a daemon of the app's own (src/sim/simns/daemons.h)."""
import glob
import os
import unittest

from system import AppTest, skyroom


class Apple(AppTest):
    products = os.path.join(os.environ.get("SKYROOM_RUNTIME_ROOT", ""), "Applications")

    def open(self, app):
        self.app = app
        self.addCleanup(skyroom, "profiles", "delete", app, "apple")
        self.launch("-p", "apple")

    @unittest.skipIf(os.environ.get("RUNTIME_VERSION", "") < "27", "Wallet does without the daemon")
    def test_wallet(self):
        self.open("Passbook")
        data = f"{os.environ['SKYROOM_DATA']}/Containers/Data/Profiles/com.apple.Passbook/apple/Library/SkyRoom/Finance/*/Library/Finance"
        self.wait_until(lambda: glob.glob(f"{data}/finance_local.db"), 30)

    def test_messages(self):
        self.open("MobileSMS")
        self.eval("await app.getByText(/888/).first().click(); await app.getByRole('textbox').first().fill('Hello')")


if __name__ == "__main__":
    unittest.main()
