"""simrun intents and simrun intent: SystemTest's App Intents, performed as Shortcuts would (docs/system.md)."""
import json
import unittest

from system import AppTest, simrun_json


class Intents(AppTest):
    def setUp(self):
        self.launch()

    def perform(self, *args):
        return json.loads(self.do("intent", *args) or "null")

    def test_list(self):
        _, value = simrun_json("intents", self.app)
        intents = {i["name"]: i for i in value["intents"]}
        self.assertEqual(sorted(intents), ["BurnCake", "FindCakes", "OpenCakes", "OrderCake"])
        self.assertEqual(intents["OrderCake"]["title"], "Order Cake")
        self.assertEqual([(p["name"], p["type"], p["optional"]) for p in intents["OrderCake"]["parameters"]],
                         [("cake", "Cake", False), ("size", "small | large", False), ("name", "string", False),
                          ("gift", "bool", False), ("due", "date", True)])
        self.assertTrue(intents["OpenCakes"]["opensApp"])

    def test_perform(self):
        done = self.perform("OrderCake", "cake=opera", "size=large", "name=1984", "gift=true", "due=2026-01-02T10:00:00Z")
        self.assertEqual(done, {"value": "2026-01-02T10:00:00Z", "dialog": "One opera for 1984"})
        self.wait("ordered large opera of 6 for 1984, a gift")

    def test_defaults(self):
        self.assertEqual(self.perform("OrderCake", "cake=sponge", "size=small", "name=me"), {"dialog": "One sponge for me"})
        self.wait("ordered small sponge of 1 for me")

    def test_list_in_and_entities_out(self):
        self.assertEqual(self.perform("FindCakes", "layers=[1, 2]"), {"value": [{"type": "Cake", "id": "sponge", "layers": 1}]})
        self.assertEqual(self.perform("FindCakes", "layers=[]"), {"value": []})

    def test_script(self):
        script = "const [cake] = (await system.performIntent('FindCakes', { layers: [6] })).value;" \
                 "return (await system.performIntent('OrderCake', { cake, size: 'small', name: 'me' })).dialog"
        self.assertEqual(self.eval(script), "One opera for me")

    def test_opens_the_app(self):
        self.do("background")
        self.wait_until(self.suspended)
        self.perform("OpenCakes")
        self.wait("cakes opened")
        self.assertEqual(json.loads(self.eval("JSON.stringify(await system.state())"))["state"], "active")

    def test_refusals(self):
        order = ["cake=opera", "size=large", "name=me"]
        for args, why in [
            (["EatCake"], "no App Intent EatCake, only BurnCake, FindCakes, OpenCakes, OrderCake"),
            (["OrderCake", *order, "color=red"], "OrderCake has no parameter color"),
            (["OrderCake", *order[1:]], "it asks for the parameter cake"),
            (["OrderCake", "cake=lava", *order[1:]], "it asks for the parameter cake"),
            (["OrderCake", *order, "size=huge"], "huge isn't a value of size: small | large"),
            (["OrderCake", *order, "gift=1"], "1 isn't a value of gift: bool"),
            (["OrderCake", *order, "due=tomorrow"], "tomorrow isn't a value of due: date"),
            (["FindCakes", "layers=[\"one\"]"], "isn't a value of layers: [int]"),
            (["BurnCake"], "The intent failed: The cake is burnt"),
        ]:
            with self.subTest(args):
                self.assertIn(why, self.do("intent", *args, status=1))
        self.assertNotIn("ordered", self.log())


class NoIntents(AppTest):
    app = "SystemUIKit"

    def test_none(self):
        self.launch()
        self.assertIn("The app has no App Intents", self.do("intents", status=1))
        self.assertIn("The app has no App Intents", self.do("intent", "OrderCake", status=1))


if __name__ == "__main__":
    unittest.main()
