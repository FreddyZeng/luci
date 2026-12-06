/* SPDX-License-Identifier: GPL-3.0-only
 *
 * Copyright (C) 2024 asvow
 */

'use strict';
'require dom';
'require form';
'require fs';
'require network';
'require poll';
'require rpc';
'require uci';
'require view';

const callServiceList = rpc.declare({
	object: 'service',
	method: 'list',
	params: ['name'],
	expect: { '': {} }
});

let loginInFlight = false;

async function getInterfaceSubnets(interfaces = ['lan', 'wan']) {
	try {
		const networks = await network.getNetworks();
		return [...new Set(
			networks
				.filter(ifc => interfaces.includes(ifc.getName()))
				.flatMap(ifc => ifc.getIPAddrs())
				.filter(addr => addr.includes('/'))
				.map(addr => {
					const [ip, cidr] = addr.split('/');
					const ipParts = ip.split('.').map(Number);
					const mask = ~((1 << (32 - parseInt(cidr, 10))) - 1);
					const subnetParts = ipParts.map((part, i) => (part & (mask >> (24 - i * 8))) & 255);
					return `${subnetParts.join('.')}/${cidr}`;
				})
		)];
	} catch (e) {
		return [];
	}
}

function isSafeHttpUrl(url) {
	return typeof url === 'string' && /^https?:\/\/[^\s]+$/i.test(url);
}

async function getStatus() {
	const status = {
		isRunning: false,
		backendState: undefined,
		authURL: undefined,
		displayName: undefined,
		onlineExitNodes: [],
		subnetRoutes: []
	};

	let res;
	try {
		res = await callServiceList('tailscale');
		const instances = res && res.tailscale && res.tailscale.instances;
		status.isRunning = !!(instances && Object.values(instances).some(inst => inst && inst.running));
	} catch (e) {
		return status;
	}

	if (!status.isRunning) {
		return status;
	}

	let tailscaleStatus;
	try {
		const tailscaleRes = await fs.exec('/usr/sbin/tailscale', ['status', '--json']);
		if (tailscaleRes.code !== 0 || !tailscaleRes.stdout) {
			return status;
		}
		tailscaleStatus = JSON.parse(tailscaleRes.stdout);
	} catch (e) {
		return status;
	}

	status.backendState = tailscaleStatus.BackendState;
	status.authURL = isSafeHttpUrl(tailscaleStatus.AuthURL) ? tailscaleStatus.AuthURL : undefined;

	if (status.backendState === 'Running') {
		const userId = tailscaleStatus.Self ? tailscaleStatus.Self.UserID : undefined;
		const userMap = tailscaleStatus.User || {};
		const userInfo = (userId !== undefined && userId !== null)
			? (userMap[userId] || userMap[String(userId)])
			: undefined;
		status.displayName = (userInfo && userInfo.DisplayName)
			? userInfo.DisplayName
			: (tailscaleStatus.Self && tailscaleStatus.Self.HostName) || _('Connected');
	}

	if (tailscaleStatus.Peer) {
		status.onlineExitNodes = Object.values(tailscaleStatus.Peer)
			.flatMap(peer => (peer && peer.ExitNodeOption && peer.Online) ? [peer.HostName] : []);
		status.subnetRoutes = Object.values(tailscaleStatus.Peer)
			.flatMap(peer => (peer && peer.PrimaryRoutes) || []);
	}
	return status;
}

function renderStatusNode(isRunning) {
	return E('em', {}, [
		E('span', { style: 'color:' + (isRunning ? 'green' : 'red') }, [
			E('strong', {}, `${_('Tailscale')} ${isRunning ? _('RUNNING') : _('NOT RUNNING')}`)
		])
	]);
}

