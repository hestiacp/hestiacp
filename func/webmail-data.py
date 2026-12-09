#!/usr/bin/env python3
import argparse
import collections
import datetime
import fcntl
import json
import os
import pathlib
import re
import secrets
import shutil
import subprocess
import sys
import tempfile

CORE = ('users', 'identities', 'contacts', 'contactgroups', 'contactgroupmembers')
OPTIONAL = ('responses', 'collected_addresses', 'dictionary', 'searches')
TABLES = CORE + OPTIONAL
IDS = {'identities': 'identity_id', 'contacts': 'contact_id',
	'contactgroups': 'contactgroup_id', 'responses': 'response_id',
	'collected_addresses': 'address_id', 'searches': 'search_id'}
USER_COLS = ('user_id', 'username', 'mail_host', 'language', 'preferences')
HESTIA = '/usr/local/hestia/bin'


def fail(msg):
	raise RuntimeError(msg)


def ident(s):
	if not isinstance(s, str) or not re.fullmatch(r'[A-Za-z0-9_-]+', s):
		fail('Invalid SQL identifier')
	return '`' + s + '`'


def lit(v):
	if v is None:
		return 'NULL'
	if not isinstance(v, str):
		fail('Invalid JSON database value: expected string or null')
	return "CONVERT(X'" + v.encode('utf-8').hex() + "' USING utf8mb4)"


def emailkey(s):
	if not isinstance(s, str) or s.count('@') != 1 or any(c.isspace() or ord(c) < 32 for c in s):
		return None
	a, b = s.split('@')
	return s.lower() if a and b else None


def tool(*names):
	for name in names:
		p = shutil.which(name)
		if p:
			return p
	fail('Missing command: ' + '/'.join(names))


class DB:
	def __init__(self, database):
		self.err = tempfile.TemporaryFile()
		self.p = subprocess.Popen([tool('mariadb', 'mysql'), '--batch', '--raw',
			'--skip-column-names', '--unbuffered', '--binary-mode', '--skip-force', '--skip-reconnect',
			'--default-character-set=utf8mb4', '--database=' + database],
			stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.err)

	def __enter__(self):
		return self

	def __exit__(self, *exc):
		try:
			self.p.stdin.close()
			self.p.wait(timeout=10)
		except (BrokenPipeError, subprocess.TimeoutExpired):
			self.p.kill()
			self.p.wait()
		finally:
			self.p.stdout.close()
			self.err.close()

	def error(self):
		self.err.seek(0)
		lines = self.err.read().decode('utf-8', 'replace').splitlines()
		msg = next((x for x in reversed(lines) if x.startswith('ERROR')), '')
		fail('MariaDB/MySQL command failed: ' + (msg or 'connection closed'))

	def query(self, sql):
		marker = '__RC_END_' + secrets.token_hex(16)
		try:
			self.p.stdin.write((sql.rstrip(';') + ";\nSELECT '" + marker + "';\n").encode())
			self.p.stdin.flush()
		except BrokenPipeError:
			self.error()
		rows = []
		while True:
			line = self.p.stdout.readline()
			if not line:
				self.error()
			line = line.rstrip(b'\n').rstrip(b'\r')
			if line == marker.encode():
				return rows
			rows.append(line.decode('utf-8').split('\t'))

	def rows(self, table, columns, suffix=''):
		expr = ','.join("IF(" + ident(c) + " IS NULL,'~',HEX(CAST(" + ident(c) + " AS CHAR CHARACTER SET utf8mb4)))" for c in columns)
		rows = self.query('SELECT ' + expr + ' FROM ' + ident(table) + ' ' + suffix)
		return [dict(zip(columns, [None if x == '~' else bytes.fromhex(x).decode('utf-8') for x in row])) for row in rows]

	def insert(self, table, row):
		self.query('INSERT INTO ' + ident(table) + ' (' + ','.join(map(ident, row)) + ') VALUES (' + ','.join(map(lit, row.values())) + ')')

	def schema(self):
		result = collections.defaultdict(dict)
		for t, c, typ, extra, engine in self.query("SELECT c.TABLE_NAME,c.COLUMN_NAME,c.DATA_TYPE,c.EXTRA,t.ENGINE FROM information_schema.COLUMNS c JOIN information_schema.TABLES t ON t.TABLE_SCHEMA=c.TABLE_SCHEMA AND t.TABLE_NAME=c.TABLE_NAME WHERE c.TABLE_SCHEMA=DATABASE() AND c.TABLE_NAME IN (" + ','.join(map(lit, TABLES)) + ") ORDER BY c.ORDINAL_POSITION"):
			if engine.upper() != 'INNODB':
				fail('Non-transactional table: ' + t)
			if typ.lower() in ('binary','varbinary','blob','tinyblob','mediumblob','longblob','bit'):
				fail('Unsupported binary column: ' + t + '.' + c)
			if 'GENERATED' in extra.upper():
				fail('Unsupported generated column: ' + t + '.' + c)
			result[t][c] = typ
		for t in CORE:
			if t not in result:
				fail('Missing core Roundcube table: ' + t)
		required = {'users': set(USER_COLS) | {'created'}, 'contactgroupmembers': {'contact_id','contactgroup_id'}}
		for t in TABLES:
			if t not in result or t in required:
				continue
			required[t] = {'user_id'} | ({IDS[t]} if t in IDS else set())
		for t, cols in required.items():
			if not cols <= result[t].keys():
				fail('Incompatible Roundcube schema: ' + t)
		return result


