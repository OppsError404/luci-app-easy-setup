#!/usr/bin/ucode -S
// One-time upgrade owner for Lua-era Easy Setup installs.
//
// Also embedded in preinst for the first native install (see the Makefile):
// APK extracts over the old tree even when a pre-upgrade hook fails and keeps
// its database stale until the commit, so a failed preparation has to leave the
// runtime fail-closed rather than half-native.
//
// Phases:  preparing -> prepared -> activating -> completed
//
//   pre       snapshot the legacy entrypoints, record retired-file identities
//   activate  verify the native payload replaced the files, retire the legacy
//             files, unpause the service
//   finish    verify the runtime actually answers over ubus, then drop state
//   rollback  restore the snapshotted entrypoints and remove native state
'use strict';

import * as fs from 'fs';
import * as ubus from 'ubus';

// Test-only prefix: empty in production, set to a private root by tests so the
// state machine can run without touching /etc or /usr.
const ROOT = getenv('EASY_SETUP_TEST_ROOT') || '';

const WORK = ROOT + (getenv('EASY_SETUP_MIGRATION_DIR') || '/etc/easy-setup-migration');
const STATE = WORK + '/state.json';
const PENDING = WORK + '/pending';
const OWNER = 'luci-app-easy-setup:native->2.0.1\n';

// Entrypoints the legacy install owned; snapshotted so a failed upgrade can be
// put back exactly as it was.
const PROGRAMS = [
	ROOT + '/etc/init.d/easy_setup',
	ROOT + '/usr/libexec/rpcd/easy_setup'
];

// Files that must not survive activation. The directory entry is handled
// separately because rmdir refuses a non-empty directory.
const RETIRED = [
	ROOT + '/usr/lib/lua/luci/easy_setup_pkg/handler.lua',
	ROOT + '/usr/libexec/rpcd/easy_setup'
];
const RETIRED_DIRS = [ ROOT + '/usr/lib/lua/luci/easy_setup_pkg' ];

// The native payload that must be present and unpaused after replacement.
const PAYLOAD = [
	ROOT + '/usr/libexec/easy-setup-service.uc',
	ROOT + '/usr/share/rpcd/ucode/easy_setup.uc',
	ROOT + '/usr/share/ucode/easy_setup/worker.uc',
	ROOT + '/usr/share/ucode/easy_setup/backend.uc',
	ROOT + '/etc/init.d/easy_setup'
];

const LOCK = ROOT + '/etc/.easy-setup-migration.lock';
const ETC = ROOT + '/etc';
const CONFIG = ROOT + '/etc/config/easy_setup';

// The init script is replaced by this stub while the package files are being
// swapped, so procd cannot start a half-installed service.
const PAUSED = '#!/bin/sh\n# Easy Setup upgrade: package replacement is in progress.\n' +
	'case "$1" in start|stop|restart|enable|disable|boot) exit 0 ;; esac\nexit 75\n';

// The legacy shell dispatcher exec'd the Lua handler; that shebang is the most
// reliable fingerprint of a pre-native install.
const LEGACY_DISPATCHER = /lua/;

let sequence = 0;

function out(value) {
	printf('%J\n', value);
	return 0;
}

// No local die() wrapper: ucode's built-in die() is the raise primitive (there
// is no `throw` expression), and try/catch receives it as an error value.

function mono() {
	let stamp = clock(true);
	return stamp[0] + stamp[1] / 1000000000.0;
}

function same_file(a, b) {
	return !!(a && b && a.inode == b.inode && a.dev.major == b.dev.major &&
		a.dev.minor == b.dev.minor);
}

function self_uid() {
	return fs.stat('/proc/self').uid;
}

// A directory chain this process owns and nobody else can write. The walk stops
// at ROOT when a test root is injected, and at / in production.
function safe_dir(path) {
	if (path == '/' || (ROOT != '' && path == ROOT))
		return true;

	let item = fs.lstat(path);

	if (!item || item.type != 'directory' || item.uid != self_uid())
		return false;

	if (item.mode & 0022)
		return false;

	return safe_dir(fs.dirname(path));
}

function safe_file(path) {
	let item = fs.lstat(path);

	return safe_dir(fs.dirname(path)) && (!item ||
		(item.type == 'file' && item.uid == self_uid() && item.nlink == 1 && !(item.mode & 0022)));
}

function read(path, limit) {
	let maximum = limit || 1048576;
	let file = fs.open(path, 're');

	if (!file)
		return null;

	let text = file.read(maximum + 1);
	file.close();

	if (text != null && length(text) > maximum)
		die('Oversized migration file: ' + path);

	return text;
}

