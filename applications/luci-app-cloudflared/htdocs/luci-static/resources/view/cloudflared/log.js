/* This is free software, licensed under the Apache License, Version 2.0
 *
 * Copyright (C) 2024 Hilman Maulana <hilman0.0maulana@gmail.com>
 */

'use strict';
'require fs';
'require ui';
'require view';
'require poll';

function formatLogEntry(logObj) {
	var parsedDate = new Date(logObj.time);
	var formattedTime = isNaN(parsedDate.getTime())
		? String(logObj.time)
		: parsedDate.toISOString().replace('T', ' ').split('.')[0];
	var tunnelIDMessage = logObj.tunnelID ? ', ID: ' + logObj.tunnelID : '';
	var errorMessage = logObj.error ? ', Error: ' + logObj.error : '';
	var ipMessage = logObj.ip ? ', IP: ' + logObj.ip : '';
	var configMessage = logObj.config ? ', Config: ' + JSON.stringify(logObj.config) : '';
	var connectionMessage = logObj.connection ? ', Connection: ' + JSON.stringify(logObj.connection) : '';
	var locationMessage = logObj.location ? ', Location: ' + logObj.location : '';
	var protocolMessage = logObj.protocol ? ', Protocol: ' + logObj.protocol : '';

	return '[' + formattedTime + '] [' + logObj.level + '] : ' + logObj.message + ipMessage + tunnelIDMessage + errorMessage + configMessage + connectionMessage + locationMessage + protocolMessage;
}

return view.extend({
	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	load: function() {
		return Promise.resolve('');
	},

	pollLog: function() {
		var viewEl = document.getElementById('syslog');
		var filterEl = document.getElementById('filter-level');
		var directionEl = document.getElementById('log-direction');
		if (!viewEl) {
			return Promise.resolve('');
		}

		return fs.read('/var/log/cloudflared.log').then(function(res) {
			if (!res || res.trim() === '') {
				viewEl.value = _('Log is empty.');
				return '';
			}

			var logs = res.trim().split('\n').map(function(entry) {
				try {
					var logObj = JSON.parse(entry);
					return logObj && logObj.time && logObj.message && logObj.level
						? formatLogEntry(logObj)
						: '';
				} catch (error) {
					return '';
				}
			}).filter(function(entry) {
				return entry.trim() !== '';
			});

			var filterLevel = filterEl ? filterEl.value : 'all';
			var logDirection = directionEl ? directionEl.value : 'down';

			var filteredLogs;
			if (filterLevel !== 'all') {
				filteredLogs = logs.filter(function(entry) {
					var m = entry.match(/^\[[^\]]*\] \[([^\]]*)\]/);
					var logLevel = m ? m[1].toLowerCase() : '';
					return logLevel.includes(filterLevel.toLowerCase());
				});
			} else {
				filteredLogs = logs.slice();
			}

			if (logDirection === 'up') {
				filteredLogs = filteredLogs.reverse();
			}

			var info = filteredLogs.join('\n');
			viewEl.value = info || _('Log is empty.');
			return info;
		}).catch(function() {
			if (viewEl) {
				viewEl.value = _('Unable to read /var/log/cloudflared.log.');
			}
			return '';
		});
	},

	render: function(info) {
		var self = this;
		var onFilterChange = function() {
			self.pollLog();
		};

		var content = E([], [
			E('h2', { 'class': 'section-title' }, _('Log')),
			E('div', { 'id': 'logs' }, [
				E('label', { 'for': 'filter-level', 'style': 'margin-right: 8px;' }, _('Filter Level:')),
				E('select', { 'id': 'filter-level', 'style': 'margin-right: 8px;', 'change': onFilterChange }, [
					E('option', { 'value': 'all', 'selected': 'selected' }, _('All')),
					E('option', { 'value': 'info' }, _('Info')),
					E('option', { 'value': 'warn' }, _('Warn')),
					E('option', { 'value': 'error' }, _('Error'))
				]),
				E('label', { 'for': 'log-direction', 'style': 'margin-right: 8px;' }, _('Log Direction:')),
				E('select', { 'id': 'log-direction', 'style': 'margin-right: 8px;', 'change': onFilterChange }, [
					E('option', { 'value': 'down', 'selected': 'selected' }, _('Down')),
					E('option', { 'value': 'up' }, _('Up'))
				]),
				E('button', {
					'id': 'download-log',
					'class': 'cbi-button cbi-button-save',
					'click': L.bind(this.handleDownloadLog, this),
					'style': 'margin-bottom: 8px;'
				}, _('Download Log')),
				E('textarea', {
					'id': 'syslog',
					'class': 'cbi-input-textarea',
					'style': 'height: 500px; overflow-y: scroll;',
					'readonly': 'readonly',
					'wrap': 'off',
					'rows': 1
				}, [ info || '' ])
			])
		]);

		if (!this._pollFn) {
			this._pollFn = L.bind(this.pollLog, this);
			poll.add(this._pollFn);
		}

		return content;
	},

	handleDownloadLog: function() {
		var viewEl = document.getElementById('syslog');
		if (!viewEl) {
			return;
		}
		var logs = viewEl.value || '';
		var blob = new Blob([logs], { type: 'text/plain' });
		var url = window.URL.createObjectURL(blob);
		var link = document.createElement('a');
		link.href = url;
		link.download = 'cloudflared.log';
		link.click();
		setTimeout(function() {
			window.URL.revokeObjectURL(url);
		}, 1000);
	}
});