def version(db):
	exists = db.query("SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='system'")[0][0]
	if exists == '0':
		return None
	rows = db.rows('system', ['value'], "WHERE name='roundcube-version'")
	return rows[0]['value'] if rows else None


def email_filter(inventory):
	if not inventory:
		return '1=0'
	return 'LOWER(`username`) IN (' + ','.join(lit(k) for k in sorted(inventory)) + ')'


def id_filter(column, ids):
	if not ids:
		return '1=0'
	for value in ids:
		uid_where(value)
	return ident(column) + ' IN (' + ','.join(sorted(ids)) + ')'


def export_data(db, schema, domain, inventory):
	users = db.rows('users', USER_COLS, 'WHERE ' + email_filter(inventory) + ' ORDER BY user_id')
	entries = {}
	for u in users:
		key = emailkey(u['username'])
		if key not in inventory or len(inventory[key]) != 1:
			continue
		entries[u['user_id']] = {'username': u['username'].split('@', 1)[0], 'source_mail_host': u['mail_host'],
			'settings': {c: u[c] for c in ('language','preferences')}, 'tables': {}}
	group_owner, contact_owner = {}, {}
	refs = {"contacts": {}, "contactgroups": {}}
	for t in TABLES:
		if t in ('users', 'contactgroupmembers') or t not in schema:
			continue
		for e in entries.values():
			e['tables'][t] = []
		suffix = 'WHERE ' + id_filter('user_id', entries)
		if 'del' in schema[t]:
			suffix += ' AND `del`=0'
		if t in IDS:
			suffix += ' ORDER BY ' + ident(IDS[t])
		for row in db.rows(t, list(schema[t]), suffix):
			uid = row.pop('user_id')
			if uid not in entries:
				continue
			if t == 'identities' and emailkey(row.get('email')) == mailbox_key(entries[uid]['username'], domain):
				row['email'] = None
			row.pop('del', None)
			old_id = row.pop(IDS[t], None) if t in IDS else None
			if t in refs:
				ref = ('c' if t == 'contacts' else 'g') + str(len(entries[uid]['tables'][t]) + 1)
				row['ref'] = ref
				refs[t][old_id] = ref
				(contact_owner if t == 'contacts' else group_owner)[old_id] = uid
			entries[uid]['tables'][t].append(row)
	for e in entries.values():
		e['tables']['contactgroupmembers'] = []
	for row in db.rows('contactgroupmembers', list(schema['contactgroupmembers']), 'WHERE ' + id_filter('contactgroup_id', group_owner)):
		uid = group_owner.get(row['contactgroup_id'])
		if uid is not None and uid == contact_owner.get(row['contact_id']):
			row['contact_ref'] = refs['contacts'][row.pop('contact_id')]
			row['group_ref'] = refs['contactgroups'][row.pop('contactgroup_id')]
			entries[uid]['tables']['contactgroupmembers'].append(row)
	return list(entries.values())


def write_json(path, data):
	path = pathlib.Path(path)
	fd, temp = tempfile.mkstemp(prefix='.roundcube-', dir=path.parent)
	try:
		with os.fdopen(fd, 'w', encoding='utf-8') as f:
			json.dump(data, f, ensure_ascii=False, indent=2)
			f.write('\n')
			f.flush()
			os.fsync(f.fileno())
		os.link(temp, path)
	finally:
		os.unlink(temp)


