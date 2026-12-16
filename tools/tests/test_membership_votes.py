"""Exercise the exact membership grant SQL with synthetic rows only."""
from pathlib import Path
import re
import sqlite3
import unittest

SOURCE = Path(__file__).resolve().parents[2] / "tf/addons/sourcemod/scripting/membership.sp"
QUERY = "".join(re.findall(r'"([^"]*)"', SOURCE.read_text().split(
    "store.Query(LoadedVoteLevels,", 1)[1].split('");', 1)[0] + '"'))


class VoteGrants(unittest.TestCase):
    def setUp(self):
        self.now = 10000
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.create_function("UNIX_TIMESTAMP", 0, lambda: self.now)
        self.db.create_function("LEAST", -1, min)
        self.db.executescript("""
            CREATE TABLE kg_members(steam,tier,status,suspended,until_ts,refreshed,ending);
            CREATE TABLE kg_environment(singleton,mode_name);
            INSERT INTO kg_environment VALUES(1,'live');
            INSERT INTO kg_members VALUES('user','loodie','active',0,10200,10000,0);
        """)

    def grant(self):
        return self.db.execute(QUERY).fetchone()

    def test_tiers_and_renewal(self):
        for tier, level in [('loodie',1), ('daniel',1), ('nigel',2), ('unknown',0)]:
            self.db.execute("UPDATE kg_members SET tier=?", (tier,))
            self.assertEqual(self.grant(), ('user', level, 10060))
        self.db.execute("UPDATE kg_members SET tier='daniel',ending=1,until_ts=10007")
        self.assertEqual(self.grant(), ('user',1,10007))
        self.now = 10007
        self.assertIsNone(self.grant())
        self.db.execute("UPDATE kg_members SET ending=0,until_ts=11000")
        self.assertEqual(self.grant(), ('user',1,10067))

    def test_withdraw_and_restore(self):
        for status in ('past_due','unpaid','canceled','incomplete','payment_pending','paused','none'):
            self.db.execute('UPDATE kg_members SET status=?', (status,))
            self.assertIsNone(self.grant())
        self.db.execute("UPDATE kg_members SET status='active',suspended=1")
        self.assertIsNone(self.grant())
        self.db.execute('UPDATE kg_members SET suspended=0,refreshed=6401')
        self.assertEqual(self.grant(), ('user',1,10001))
        self.now += 1
        self.assertIsNone(self.grant())
        self.db.execute('UPDATE kg_members SET refreshed=10001')
        self.assertEqual(self.grant(), ('user',1,10061))
        self.db.execute("UPDATE kg_environment SET mode_name='test'")
        self.assertIsNone(self.grant())


if __name__ == '__main__':
    unittest.main()
