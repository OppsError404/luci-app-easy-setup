#!/usr/bin/ucode -S
// Native service owner for luci-app-easy-setup.
//
// The init script keeps only procd glue; policy lives here so it can be tested
// and both package managers share one owner.
//
// Assets ship gzipped on flash, expand into RAM at boot and are symlinked back.
// A link is only removed when it points at our own RAM cache, so a file the
// package does not own is never deleted.
'use strict';

import * as fs from 'fs';
import * as util from 'easy_setup.util';

// Paths are overridable only for tests; the defaults are the real locations.
const RUNTIME = getenv('EASY_SETUP_RUNTIME') || '/tmp/easy_setup';
const SERVED = getenv('EASY_SETUP_SERVED') || '/www/luci-static/resources/view/easy_setup';
const RAM = getenv('EASY_SETUP_RAM') || '/tmp/luci-static/resources/view/easy_setup';
const WPA3_CACHE = RUNTIME + '/wpa3_support';
const WPAD = [ '/usr/sbin/wpad', '/usr/sbin/hostapd' ];

function out(value) {
	printf('%J\n', value);
	return 0;
}

function fail(message) {
	printf('%J\n', { ok: false, error: message });
	return 1;
}

// Own symlinks only: readlink must resolve inside our RAM cache.
function owned_link(path) {
	let item = fs.lstat(path);

	if (!item || item.type != 'link')
		return false;

	let target = fs.readlink(path);

	return type(target) == 'string' && substr(target, 0, length(RAM)) == RAM;
}

function ensure_runtime() {
	let item = fs.lstat(RUNTIME);

	if (item) {
		if (item.type != 'directory')
			return false;
	}
	else if (!fs.mkdir(RUNTIME, 0700)) {
		return false;
	}

	fs.chmod(RUNTIME, 0700);
	return true;
}

// Expand one .gz and link it back, reusing an existing RAM file so a reload is
// cheap.
function decompress(name) {
	let source = SERVED + '/' + name + '.gz';
	let ram = RAM + '/' + name;
	let target = SERVED + '/' + name;
	let item = fs.lstat(source);

	if (!item || item.type != 'file')
		return true;

	// *.gz.gz would be an artifact of running the build twice.
	if (fs.lstat(source + '.gz'))
		return true;

	if (!fs.lstat(ram)) {
		// system() inherits our stdout, so a decompression has to be captured
		// explicitly and written back to the RAM path.
		let child = fs.popen('/bin/gunzip -c ' + util.shellquote(source), 'r');

		if (!child)
			return false;

		let data = child.read('all') ?? '';
		let code = child.close();

		if (code != 0 || !data)
			return false;

		if (!fs.writefile(ram, data))
			return false;
	}

	// Never clobber a real (non-owned) file with our link.
	if (fs.lstat(target) && !owned_link(target))
		return false;

	fs.unlink(target);
	return fs.symlink(ram, target) == true;
}

function asset_names() {
	let names = [];

	for (let entry in fs.lsdir(SERVED) ?? []) {
		let item = fs.lstat(SERVED + '/' + entry);

		if (item && item.type == 'file' && match(entry, /\.gz$/) && !match(entry, /\.gz\.gz$/))
			push(names, replace(entry, /\.gz$/, ''));
	}

	return names;
}

function assets(prepare) {
	if (!prepare) {
		let removed = 0;

		for (let entry in fs.lsdir(SERVED) ?? [])
			if (owned_link(SERVED + '/' + entry) && fs.unlink(SERVED + '/' + entry)) {
				removed++;
			}

		// Only the RAM cache, never the served directory itself.
		for (let entry in fs.lsdir(RAM) ?? [])
			fs.unlink(RAM + '/' + entry);

		if (fs.lstat(RAM))
			fs.rmdir(RAM);

		return out({ ok: true, action: 'asset_stop', removed });
	}

	if (!ensure_runtime())
		return fail('runtime directory unavailable');

	if (!fs.mkdir(RAM, 0755) && !fs.lstat(RAM))
		return fail('RAM asset directory unavailable');

	let names = asset_names(), ok = 0, failed = [];

	for (let name in names) {
		if (decompress(name)) {
			ok++;
		}
		else {
			push(failed, name);
		}
	}

	return out({ ok: length(failed) == 0, action: 'asset_prepare', total: length(names),
		ok_count: ok, failed });
}

// Cache whether the installed supplicant understands SAE. Scanned from the
// binary because there is no capability query for this.
function wpa3() {
	if (!ensure_runtime())
		return fail('runtime directory unavailable');

	let found = 0;

	for (let candidate in WPAD) {
		let item = fs.lstat(candidate);

		if (!item || item.type != 'file')
			continue;

		let data = fs.readfile(candidate, 33554432) ?? '';

		if (index(data, 'sae_password') >= 0 || index(data, 'sae_pwe') >= 0 ||
			index(data, 'sae_anti_clogging') >= 0) {
			found = 1;
			break;
		}
	}

	if (!fs.writefile(WPA3_CACHE, found ? '1\n' : '0\n'))
		return fail('unable to record WPA3 capability');

	return out({ ok: true, action: 'wpa3_probe', supported: found == 1 });
}

function clear_luci_cache() {
	let removed = 0;

	for (let entry in fs.lsdir('/tmp') ?? [])
		if (match(entry, /^luci-.*cache/)) {
			fs.unlink('/tmp/' + entry);
			removed++;
		}

	return removed;
}

function reload() {
	let cleared = clear_luci_cache();

	// Reports the asset result, not just that a reload was requested.
	let prepared = assets(true);

	if (fs.lstat('/etc/init.d/uhttpd'))
		system([ '/etc/init.d/uhttpd', 'reload' ], 5000);

	return prepared == 0 ? 0 : 1;
}

function start() {
	let result = assets(true);
	let wpa = wpa3();

	return result == 0 && wpa == 0 ? 0 : 1;
}

function stop() {
	return assets(false);
}

function status() {
	let names = asset_names(), linked = 0, missing = [];

	for (let name in names) {
		if (owned_link(SERVED + '/' + name)) {
			linked++;
		}
		else {
			push(missing, name);
		}
	}

	let wpa = fs.readfile(WPA3_CACHE, 32);

	out({
		ok: length(missing) == 0,
		action: 'status',
		assets: { total: length(names), linked, missing },
		wpa3: wpa != null ? trim(wpa) : null
	});

	return 0;
}

let action = ARGV[0] ?? 'status';
let result;

switch (action) {
case 'asset_prepare':
	result = assets(true);
	break;
case 'asset_stop':
	result = assets(false);
	break;
case 'wpa3_probe':
	result = wpa3();
	break;
case 'start':
	result = start();
	break;
case 'stop':
	result = stop();
	break;
case 'reload':
	result = reload();
	break;
case 'status':
	result = status();
	break;
default:
	result = fail('Unknown Easy Setup command: ' + action);
	break;
}

exit(result);
