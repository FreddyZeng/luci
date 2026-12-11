'use strict';

const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');

const source = readFileSync(process.env.WECHATPUSH_CONFIG_JS ||
	join(__dirname, '../htdocs/luci-static/resources/view/wechatpush/config.js'), 'utf8');

function option(name, fs) {
	const assignment = source.split('\n').find(line =>
		line.includes('o = s.taboption(') && line.includes("'" + name + "'"));
	assert.ok(assignment, name);
	const body = source.slice(source.indexOf(assignment) + assignment.length).split('\n\t\to = ')[0];
	const field = { depends() {} };
	new Function('o', 'fs', '_', body)(field, fs, value => value);
	return field;
}

for (const family of ['ipv4', 'ipv6']) {
	test(family + ' old form does not overwrite a refreshed list', async () => {
		const path = '/usr/share/wechatpush/api/' + family + '.list';
		let latest = 'loaded';
		let writes = 0;
		const field = option(family + '_list', {
			trimmed: async name => {
				assert.equal(name, path);
				return latest;
			},
			write: async (name, value) => {
				assert.equal(name, path);
				writes++;
				latest = value;
			}
		});
		// LuCI caches an option's load() result for cfgvalue().
		const loaded = field.load ? await field.load() : await field.cfgvalue();
		if (field.load)
			field.cfgvalue = () => loaded;

		latest = 'refreshed';
		await field.write('config', loaded);
		assert.equal(writes, 0);
		assert.equal(latest, 'refreshed');

		await field.write('config', 'user edit');
		assert.equal(writes, 1);
		assert.equal(latest, 'user edit\n');
	});
}

for (const [name, args] of [
	['_update_oui', ['down_oui']],
	['_update_ipv4_list', ['update_ip_list', 'ipv4']],
	['_update_ipv6_list', ['update_ip_list', 'ipv6']]
]) {
	test(name + ' reports the actual RPC return status', async () => {
		for (const code of [0, 1, 2, 7]) {
			let tried = 0;
			let reset = 0;
			const field = option(name, {
				exec: async (path, receivedArgs) => {
					assert.equal(path, '/usr/libexec/wechatpush-call');
					assert.deepEqual(receivedArgs, args);
					tried++;
					return { code };
				},
			});
			field.map = { reset() { reset++; } };
			await field.onclick();
			assert.equal(tried, 1);
			assert.equal(reset, 1);
			let expected = code === 0 ? 'Update successful' : 'Update failed';
			if (name === '_update_oui') {
				if (code === 0) expected = '';
				if (code === 2) expected = 'Database is up to date, skipping update';
			}
			assert.equal(field.description, expected, 'RPC code ' + code);
		}
	});
}