function renderLoginNodes(loginStatus, authURL, displayName) {
	if (loginStatus === 'NeedsLogin') {
		if (isSafeHttpUrl(authURL)) {
			return [
				E('a', { href: authURL, target: '_blank', rel: 'noopener noreferrer' }, _('Need to log in'))
			];
		}
		const loginBtn = E('button', {
			type: 'button',
			class: 'btn cbi-button cbi-button-action',
			disabled: loginInFlight ? 'disabled' : null,
			click: function() {
				if (loginInFlight) {
					return;
				}
				loginInFlight = true;
				loginBtn.disabled = true;
				fs.exec('/usr/sbin/tailscale', ['login']).catch(function() {
					// Ignore login exec errors; UI reflects current backendState via poll
				}).finally(function() {
					loginInFlight = false;
				});
			}
		}, loginInFlight ? _('Requesting login URL ...') : _('Need to log in'));
		return [loginBtn];
	}

	if (loginStatus === 'Running') {
		const logoutLink = E('a', {
			style: 'color:green;cursor:pointer',
			id: 'logout_button',
			click: function() {
				if (confirm(_('Are you sure you want to log out and unbind the current device?'))) {
					fs.exec('/usr/sbin/tailscale', ['logout']).catch(function() {
						// Ignore transient logout errors; poll updates login state
					});
				}
			}
		}, _('Log out and Unbind'));
		return [
			E('a', {
				href: 'https://login.tailscale.com/admin/machines',
				target: '_blank',
				rel: 'noopener noreferrer'
			}, displayName || _('Connected')),
			E('br'),
			logoutLink
		];
	}

	return [
		E('span', { style: 'color:orange' }, _('NOT RUNNING'))
	];
}

