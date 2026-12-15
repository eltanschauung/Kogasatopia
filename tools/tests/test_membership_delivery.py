"""Exercise the production mail INSERT in an isolated MariaDB sandbox."""
from pathlib import Path
import subprocess
from test_mail_delivery import COLUMNS, MAIL, BANS, insert_sql

socket = Path.home() / 'stripe-work/sql.sock'
client = ['mariadb', '--no-defaults', '-S', str(socket), '-N', 'billing_test']


def query(sql):
    return subprocess.check_output(client, text=True, input=sql).strip()


def main():
    assert query('select mode_name from kg_environment where singleton=1;') == 'test'
    columns = COLUMNS.replace('INTEGER PRIMARY KEY AUTOINCREMENT',
                              'INTEGER PRIMARY KEY AUTO_INCREMENT').replace('TEXT UNIQUE', 'VARCHAR(128) UNIQUE')
    sql = f'CREATE TEMPORARY TABLE {MAIL} ({columns});'
    sql += f'CREATE TEMPORARY TABLE {BANS} (steamid64 VARCHAR(32) PRIMARY KEY);'
    rows = query('SELECT id,steam,gems FROM kg_rewards ORDER BY id;').splitlines()
    amounts = set()
    total = 0
    for row in rows:
        number, steam, gems = row.split()
        assert number.isdecimal() and len(steam) == 17 and steam.isdecimal()
        amounts.add(int(gems))
        total += int(gems)
        stmt = insert_sql(True, sender='', receiver=steam, key=f'kg:donation:{number}')
        stmt = stmt.replace("7, 0, 'rtd'", f"{int(gems)}, 0, ''")
        sql += (stmt+';') * 2
    assert amounts == {1000, 2000, 4000, 2500, 10000}
    sql += f"""SELECT COUNT(*), SUM(gems), SUM(receiver_steamid64=steam AND gems_redeemed=0)
               FROM {MAIL} JOIN (SELECT id,steam FROM kg_rewards) r
               ON idempotency_key=CONCAT('kg:donation:',r.id);"""
    assert list(map(int, query(sql).split())) == [len(rows), total, len(rows)]
    print('All reward amounts and Steam recipients matched after duplicate delivery.')


if __name__ == '__main__':
    main()
