"""The skill for agents (skills/skyroom)."""
import os
import re
import unittest

from skyroom import ROOT


class Skill(unittest.TestCase):
    def test_is_short_and_names_each_reference_file(self):
        skill = os.path.join(ROOT, "skills", "skyroom")
        with open(os.path.join(skill, "SKILL.md")) as f:
            text = f.read()
        self.assertLess(len(text.encode()), 8000)
        self.assertEqual(set(re.findall(r"\]\(reference/([\w.-]+)\)", text)), set(os.listdir(os.path.join(skill, "reference"))))
