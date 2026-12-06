/* SPDX-License-Identifier: GPL-3.0-only
 *
 * Copyright (C) 2022 ImmortalWrt.org
 * Copyright (C) 2024 asvow
 */

'use strict';
'require dom';
'require fs';
'require poll';
'require ui';
'require view';

return view.extend({
	async load() {
		const res = await fs.exec('/sbin/ip', ['-s', '-j', 'ad']);
		if (res.code !== 0 || !res.stdout || res.stdout.trim() === '') {
			ui.addNotification(null, E('p', {}, _('Unable to get interface info: %s.').format(res.stderr || res.message || _('Unknown error'))));
			return [];
		}

		try {
			const interfaces = JSON.parse(res.stdout);
			const tailscaleInterfaces = Array.isArray(interfaces)
				? interfaces.filter(iface => iface && typeof iface.ifname === 'string' && /^tailscale[0-9]+/.test(iface.ifname))
				: [];

			return tailscaleInterfaces.map(iface => {
				const parsedInfo = {
					name: iface.ifname
				};

				const addr_info = iface.addr_info || [];
				let linkLocalV6 = null;
				addr_info.forEach(addr => {
					if (addr.family === 'inet' && !parsedInfo.ipv4) {
						parsedInfo.ipv4 = addr.local;
					} else if (addr.family === 'inet6' && addr.local) {
						if (!/^fe80:/i.test(addr.local) && !parsedInfo.ipv6) {
							parsedInfo.ipv6 = addr.local;
						} else if (!linkLocalV6) {
							linkLocalV6 = addr.local;
						}
					}
				});
				if (!parsedInfo.ipv6 && linkLocalV6) {
					parsedInfo.ipv6 = linkLocalV6;
				}

				parsedInfo.mtu = iface.mtu;
				const rx = iface.stats64 && iface.stats64.rx ? iface.stats64.rx.bytes : 0;
				const tx = iface.stats64 && iface.stats64.tx ? iface.stats64.tx.bytes : 0;
				parsedInfo.rxBytes = '%1024mB'.format(rx);
				parsedInfo.txBytes = '%1024mB'.format(tx);

				return parsedInfo;
			});
		} catch (e) {
			ui.addNotification(null, E('p', {}, _('Error parsing interface info: %s.').format(e.message)));
			return [];
		}
	},

	pollData(container) {
		if (this._pollFn) {
			return;
		}
		this._pollFn = async () => {
			if (!container || !document.body.contains(container)) {
				return;
			}
			const data = await this.load();
			dom.content(container, this.renderContent(data));
		};
		poll.add(this._pollFn);
	},

	renderContent(data) {
		if (!Array.isArray(data) || data.length === 0) {
			return E('div', {}, _('No interface online.'));
		}
		const rows = [
			E('tr', { class: 'tr' }, [
				E('th', { class: 'th', colspan: '2' }, _('Network Interface Information'))
			])
		];
		data.forEach(interfaceData => {
			rows.push(
				E('tr', { class: 'tr' }, [
					E('td', { class: 'td left', width: '25%' }, _('Interface Name')),
					E('td', { class: 'td left', width: '25%' }, interfaceData.name)
				]),
				E('tr', { class: 'tr' }, [
					E('td', { class: 'td left', width: '25%' }, _('IPv4 Address')),
					E('td', { class: 'td left', width: '25%' }, interfaceData.ipv4 || '-')
				]),
				E('tr', { class: 'tr' }, [
					E('td', { class: 'td left', width: '25%' }, _('IPv6 Address')),
					E('td', { class: 'td left', width: '25%' }, interfaceData.ipv6 || '-')
				]),
				E('tr', { class: 'tr' }, [
					E('td', { class: 'td left', width: '25%' }, _('MTU')),
					E('td', { class: 'td left', width: '25%' }, interfaceData.mtu)
				]),
				E('tr', { class: 'tr' }, [
					E('td', { class: 'td left', width: '25%' }, _('Total Download')),
					E('td', { class: 'td left', width: '25%' }, interfaceData.rxBytes)
				]),
				E('tr', { class: 'tr' }, [
					E('td', { class: 'td left', width: '25%' }, _('Total Upload')),
					E('td', { class: 'td left', width: '25%' }, interfaceData.txBytes)
				])
			);
		});

		return E('table', { 'class': 'table' }, rows);
	},

	render(data) {
		const content = E([], [
			E('h2', { class: 'content' }, _('Tailscale')),
			E('div', { class: 'cbi-map-descr' }, _('Tailscale is a cross-platform and easy to use virtual LAN.')),
			E('div')
		]);
		const container = content.lastElementChild;

		dom.content(container, this.renderContent(data));
		this.pollData(container);

		return content;
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