function read_json(path) {
	let text = read(path, 65536);

	if (text == null)
		return null;

	try {
		return json(text);
	}
	catch (e) {
		return null;
	}
}

// Write through a private temporary beside the target, then rename.
function write(path, content, mode) {
	if (!safe_file(path))
		die('Unsafe migration file: ' + path);

	let temporary = path + '.tmp.' + (++sequence);
	let file = fs.open(temporary, 'wxe', mode || 0600);

	if (!file)
		die('Unable to write migration file: ' + path);

	let good = file.write(content) == length(content) && file.flush() == true;
	file.close();

	if (!good || !fs.rename(temporary, path)) {
		fs.unlink(temporary);
		die('Unable to commit migration file: ' + path);
	}

	return true;
}

function remove(path) {
	if (fs.lstat(path))
		return fs.unlink(path) == true;

	return true;
}

function load_state() {
	// A record that exists but is not trustworthy must not be read as "no
	// record": activate/finish would then succeed as a silent no-op while the
	// package is half-replaced.
	if (!fs.lstat(STATE))
		return null;

	if (!safe_file(STATE))
		die('Unsafe migration state: ' + STATE);

	let state = read_json(STATE);

	if (!state || type(state.programs) != 'array' || type(state.retired) != 'array' ||
		index([ 'preparing', 'prepared', 'activating', 'completed' ], state.phase) < 0)
		die('Invalid migration recovery state');

	return state;
}

function save(state) {
	return write(STATE, sprintf('%J', state), 0600);
}

// Detect whether the currently installed tree is the Lua-era one.
function legacy_present() {
	let dispatcher = read(ROOT + '/usr/libexec/rpcd/easy_setup', 65536);

	if (dispatcher != null && match(dispatcher, LEGACY_DISPATCHER))
		return true;

	if (fs.lstat(ROOT + '/usr/lib/lua/luci/easy_setup_pkg/handler.lua'))
		return true;

	return false;
}

function snapshot(state) {
	for (let i = 0; i < length(PROGRAMS); i++) {
		let path = PROGRAMS[i];
		let item = fs.lstat(path);
		let saved = WORK + '/original-' + i;

		if (item && !safe_file(path))
			die('Unsafe legacy entrypoint: ' + path);

		if (item)
			write(saved, read(path, 1048576), item.mode & 0777);

		push(state.programs, {
			path,
			saved,
			present: item != null,
			mode: item ? item.mode & 0777 : 0755
		});
	}

	for (let path in RETIRED) {
		let item = fs.lstat(path);

		if (item && !safe_file(path))
			die('Unsafe retired file: ' + path);

		push(state.retired, {
			path,
			identity: item ? { type: item.type, nlink: item.nlink, inode: item.inode,
				dev: { major: item.dev.major, minor: item.dev.minor } } : null
		});
	}
}

function prepare(target) {
	let state = load_state();

	// A retried pre after activation must not snapshot the native files as if
	// they were legacy ones.
	if (state && index([ 'activating', 'completed' ], state.phase) >= 0)
		return state;

	if (!legacy_present() && !state)
		return null;

	if (!fs.lstat(WORK)) {
		if (!safe_dir(ETC))
			die('Unsafe /etc');
		if (!fs.mkdir(WORK, 0700))
			die('Migration directory unavailable');
	}

	if (!safe_dir(WORK))
		die('Unsafe migration directory');

	if (fs.lstat(WORK + '/owner') && read(WORK + '/owner', 256) != OWNER)
		die('Foreign migration directory');

	write(WORK + '/owner', OWNER);
	write(PENDING, OWNER);

	if (state)
		return state;

	state = { from: target || 'legacy', to: target || 'native', phase: 'preparing',
		programs: [], retired: [], config_present: fs.lstat(CONFIG) != null };

	if (state.config_present) {
		if (!safe_file(CONFIG))
			die('Unsafe Easy Setup configuration');
		write(WORK + '/configuration', read(CONFIG, 1048576));
	}

	snapshot(state);
	state.phase = 'prepared';
	save(state);

	return state;
}