def hestia_json(*args):
	proc = subprocess.run([os.path.join(HESTIA, args[0]), *args[1:], 'json'],
						  stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
	if proc.returncode:
		fail('Hestia command failed: ' + ' '.join(args) + ' (exit ' + str(proc.returncode) + ')')
	try:
		data = json.loads(proc.stdout)
	except (ValueError, UnicodeError):
		fail('Invalid JSON from Hestia command: ' + ' '.join(args))
	if data == []:
		return {}
	if not isinstance(data, dict) or any(not isinstance(x, dict) for x in data.values()):
		fail('Unexpected Hestia JSON: ' + ' '.join(args))
	return data


def domainkey(domain):
	if not isinstance(domain, str) or len(domain) > 253 or not domain or not all(
		re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?', label)
		for label in domain.split('.')
	):
		fail('Invalid mail domain (use ASCII/Punycode for IDNs)')
	return domain.lower()


def mailbox_key(name, domain):
	if not isinstance(name, str) or '@' in name:
		fail('Expected a local mailbox name without @domain')
	key = emailkey(name + '@' + domain)
	if key is None:
		fail('Invalid local mailbox name: ' + repr(name))
	return key


def domain_owner(domain):
	proc = subprocess.run([os.path.join(HESTIA, 'v-search-domain-owner'), domain, 'mail'],
						  stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
	owner = proc.stdout.decode('utf-8', 'strict').strip()
	if proc.returncode or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_-]*', owner):
		fail('Mail domain does not exist or cannot resolve its Hestia owner: ' + domain)
	return owner


def mailbox_inventory(domain, expected_owner=None):
	owner = domain_owner(domain)
	if expected_owner is not None and owner != expected_owner:
		fail("Mail domain does not belong to " + expected_owner)
	found = collections.defaultdict(list)
	for name, info in hestia_json('v-list-mail-accounts', owner, domain).items():
		email = name + '@' + domain
		if 'FWD_ONLY' not in info:
			fail('Missing FWD_ONLY in Hestia mailbox listing: ' + email)
		flag = str(info['FWD_ONLY']).lower()
		if flag in ('yes','true','1','on'):
			continue
		if flag not in ('','no','false','0','off'):
			fail('Unknown FWD_ONLY value for ' + email)
		found[mailbox_key(name, domain)].append(email)
	return found


def load_json(path, domain):
	def unique(pairs):
		d = {}
		for k, v in pairs:
			if k in d:
				fail('Duplicate JSON object key: ' + k)
			d[k] = v
		return d
	with open(path, encoding='utf-8') as f:
		data = json.load(f, object_pairs_hook=unique)
	if not isinstance(data, list):
		fail('Invalid Roundcube export: expected a JSON array of accounts')
	for e in data:
		if not isinstance(e, dict) or not isinstance(e.get('settings'), dict) or not isinstance(e.get('tables'), dict):
			fail('Invalid account entry')
		mailbox_key(e.get('username'), domain)
		if set(e['settings']) != {'language','preferences'}:
			fail('Invalid user settings fields')
		for v in e['settings'].values():
			lit(v)
		for t, rows in e['tables'].items():
			if t not in TABLES or t == 'users' or not isinstance(rows, list):
				fail('Invalid table in JSON: ' + t)
			for row in rows:
				if not isinstance(row, dict) or 'user_id' in row:
					fail('Invalid row in ' + t)
				for c, v in row.items():
					ident(c)
					lit(v)
		if not set(CORE[1:]) <= e['tables'].keys():
			fail('Missing core tables for ' + e['username'])
		refsets = {}
		for t, rows in e['tables'].items():
			for row in rows:
				if 'del' in row or set(IDS.values()).intersection(row):
					fail('Database IDs and deletion flags are not allowed: ' + t)
			if t in ('contacts', 'contactgroups'):
				values = [r.get('ref') for r in rows]
				prefix = 'c' if t == 'contacts' else 'g'
				if any(not isinstance(v, str) or not re.fullmatch(prefix + r'[1-9][0-9]*', v) for v in values) or len(set(values)) != len(values):
					fail('Invalid or duplicate portable reference in ' + t)
				refsets[t] = set(values)
		links = set()
		for row in e['tables']['contactgroupmembers']:
			pair = (row.get('contact_ref'), row.get('group_ref'))
			if pair[0] not in refsets['contacts'] or pair[1] not in refsets['contactgroups'] or pair in links:
				fail('Invalid or duplicate portable contact group membership for ' + e['username'])
			links.add(pair)
	return data


def backup(database):
	backup_dir = pathlib.Path('/run/hestia-webmail-backups')
	backup_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
	if backup_dir.is_symlink() or not backup_dir.is_dir() or backup_dir.stat().st_uid != 0:
		fail('Unsafe backup directory: ' + str(backup_dir))
	backup_dir.chmod(0o700)
	fd, path = tempfile.mkstemp(prefix='roundcube-before-import-', suffix='.sql', dir=backup_dir)
	try:
		with os.fdopen(fd, 'wb') as f:
			p = subprocess.run([tool('mariadb-dump','mysqldump'), '--single-transaction', '--skip-lock-tables', database], stdout=f)
			if p.returncode:
				fail('Database backup failed')
			f.flush()
			os.fsync(f.fileno())
	except BaseException:
		os.unlink(path)
		raise
	print('Backup: ' + path, flush=True)


def uid_where(uid):
	if not isinstance(uid, str) or not re.fullmatch('[0-9]+', uid):
		fail('Invalid database ID')
	return 'user_id=' + uid


def import_account(db, schema, e, mailbox, existing, mail_host, warnings):
	if existing is None:
		db.insert('users', {'username': mailbox, 'mail_host': mail_host,
							'created': datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S')})
		uid = db.query('SELECT LAST_INSERT_ID()')[0][0]
		action = 'REGISTER+IMPORT'
	else:
		uid = existing['user_id']
		action = 'IMPORT'
	where = uid_where(uid)
	db.query('UPDATE `users` SET ' + ','.join(ident(c)+'='+lit(v) for c,v in e['settings'].items()) + ' WHERE ' + where)
	tables = e['tables']
	cross = db.query('SELECT COUNT(*) FROM `contactgroupmembers` m JOIN `contactgroups` g ON m.contactgroup_id=g.contactgroup_id JOIN `contacts` c ON m.contact_id=c.contact_id WHERE g.user_id<>c.user_id AND (g.' + where + ' OR c.' + where + ')')[0][0]
	if cross != '0':
		fail('Cross-account contact group membership for ' + mailbox + '; refusing import')
	db.query('DELETE m FROM `contactgroupmembers` m JOIN `contactgroups` g ON m.contactgroup_id=g.contactgroup_id WHERE g.' + where)
	db.query('DELETE m FROM `contactgroupmembers` m JOIN `contacts` c ON m.contact_id=c.contact_id WHERE c.' + where)
	maps = {'contacts': {}, 'contactgroups': {}}
	for t in TABLES:
		if t in ('users','contactgroupmembers') or t not in tables:
			continue
		if t not in schema:
			warnings.add('Destination lacks optional table ' + t + '; skipped')
			continue
		db.query('DELETE FROM ' + ident(t) + ' WHERE ' + where)
		for source in tables[t]:
			pk = IDS.get(t)
			row = {c:v for c,v in source.items() if c in schema[t] and c != pk and c not in ('ref', 'del')}
			if 'del' in schema[t]:
				row['del'] = '0'
			lost = set(source) - set(schema[t]) - ({'ref'} if t in maps else set())
			if lost:
				warnings.add('Columns not supported in destination ' + t + ': ' + ', '.join(sorted(lost)))
			if t == 'identities' and 'email' in row and row['email'] is None:
				row['email'] = mailbox
			row['user_id'] = uid
			db.insert(t, row)
			if t in maps:
				old_id = source.get('ref')
				if old_id is None or old_id in maps[t]:
					fail('Missing/duplicate source ID in ' + t)
				maps[t][old_id] = db.query('SELECT LAST_INSERT_ID()')[0][0]
	for source in tables['contactgroupmembers']:
		old_c, old_g = source.get('contact_ref'), source.get('group_ref')
		if old_c not in maps['contacts'] or old_g not in maps['contactgroups']:
			fail('Invalid contact group membership for ' + e['username'])
		row = {c:v for c,v in source.items() if c in schema['contactgroupmembers'] and c not in ('contact_ref','group_ref')}
		row.update(contact_id=maps['contacts'][old_c], contactgroup_id=maps['contactgroups'][old_g])
		db.insert('contactgroupmembers', row)
	print(f'{action}: {mailbox} (destination user_id={uid})', flush=True)
	return action


def do_import(args):
	data = load_json(args.file, args.domain)
	inventory = mailbox_inventory(args.domain, args.owner)
	print(f'Mail domain {args.domain}: {len(inventory)} distinct mailbox addresses', flush=True)
	counts = collections.Counter(mailbox_key(e['username'], args.domain) for e in data)
	warnings = set()
	results = collections.Counter()
	with DB(args.database) as db:
		schema = db.schema()
		print(f'Roundcube destination schema: {version(db)} (source version not included in JSON)', flush=True)
		db.query("SET SESSION sql_mode=CONCAT_WS(',',NULLIF(@@SESSION.sql_mode,''),'STRICT_ALL_TABLES')")
		db.query('START TRANSACTION')
		existing = collections.defaultdict(list)
		for u in db.rows('users', ['user_id','username','mail_host'], 'WHERE ' + email_filter(inventory) + ' FOR UPDATE'):
			existing[emailkey(u['username'])].append(u)
		plan = []
		for e in data:
			key = mailbox_key(e['username'], args.domain)
			matches = inventory.get(key, [])
			dest = existing.get(key, [])
			if len(matches) != 1:
				reason = 'not an existing mailbox of ' + args.domain if not matches else 'ambiguous Hestia mailbox'
			elif counts[key] != 1:
				reason = 'ambiguous source Roundcube users'
			elif len(dest) > 1:
				reason = 'ambiguous destination Roundcube users'
			else:
				reason = None
			if reason:
				print(f'SKIP: {key} ({reason})', flush=True)
				results['SKIP'] += 1
				continue
			if dest and dest[0]['mail_host'] != args.mail_host:
				warnings.add(f'{matches[0]}: existing Roundcube mail_host={dest[0]["mail_host"]!r}; preserved existing ID; check login host')
			plan.append((e, matches[0], dest[0] if dest else None))
		if plan and not args.dry_run:
			backup(args.database)
		for e, mailbox, dest in plan:
			results[import_account(db, schema, e, mailbox, dest, args.mail_host, warnings)] += 1
		db.query('ROLLBACK' if args.dry_run else 'COMMIT')
	for w in sorted(warnings):
		print('WARNING: ' + w, file=sys.stderr)
	print(('DRY RUN — changes rolled back' if args.dry_run else 'COMMITTED') + ': ' + ', '.join(f'{k}={results[k]}' for k in ('IMPORT','REGISTER+IMPORT','SKIP')))


def main():
	p = argparse.ArgumentParser(prog='v-webmail-data', description='Export or import portable Roundcube user data for one HestiaCP mail domain')
	sub = p.add_subparsers(dest='mode', required=True)
	for mode in ('import', 'export'):
		cmd = sub.add_parser(mode, help=f'{mode.capitalize()} data for a HestiaCP mail domain')
		cmd.add_argument('domain', help='HestiaCP mail domain, e.g. example.com')
		cmd.add_argument('file', help='JSON data file')
		cmd.add_argument('--owner', help='require this Hestia domain owner')
		cmd.add_argument('--database', default='roundcube', help='database name (default: roundcube)')
		if mode == 'export':
			cmd.add_argument('--account', action='append', help='export only these local mailbox names (repeatable)')
		if mode == 'import':
			cmd.add_argument('--dry-run', action='store_true', help='execute import then roll back; auto-increment gaps may remain')
			cmd.add_argument('--mail-host', default='localhost', help='mail_host for new registrations (default: localhost)')
	args = p.parse_args()
	mode = args.mode
	if os.geteuid() != 0:
		fail('Run as root')
	ident(args.database)
	args.domain = domainkey(args.domain)
	os.umask(0o077)
	if mode == 'export':
		inventory = mailbox_inventory(args.domain, args.owner)
		if args.account is not None:
			allowed = {mailbox_key(name, args.domain) for name in args.account}
			inventory = {key: value for key, value in inventory.items() if key in allowed}
		print(f'Mail domain {args.domain}: {len(inventory)} distinct mailbox addresses', flush=True)
		with DB(args.database) as db:
			schema = db.schema()
			db.query('SET TRANSACTION ISOLATION LEVEL REPEATABLE READ')
			db.query('START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY')
			data = export_data(db, schema, args.domain, inventory)
			db.query('COMMIT')
		write_json(args.file, data)
		print(f'Exported {len(data)} Roundcube accounts for {args.domain} to {args.file}')
	else:
		if not args.mail_host or len(args.mail_host) > 128:
			fail('Invalid mail host')
		with open('/run/lock/hestia-roundcube-settings.lock', 'a') as lock:
			fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
			do_import(args)


if __name__ == '__main__':
	try:
		main()
	except (RuntimeError, OSError, ValueError, KeyError, TypeError, IndexError) as e:
		print('ERROR: ' + str(e), file=sys.stderr)
		sys.exit(1)
	except KeyboardInterrupt:
		print('Interrupted; open transaction rolled back on disconnect.', file=sys.stderr)
		sys.exit(130)