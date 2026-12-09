"""The bundled display index must agree with the public category vocabulary."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]


class StoreCategoryTests(unittest.TestCase):
    def test_bundled_memberships_and_filter_order(self):
        # https://www.raycast.com/schemas/extension.json plus Store's AI group.
        categories = [
            'AI Extensions', 'Applications', 'Communication', 'Data', 'Design Tools',
            'Developer Tools', 'Documentation', 'Finance', 'Fun', 'Media', 'News',
            'Other', 'Productivity', 'Security', 'System', 'Web',
        ]
        source = (ROOT / 'Sources/Keylane/ExtensionStore.swift').read_text()
        options = source.split('private static let categories: [ResultFilterOption] = [', 1)[1].split('\n    ]', 1)[0]
        self.assertEqual(re.findall(r'\.init\(id: "([^"]+)"', options), ['__installed', 'all'] + categories)
        self.assertEqual(options.count('separatesFollowingGroup: true'), 1)
        rows = (ROOT / 'Resources/StoreCategories.tsv').read_text().splitlines()
        names = set()
        seen = set()
        for row in rows:
            name, values = row.split('\t')
            self.assertRegex(name, r'^[a-zA-Z0-9._-]{1,128}$')
            self.assertNotIn(name, names)
            names.add(name)
            seen.update(values.split(','))
        self.assertEqual(seen, set(categories))
        self.assertGreater(len(names), 3000)
