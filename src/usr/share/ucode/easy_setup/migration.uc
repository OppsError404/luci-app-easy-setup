// Fail-closed gate for the Easy Setup runtime.
//
// Checked when a CLI entrypoint starts or the rpcd plugin loads, never per
// request. APK keeps its old database until the scripts finish and does not
// abort file replacement when a pre-upgrade hook fails, so an interrupted
// upgrade can leave a mixed runtime (native plugin forwarding to a retired
// worker) that must not serve anything.
//
// State lives on persistent storage: /tmp is wiped by the reboot that usually
// follows a package upgrade.
'use strict';

import * as fs from 'fs';

const WORK = '/etc/easy-setup-migration';
const STATE = WORK + '/state.json';
const PENDING = WORK + '/pending';

// Releases allowed to run the native runtime; anything older is a Lua-era
// install that easy-setup-migrate.uc must migrate first.
const NATIVE_RELEASE = /^2\.0\.1-r([3-9]|[1-9][0-9]+)$/;

// Accept only a root-owned, singly-linked, non-world-writable regular file, so
// an unprivileged user cannot plant state that unlocks or blocks the runtime.
function trusted(path) {
	let item = fs.lstat(path);

	if (!item || item.type != 'file' || item.uid != 0 || item.nlink != 1 || (item.mode & 0022))
		return null;

	return item;
}

function read_state() {
	if (!trusted(STATE))
		return null;

	let text;

	try {
		text = fs.readfile(STATE, 65536);
	}
	catch (e) {
		return null;
	}

	try {
		return json(text);
	}
	catch (e) {
		return null;
	}
}

// Detect a pre-native install from the package database of either manager.
// Declared before blocked(): ucode resolves module-level function names
// lexically, so a later declaration is an undeclared-variable error.
function legacy_installed() {
	let apk = fs.readfile('/lib/apk/db/installed', 4194305);

	if (apk != null) {
		for (let block in split(apk, '\n\n')) {
			let lines = split(block, '\n');

			if (index(lines, 'P:luci-app-easy-setup') < 0)
				continue;

			for (let line in lines) {
				let version = match(line, /^V:(.*)$/);

				if (version)
					return !match(version[1], NATIVE_RELEASE);
			}

			return false;
		}

		return false;
	}

	let control = fs.readfile('/usr/lib/opkg/info/luci-app-easy-setup.control', 16384) || '';
	let version = match(control, /(^|\n)Version: ([^\n]+)(\n|$)/);

	if (!version)
		return false;

	return !match(trim(version[2]), NATIVE_RELEASE);
}

// True while an interrupted upgrade owns the package files.
function blocked() {
	// A pending marker means the replacement step has begun but the scripts
	// have not finished verifying the result.
	if (fs.lstat(PENDING))
		return true;

	let state = read_state();

	if (state) {
		// A state record only unlocks the runtime once activation completed.
		if (state.phase == 'completed')
			return false;

		return true;
	}

	// No record at all: decide from what is actually installed. A legacy
	// version present without a migration record must not be served by the
	// native plugin.
	return legacy_installed();
}

export { blocked, legacy_installed, read_state, trusted, NATIVE_RELEASE };
