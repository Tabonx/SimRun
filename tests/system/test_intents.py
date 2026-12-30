"""skyroom intents and skyroom intent: SystemTest's App Intents, performed as Shortcuts would (docs/system.md)."""
import json
import unittest

from system import AppTest, skyroom_json


class Intents(AppTest):
    def setUp(self):
        self.share()

    def perform(self, *args):
        return json.loads(self.do("intent", *args) or "null")

    def test_list(self):
        _, value = skyroom_json("intents", self.app)
        intents = {i["name"]: i for i in value["intents"]}
        self.assertEqual(sorted(intents), ["BurnCake", "DecorateCake", "FindCakes", "OpenCakes", "OrderCake", "ServeCake"])
        self.assertEqual(intents["OrderCake"]["title"], "Order Cake")
        self.assertEqual([(p["name"], p["type"], p["optional"]) for p in intents["OrderCake"]["parameters"]],
                         [("cake", "Cake", False), ("size", "small | large", False), ("name", "string", False),
                          ("gift", "bool", False), ("due", "date", True)])
        self.assertEqual([p["type"] for p in intents["DecorateCake"]["parameters"]], ["Baker", "[Topping]", "Baker"])
        self.assertEqual(intents["ServeCake"]["parameters"], [{"name": "to", "type": "Baker | Topping", "optional": False}])
        self.assertTrue(intents["OpenCakes"]["opensApp"])

    def test_perform(self):
        done = self.perform("OrderCake", "cake=opera", "size=large", "name=1984", "gift=true", "due=2026-01-02T10:00:00Z")
        self.assertEqual(done, {"value": "2026-01-02T10:00:00Z", "dialog": "One opera for 1984"})
        self.wait("ordered large opera of 6 for 1984, a gift")

    def test_defaults(self):
        self.assertEqual(self.perform("OrderCake", "cake=sponge", "size=small", "name=me"), {"dialog": "One sponge for me"})
        self.wait("ordered small sponge of 1 for me")

    def test_list_in_and_entities_out(self):
        self.assertEqual(self.perform("FindCakes", "layers=[1, 2]"), 
                         {"value": [{"type": "Cake", "id": "sponge", "layers": 1, "display": {"title": "sponge"}}]})
        self.assertEqual(self.perform("FindCakes", "layers=[]"), {"value": []})

    def test_entity_by_text(self):
        eve = {"value": {"type": "Baker", "id": "3", "name": "Eve", "display": {"title": "Eve", "subtitle": "Olomouc"}}}
        self.assertEqual(self.perform("DecorateCake", "baker=Eve"), eve)   # its query searches
        self.wait("Eve puts [] on, helped by nobody")
        self.perform("DecorateCake", "baker=Praha", 'toppings=["cherry", "Sour"]', "helper=1")   # an id goes first; no search: by title
        self.wait('Adam Cook puts ["cherry", "sour cherry"] on, helped by Ada Baker')

    def test_entity_by_unclear_text(self):
        for args, why in [
            (["baker=Ada"], "Ada matches several for baker, give an id: 1 (Ada Baker, Brno); 2 (Adam Cook, Praha)"),
            (["baker=Zoe"], "Zoe is no id for baker and matches nothing, its picker shows: 1 (Ada Baker, Brno)"),
            (["baker=1", 'toppings=["nuts", "CHERRY"]'], "CHERRY matches several for toppings, give an id: cherry (Cherry topping); sour cherry (Sour Cherry topping)"),
            (["baker=1", "helper=9"], "9 is no id for helper"),
        ]:
            with self.subTest(args):
                self.assertIn(why, self.do("intent", "DecorateCake", *args, status=1))
        self.assertNotIn(" puts ", self.log())

    def test_union(self):
        self.assertIn("e matches several for to, give an id: 1 (Ada Baker, Brno); 3 (Eve, Olomouc); cherry (Cherry topping); sour cherry",
                      self.do("intent", "ServeCake", "to=e", status=1))
        if self.described()["runtime"] < "iOS 27":
            return   # a parameter may be a union since iOS 27
        self.perform("ServeCake", "to=Eve")
        self.wait_until(lambda: "served to baker(SystemTest.Baker(id: 3," in self.log())
        self.perform("ServeCake", "to=nuts")
        self.wait('served to topping(SystemTest.Topping(id: "nuts"))')

    def options(self, *args):
        return [tuple(o.get(key) for key in ("value", "title", "subtitle")) for o in json.loads(self.do("intent", "--json", *args))["options"]]

    def test_options(self):
        ada, adam = ("1", "Ada Baker", "Brno"), ("2", "Adam Cook", "Praha")
        cherry, sour, nuts = [(t, f"{t.title()} topping", None) for t in ("cherry", "sour cherry", "nuts")]
        self.assertEqual(self.options("DecorateCake", "--options", "baker"), [ada])
        self.assertEqual(self.options("DecorateCake", "--options", "baker=Ada"), [ada, adam])
        self.assertEqual(self.options("DecorateCake", "--options", "toppings"), [cherry, sour, nuts])
        self.assertEqual(self.options("DecorateCake", "--options", "toppings=cherry"), [cherry, sour])
        self.assertEqual(self.options("ServeCake", "--options", "to"), [ada, cherry, sour, nuts])
        self.assertEqual(self.options("OrderCake", "--options", "size"), [("small", "Small", None), ("large", "Large", None)])
        self.assertEqual(self.options("OrderCake", "--options", "cake"), [])
        self.assertIn("due has no picker: date", self.do("intent", "OrderCake", "--options", "due", status=1))
        self.assertIn("OrderCake has no parameter color", self.do("intent", "OrderCake", "--options", "color", status=1))
        self.assertEqual(self.eval("(await system.intentOptions('DecorateCake', 'baker', 'Adam')).map(o => o.value).join()"), "2")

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
            (["EatCake"], "no App Intent EatCake, only BurnCake, DecorateCake, FindCakes, OpenCakes, OrderCake, ServeCake"),
            (["OrderCake", *order, "color=red"], "OrderCake has no parameter color"),
            (["OrderCake", *order[1:]], "it asks for the parameter cake"),
            (["OrderCake", "cake=lava", *order[1:]], "lava is no id for cake and matches nothing"),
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
