import unittest

from direction import selected_level


class DirectionTests(unittest.TestCase):
    def test_distinguishes_layout_buttons_from_reading_levels(self):
        self.assertEqual(selected_level('@e1 [button] "Map" [selected]\n'
                                        '@e2 [button] "Topic" [selected]'), "Topic")

    def test_requires_exactly_one_selected_reading_level(self):
        for snapshot in ['@e1 [button] "Full"',
                         '@e1 [button] "Topic" [selected]\n@e2 [button] "Brief" [selected]']:
            with self.subTest(snapshot=snapshot), self.assertRaises(ValueError):
                selected_level(snapshot)
