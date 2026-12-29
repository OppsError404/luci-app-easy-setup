// Shared primitives for the native Easy Setup runtime.
//
// `fs` only, no uci/ubus, so the rpcd plugin, the worker and the service CLI
// can all import it without a daemon connection. The security helpers trust a
// path only when this process owns it and nobody else can write to it.
'use strict';

import * as fs from 'fs';

let sequence = 0;

// Quote one shell word. Values reach this from UCI and ubus, so the quoting is
// part of the security boundary for any command string we assemble.
function shellquote(value) {
	return "'" + replace('' + value, "'", "'\\''") + "'";
}

// Monotonic seconds. Used for holdoffs and deadlines, never for wall-clock
// timestamps that a journal might compare across reboots.
function mono() {
	let stamp = clock(true);
	return stamp[0] + stamp[1] / 1000000000.0;
}

function read(path, limit) {
	let file = fs.open(path, 're');
	if (!file)
		return null;
	let text = file.read(limit || 1048576);
	file.close();
	return text;
}

// A valid JSON prefix is not a valid JSON document: read one byte past the
// bound so a truncated journal or cache can never be accepted as complete.
function read_json(path, limit) {
	let maximum = limit || 1048576;
	let text = read(path, maximum + 1);
	if (!text || length(text) > maximum)
		return null;
	try {
		return json(text);
	}
	catch (e) {
		return null;
	}
}

function pid_info(pid) {
	let value = '' + pid;
	if (!match(value, /^[0-9]+$/) || int(value) < 2)
		return null;
	let raw = read('/proc/' + value + '/stat', 8192);
	let fields = raw && match(raw, /^([0-9]+) \((.*)\) (.*)$/);
	if (!fields)
		return null;
	let parts = split(trim(fields[3]), / +/);
	if (length(parts) < 20 || parts[0] == 'Z')
		return null;
	return {
		pid: int(fields[1]),
		state: parts[0],
		ppid: int(parts[1]),
		pgrp: int(parts[2]),
		session: int(parts[3]),
		start: parts[19]
	};
}

function self_info() {
	return pid_info(fs.readlink('/proc/self'));
}

// Only accept a directory this process owns and nobody else can write.
function ensure_dir(path) {
	let info = fs.lstat(path);
	if (!info && !fs.mkdir(path, 0700))
		return false;
	info = fs.lstat(path);
	let self = fs.stat('/proc/self');
	return !!(info && self && info.type == 'directory' && info.uid == self.uid &&
		!(info.mode & 0022));
}

// A regular file, singly linked, owned by us, not group/other writable.
function owned_file(path) {
	let info = fs.lstat(path);
	let self = fs.stat('/proc/self');
	return !!(info && self && info.type == 'file' && info.uid == self.uid &&
		info.nlink == 1 && !(info.mode & 0022));
}

// Write through a private temporary file and rename into place, so a reader
// sees either the old content or the new one, never a partial document.
function atomic_write(path, content) {
	if (type(content) != 'string')
		return false;
	if (fs.lstat(path) && !owned_file(path))
		return false;
	let me = self_info();
	let stamp = clock(true);
	let temporary = path + '.tmp.' + (me ? me.pid : 0) + '.' + stamp[0] + '.' + stamp[1] +
		'.' + (++sequence);
	let file = fs.open(temporary, 'wxe', 0600);
	if (!file)
		return false;
	let good = file.write(content) == length(content);
	if (!file.flush())
		good = false;
	file.close();
	if (good && fs.rename(temporary, path))
		return true;
	fs.unlink(temporary);
	return false;
}

function write_json(path, value) {
	return atomic_write(path, sprintf('%J', value));
}

// Run argv without a shell and capture bounded stdout.
// The child writes into an inherited descriptor of an anonymous temp file, so
// no metacharacter can be interpreted and an orphaned child cannot hold a pipe
// open and block us.
function exec(argv, timeout_ms, limit) {
	if (type(argv) != 'array' || !length(argv))
		return { code: -1, stdout: '' };
	for (let argument in argv)
		if (type(argument) != 'string')
			return { code: -1, stdout: '' };
	let scratch = getenv('TMPDIR') || '/tmp';
	let file = fs.mkstemp(scratch + '/easy-setup-command-XXXXXX');
	if (!file)
		return { code: -1, stdout: '' };
	let fd = file.fileno();
	let command = [ '/bin/sh', '-c',
		'exec "$@" 1>' + shellquote('/proc/self/fd/' + fd) + ' 2>/dev/null',
		'easy-setup-command' ];
	for (let argument in argv)
		push(command, argument);
	let code = -1;
	try {
		code = system(command, timeout_ms || 5000);
	}
	catch (e) {
		code = -1;
	}
	file.seek(0);
	let output = file.read(limit || 1048576) || '';
	file.close();
	return { code, stdout: output };
}

export {
	shellquote, mono, read, read_json, pid_info, self_info, ensure_dir,
	owned_file, atomic_write, write_json, exec
};
