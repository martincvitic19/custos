// SPDX-License-Identifier: GPL-2.0-only
// Minimal stand-in for the ucode 'uci' module, backed by one JSON file
// ($CUSTOS_TEST_UCI): { "<pkg>": [ { ".name": .., ".type": .., opt: val }, ... ] }
// Only what the Custos scripts use: load, get, get_all, foreach, set, delete, commit.
'use strict';

import * as fs from 'fs';

const STATE = getenv('CUSTOS_TEST_UCI');
const TRACE = getenv('CUSTOS_TEST_TRACE');

function load_all() {
	return json(fs.readfile(STATE) ?? '{}');
}

function trace(line) {
	if (TRACE) {
		let f = fs.open(TRACE, 'a');
		f.write(line + '\n');
		f.close();
	}
}

export function cursor() {
	let db = load_all();

	function find(pkg, sec) {
		for (let s in (db[pkg] ?? []))
			if (s['.name'] == sec)
				return s;
		return null;
	}

	return {
		load: function(pkg) {
			let fresh = load_all();
			db[pkg] = fresh[pkg] ?? [];
			return true;
		},
		get: function(pkg, sec, opt) {
			let s = find(pkg, sec);
			if (!s)
				return null;
			if (opt == null)
				return s['.type'];
			return s[opt];
		},
		get_all: function(pkg, sec) {
			let s = find(pkg, sec);
			return s ? { ...s } : null;
		},
		foreach: function(pkg, type, cb) {
			for (let s in (db[pkg] ?? []))
				if (type == null || s['.type'] == type)
					cb({ ...s });
			return true;
		},
		set: function(pkg, sec, opt, val) {
			let s = find(pkg, sec);
			if (val == null) {	// set(pkg, name, type): create or retype a section
				if (s)
					s['.type'] = opt;
				else
					push(db[pkg] ??= [], { '.name': sec, '.type': opt });
				return true;
			}
			if (!s)
				return null;
			s[opt] = val;
			return true;
		},
		delete: function(pkg, sec, opt) {
			let s = find(pkg, sec);
			if (!s)
				return null;
			if (opt == null) {	// delete(pkg, name): the whole section
				db[pkg] = filter(db[pkg], (x) => x['.name'] != sec);
				return true;
			}
			delete s[opt];
			return true;
		},
		commit: function(pkg) {
			let all = load_all();
			all[pkg] = db[pkg];
			fs.writefile(STATE, sprintf('%.J', all));
			trace(`UCI commit ${pkg}`);
			return true;
		}
	};
};