function activate(state, target) {
	if (!state)
		return null;

	if (index([ 'prepared', 'activating', 'completed' ], state.phase) < 0)
		die('Migration was not prepared');

	// The configuration is the user's data, not ours: if it changed while the
	// files were being replaced, stop rather than silently overwrite it.
	if (state.phase != 'completed' && state.config_present &&
		read(CONFIG, 1048576) != read(WORK + '/configuration', 1048576))
		die('Easy Setup configuration changed during replacement');

	for (let path in PAYLOAD) {
		let item = fs.lstat(path);

		if (!item || !safe_file(path) || read(path, 1048576) == PAUSED)
			die('Missing or unsafe native payload: ' + path);
	}

	if (state.phase == 'completed')
		return state;

	for (let entry in state.retired) {
		if (!fs.lstat(entry.path))
			continue;

		// Refuse to delete a file that appeared after the snapshot: it is not
		// the legacy file we recorded.
		let item = fs.lstat(entry.path);

		if (entry.identity && (item.inode != entry.identity.inode ||
			item.dev.major != entry.identity.dev.major ||
			item.dev.minor != entry.identity.dev.minor))
			die('Foreign replacement at retired path: ' + entry.path);

		remove(entry.path);
	}

	for (let path in RETIRED_DIRS)
		if (fs.lstat(path))
			fs.rmdir(path);

	state.phase = 'activating';
	save(state);
	remove(PENDING);

	return state;
}

// A loaded plugin is not a working one, so make a real call.
function runtime_ready(bus) {
	// ubus 'list' takes no arguments. Passing {} makes the stub/daemon answer a
	// status blob ({ success: true }) instead of the object map, which silently
	// reported "not ready" for a perfectly healthy runtime.
	let objects = bus.call('list') ?? {};

	if (type(objects.easy_setup) != 'object')
		return false;

	let reply = bus.call('easy_setup', 'status_wireless', {});
	let error = type(bus.error) == 'function' ? bus.error(true) : 0;

	// rpcd returns a status-only reply for some failures, so an error code is
	// decisive. type() == 'object' already excludes null.
	return !error && type(reply) == 'object';
}

function finish(state, target) {
	if (!state)
		return null;

	if (index([ 'activating', 'completed' ], state.phase) < 0 || fs.lstat(PENDING))
		die('Native handoff is not active');

	let bus = ubus.connect(null, 2);

	if (!bus)
		die('Migration ubus connection unavailable');

	let until = mono() + 8.0, ready = false, failure = null;

	// ucode has no `finally`, so the disconnect is duplicated on both paths.
	try {
		while (mono() < until) {
			if (runtime_ready(bus)) {
				ready = true;
				break;
			}

			sleep(250);
		}
	}
	catch (e) {
		failure = e;
	}

	bus.disconnect();

	if (failure != null)
		die('Runtime probe failed: ' + failure);

	if (!ready)
		die('Native Easy Setup runtime did not answer');

	state.phase = 'completed';
	save(state);

	// Leave the completed record in place: migration.blocked() keys off
	// phase == 'completed', and a later upgrade overwrites it.
	return state;
}

function rollback(state) {
	if (!state)
		return null;

	for (let entry in state.programs) {
		if (!entry.present) {
			remove(entry.path);
			continue;
		}

		let saved = read(entry.saved, 1048576);

		if (saved == null)
			die('Missing snapshot for ' + entry.path);

		write(entry.path, saved, entry.mode);
	}

	remove(PENDING);
	remove(STATE);

	return { ok: true, action: 'rollback', restored: length(state.programs) };
}

let mode = ARGV[0];
let target = ARGV[1];
let state = null;
let lock = null;

try {
	if (index([ 'pre', 'activate', 'finish', 'rollback', 'status' ], mode) < 0)
		die('Invalid migration action: ' + mode);

	if (!safe_dir(ETC))
		die('Unsafe migration coordinator');

	lock = fs.open(LOCK, 'ae', 0600);

	if (!lock || !lock.lock('xn'))
		die('Another Easy Setup migration is busy');

	state = load_state();

	switch (mode) {
	case 'pre':
		state = prepare(target);
		break;
	case 'activate':
		state = activate(state, target);
		break;
	case 'finish':
		state = finish(state, target);
		break;
	case 'rollback':
		out(rollback(state));
		break;
	case 'status':
		out({ ok: true, action: 'status', phase: state?.phase ?? null,
			pending: fs.lstat(PENDING) != null, legacy: legacy_present() });
		break;
	}

	if (mode != 'rollback' && mode != 'status')
		out({ ok: true, action: mode, phase: state?.phase ?? null });

	lock.close();
}
catch (e) {
	if (lock)
		lock.close();

	warn('easy-setup migration: ' + e + '\n');

	if (mode != 'status')
		out({ ok: false, action: mode, error: '' + e });

	exit(1);
}
