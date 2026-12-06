/* This is free software, licensed under the Apache License, Version 2.0
 *
 * Copyright (C) 2024 Sergey Ponomarev <stokito@gmail.com>
 */

'use strict';
'require view';
'require fs';

function listTunnels() {
	let command = '/usr/bin/cloudflared';
	let commandArgs = ['tunnel', 'list', '-o', 'json'];
	return fs.exec(command, commandArgs).then(function (res) {
		if (res.code === 0) {
			try {
				var parsed = JSON.parse(res.stdout || '[]');
				return { tunnels: Array.isArray(parsed) ? parsed : [], error: null };
			} catch (e) {
				return { tunnels: [], error: e.message };
			}
		} else {
			return {
				tunnels: [],
				error: ((res.stderr || res.stdout || '').trim()) || _('Unable to list tunnels (origincert cert.pem may be absent in Token mode).')
			};
		}
	}).catch(function (err) {
		return { tunnels: [], error: err ? err.message : _('Unable to execute cloudflared.') };
	});
}

return view.extend({
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	load: function () {
		return Promise.all([
			listTunnels()
		]);
	},

	render: function (data) {
		var result = data[0] || { tunnels: [], error: null };
		var tunnels = Array.isArray(result.tunnels) ? result.tunnels : [];

		if (result.error) {
			return E([], [
				E('h2', { 'class': 'section-title' }, _('Tunnels')),
				E('div', { 'class': 'cbi-section' }, [
					E('div', { 'class': 'alert-message warning' }, [
						E('p', {}, _('Tunnel list is unavailable. When running in Token mode without an Origin Certificate (cert.pem), manage tunnels in the Cloudflare Zero Trust dashboard.')),
						E('pre', {}, result.error)
					])
				])
			]);
		}

		if (tunnels.length === 0) {
			return E([], [
				E('h2', { 'class': 'section-title' }, _('Tunnels')),
				E('div', { 'class': 'cbi-section' }, [
					E('em', {}, _('No tunnels found.'))
				])
			]);
		}

		var tunnelRows = tunnels.map(function (tunnel, index) {
			var rowClass = index % 2 === 0 ? 'cbi-rowstyle-1' : 'cbi-rowstyle-2';
			var tunneldate = tunnel.created_at ? new Date(tunnel.created_at).toLocaleString() : '-';
			var conns = Array.isArray(tunnel.connections) ? tunnel.connections : [];
			return E('tr', { 'class': 'tr ' + rowClass }, [
				E('td', {'class': 'td'}, tunnel.name || '-'),
				E('td', {'class': 'td'}, tunnel.id || '-'),
				E('td', {'class': 'td'}, tunneldate),
				E('td', {'class': 'td'}, conns.length)
			]);
		});

		var tunnelTable = [
			E('h3', _('Tunnels Information')),
			E('table', { 'class': 'table cbi-section-table' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', {'class': 'th'}, _('Name')),
					E('th', {'class': 'th'}, _('ID')),
					E('th', {'class': 'th'}, _('Created At')),
					E('th', {'class': 'th'}, _('Connections'))
				]),
				E(tunnelRows)
			])
		];

		var connectionsTables = tunnels.map(function (tunnel) {
			var conns = Array.isArray(tunnel.connections) ? tunnel.connections : [];
			var connectionsTable;
			if (conns.length > 0) {
				var connectionRows = conns.map(function (connection, index) {
					var rowClass = index % 2 === 0 ? 'cbi-rowstyle-1' : 'cbi-rowstyle-2';
					var connectiondate = connection.opened_at ? new Date(connection.opened_at).toLocaleString() : '-';
					return E('tr', { 'class': 'tr ' + rowClass }, [
						E('td', {'class': 'td'}, connection.id || '-'),
						E('td', {'class': 'td'}, connection.origin_ip || '-'),
						E('td', {'class': 'td'}, connectiondate),
						E('td', {'class': 'td'}, connection.colo_name || '-')
					]);
				});

				connectionsTable = E('table', { 'class': 'table cbi-section-table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', {'class': 'th'}, _('Connection ID')),
						E('th', {'class': 'th'}, _('Origin IP')),
						E('th', {'class': 'th'}, _('Opened At')),
						E('th', {'class': 'th'}, _('Data Center'))
					]),
					E(connectionRows)
				]);
			} else {
				connectionsTable = E('div', {'class':'cbi-value center'}, [
					E('em', _('No connections'))
				]);
			}

			return E('div', {'class': 'cbi-section'}, [
				E('h3', _('Connections') + ' ' + (tunnel.name || '')),
				E(connectionsTable)
			]);
		});

		return E([], [
			E('h2', { 'class': 'section-title' }, _('Tunnels')),
			E('div', {'class': 'cbi-section'}, tunnelTable),
			E(connectionsTables)
		]);
	}
});
