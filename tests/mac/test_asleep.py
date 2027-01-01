"""What moves in MacTest's windows while no display is active."""
import os

import test_picture


class AsleepTest(test_picture.WindowTest):
    options = ("--insert", os.path.join(test_picture.ROOT, "build/tests/asleep.dylib"))

    def test_what_a_display_link_draws(self):
        self.open("Moving", "'moving'")
        first, last = self.script("const first = probe('drawn'); await sleep(1000); return [first, probe('drawn')]")
        self.assertEqual(sorted(first), ["Metal", "SceneKit", "SpriteKit"])
        self.assertEqual([kind for kind in first if last[kind] - first[kind] < 5], [], f"{first} a second before {last}")