return view.extend({
	load() {
		return Promise.all([
			uci.load('tailscale'),
			getStatus(),
			getInterfaceSubnets()
		]);
	},

	render(data) {
		let m, s, o;
		const statusData = data[1];
		const interfaceSubnets = data[2];
		const onlineExitNodes = statusData.onlineExitNodes;
		const subnetRoutes = statusData.subnetRoutes;

		m = new form.Map('tailscale', _('Tailscale'), _('Tailscale is a cross-platform and easy to use virtual LAN.'));

		s = m.section(form.TypedSection);
		s.anonymous = true;
		s.render = function() {
			return E('div', { class: 'cbi-section', id: 'status_bar' }, [
				E('p', { id: 'service_status' }, [renderStatusNode(statusData.isRunning)])
			]);
		};

		s = m.section(form.NamedSection, 'settings', 'tailscale');
		s.tab('basic', _('Basic Settings'));

		o = s.taboption('basic', form.Flag, 'enabled', _('Enable'));
		o.default = o.disabled;
		o.rmempty = false;

		o = s.taboption('basic', form.DummyValue, 'login_status', _('Login Status'));
		o.depends('enabled', '1');
		o.renderWidget = function() {
			return E('div', { id: 'login_status_div' }, renderLoginNodes(
				statusData.backendState,
				statusData.authURL,
				statusData.displayName
			));
		};

		o = s.taboption('basic', form.Value, 'port', _('Port'), _('Set the Tailscale port number.'));
		o.datatype = 'port';
		o.default = '41641';
		o.rmempty = false;

		o = s.taboption('basic', form.Value, 'config_path', _('Workdir'), _('The working directory contains config files, audit logs, and runtime info.'));
		o.default = '/etc/tailscale';
		o.rmempty = false;

		o = s.taboption('basic', form.ListValue, 'fw_mode', _('Firewall Mode'));
		o.value('iptables', 'iptables');
		o.value('nftables', 'nftables');
		o.default = 'iptables';
		o.rmempty = false;

		o = s.taboption('basic', form.Flag, 'log_stdout', _('StdOut Log'), _('Logging program activities.'));
		o.default = o.enabled;
		o.rmempty = false;

		o = s.taboption('basic', form.Flag, 'log_stderr', _('StdErr Log'), _('Logging program errors and exceptions.'));
		o.default = o.enabled;
		o.rmempty = false;

		s.tab('advance', _('Advanced Settings'));

		o = s.taboption('advance', form.Flag, 'accept_routes', _('Accept Routes'), _('Accept subnet routes that other nodes advertise.'));
		o.default = o.disabled;
		o.rmempty = false;

		o = s.taboption('advance', form.Value, 'hostname', _('Device Name'), _("Leave blank to use the device's hostname."));
		o.default = '';
		o.rmempty = true;

		o = s.taboption('advance', form.Flag, 'accept_dns', _('Accept DNS'), _('Accept DNS configuration from the Tailscale admin console.'));
		o.default = o.enabled;
		o.rmempty = false;

		o = s.taboption('advance', form.Flag, 'advertise_exit_node', _('Exit Node'), _('Offer to be an exit node for outbound internet traffic from the Tailscale network.'));
		o.default = o.disabled;
		o.rmempty = false;

		o = s.taboption('advance', form.ListValue, 'exit_node', _('Online Exit Nodes'), _('Select an online machine name to use as an exit node.'));
		if (onlineExitNodes.length > 0) {
			o.optional = true;
			onlineExitNodes.forEach(function(node) {
				o.value(node, node);
			});
		} else {
			o.value('', _('No Available Exit Nodes'));
			o.readonly = true;
		}
		o.default = '';
		o.depends('advertise_exit_node', '0');
		o.rmempty = true;

		o = s.taboption('advance', form.DynamicList, 'advertise_routes', _('Expose Subnets'), _('Expose physical network routes into Tailscale, e.g. <code>10.0.0.0/24</code>.'));
		if (interfaceSubnets.length > 0) {
			interfaceSubnets.forEach(function(subnet) {
				o.value(subnet, subnet);
			});
		}
		o.default = '';
		o.rmempty = true;

		o = s.taboption('advance', form.Flag, 'disable_snat_subnet_routes', _('Site To Site'), _('Use site-to-site layer 3 networking to connect subnets on the Tailscale network.'));
		o.default = o.disabled;
		o.depends('accept_routes', '1');
		o.rmempty = false;

		o = s.taboption('advance', form.DynamicList, 'subnet_routes', _('Subnet Routes'), _('Select subnet routes advertised by other nodes in Tailscale network.'));
		if (subnetRoutes.length > 0) {
			subnetRoutes.forEach(function(route) {
				o.value(route, route);
			});
		} else {
			o.value('', _('No Available Subnet Routes'));
			o.readonly = true;
		}
		o.default = '';
		o.depends('disable_snat_subnet_routes', '1');
		o.rmempty = true;

		o = s.taboption('advance', form.MultiValue, 'access', _('Access Control'));
		o.value('ts_ac_lan', _('Tailscale access LAN'));
		o.value('ts_ac_wan', _('Tailscale access WAN'));
		o.value('lan_ac_ts', _('LAN access Tailscale'));
		o.value('wan_ac_ts', _('WAN access Tailscale'));
		o.default = 'ts_ac_lan ts_ac_wan lan_ac_ts';
		o.rmempty = true;

		s.tab('extra', _('Extra Settings'));

		o = s.taboption('extra', form.DynamicList, 'flags', _('Additional Flags'),
			String.format(
				_('List of extra flags. Format: --flags=value, e.g. <code>--exit-node=10.0.0.1</code>. <br> %s for enabling settings upon the initiation of Tailscale.'),
				'<a href="https://tailscale.com/kb/1241/tailscale-up" target="_blank" rel="noopener noreferrer">' + _('Available flags') + '</a>'
			)
		);
		o.default = '';
		o.rmempty = true;

		s = m.section(form.NamedSection, 'settings', 'tailscale');
		s.title = _('Custom Server Settings');
		s.description = String.format(_('Use %s to deploy a private server.'), '<a href="https://github.com/juanfont/headscale" target="_blank" rel="noopener noreferrer">headscale</a>');

		o = s.option(form.Value, 'login_server', _('Server Address'));
		o.default = '';
		o.rmempty = true;

		o = s.option(form.Value, 'authkey', _('Auth Key'));
		o.password = true;
		o.default = '';
		o.rmempty = true;

		if (!this._pollFn) {
			this._pollFn = async function() {
				try {
					const res = await getStatus();
					const serviceView = document.getElementById('service_status');
					const loginView = document.getElementById('login_status_div');
					if (serviceView) {
						dom.content(serviceView, renderStatusNode(res.isRunning));
					}
					if (loginView) {
						dom.content(loginView, renderLoginNodes(res.backendState, res.authURL, res.displayName));
					}
				} catch (e) {
					// Ignore transient poll errors
				}
			};
			poll.add(this._pollFn);
		}

		return m.render();
	}
});
