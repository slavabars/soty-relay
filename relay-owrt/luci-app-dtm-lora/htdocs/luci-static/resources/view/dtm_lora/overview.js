'use strict';
'require view';
'require fs';
'require poll';
'require rpc';
'require uci';
'require ui';

var callInitAction = rpc.declare({
	object: 'luci',
	method: 'setInitAction',
	params: [ 'name', 'action' ],
	expect: { result: false }
});

function getStatus() {
	return fs.exec_direct('/usr/libexec/dtm-lora-status', [], 'text').then(function(res) {
		var data;
		try {
			data = JSON.parse(res || '{}');
		}
		catch (e) {
			return { ok: false, error: e.message };
		}
		if (!data || typeof data !== 'object')
			data = { ok: false };
		return data;
	}).catch(function(e) {
		return { ok: false, error: e.message };
	});
}

function getRelay() {
	return fs.exec_direct('/usr/libexec/dtm-relay-status', [], 'text').then(function(res) {
		var data;
		try {
			data = JSON.parse(res || '{}');
		}
		catch (e) {
			return null;
		}
		return (data && typeof data === 'object') ? data : null;
	}).catch(function() {
		return null;
	});
}

function formatUptime(seconds) {
	var s = Number(seconds) || 0;
	var days = Math.floor(s / 86400);
	var hours = Math.floor((s % 86400) / 3600);
	var minutes = Math.floor((s % 3600) / 60);
	if (days > 0)
		return '%d d %d h'.format(days, hours);
	if (hours > 0)
		return '%d h %d min'.format(hours, minutes);
	if (minutes > 0)
		return '%d min'.format(minutes);
	return '%d s'.format(s % 60);
}

function formatBytes(bytes) {
	var n = Number(bytes) || 0;
	if (n >= 1048576)
		return '%.1f MiB'.format(n / 1048576);
	if (n >= 1024)
		return '%.1f KiB'.format(n / 1024);
	return '%d B'.format(n);
}

function formatNumber(value) {
	return String(Number(value) || 0);
}

function metricRow(label, value) {
	return E('tr', { 'class': 'tr' }, [
		E('td', { 'class': 'td left', 'width': '55%' }, label),
		E('td', { 'class': 'td left' }, value)
	]);
}

function metricCard(title, rows) {
	return E('div', { 'class': 'cbi-section' }, [
		E('h3', {}, title),
		E('div', { 'class': 'table' }, [
			E('table', { 'class': 'table' }, rows)
		])
	]);
}

return view.extend({
	load: function() {
		return Promise.all([
			getStatus(),
			getRelay(),
			uci.load('dtm_lora_gw'),
			uci.load('dtm_relay')
		]);
	},

	render: function(data) {
		this.status = data[0] || { ok: false };
		this.relay = data[1];
		this.loraEnabled = uci.get('dtm_lora_gw', 'gw', 'enabled') !== '0';
		this.relayEnabled = uci.get('dtm_relay', 'relay', 'enabled') !== '0';
		var running = this.status.ok === true;
		var self = this;

		var statusNode = E('div', { 'id': 'dtm-lora-status' }, this.renderStatus());
		var actions = E('div', { 'class': 'cbi-page-actions' }, [
			E('button', {
				'class': 'btn cbi-button cbi-button-positive',
				'disabled': running ? '' : null,
				'click': ui.createHandlerFn(this, function() { return self.service('start'); })
			}, _('Start')),
			E('button', {
				'class': 'btn cbi-button cbi-button-reset',
				'disabled': running ? null : '',
				'click': ui.createHandlerFn(this, function() { return self.service('stop'); })
			}, _('Stop')),
			E('button', {
				'class': 'btn cbi-button cbi-button-action',
				'click': ui.createHandlerFn(this, function() { return self.service('restart'); })
			}, _('Restart')),
			E('a', {
				'class': 'btn cbi-button',
				'href': L.url('admin', 'services', 'dtm_lora', 'settings')
			}, _('Radio settings'))
		]);

		poll.add(L.bind(function() {
			return Promise.all([ getStatus(), getRelay() ]).then(L.bind(function(values) {
				this.status = values[0] || { ok: false };
				this.relay = values[1];
				var node = document.getElementById('dtm-lora-status');
				if (node)
					node.replaceChildren(this.renderStatus());
			}, this));
		}, this), 5);

		return E([
			E('h2', {}, _('Soty radio')),
			E('p', { 'class': 'cbi-section-descr' },
				_('Meshtastic LoRa gateway for Soty over USB or Wi-Fi.')),
			statusNode,
			actions
		]);
	},

	renderStatus: function() {
		var s = this.status || {};
		var running = s.ok === true;
		var service = [
			metricRow(_('State'), running
				? E('span', { 'style': 'font-weight:bold;color:#2e7d32' }, _('Running'))
				: E('span', { 'style': 'font-weight:bold;color:#b00020' }, _('Stopped'))),
			metricRow(_('Autostart'), this.loraEnabled ? _('Enabled') : _('Disabled'))
		];

		if (running) {
			service.push(metricRow(_('Version'), s.version || '—'));
			service.push(metricRow(_('Mode'), s.mode === 'wifi' ? _('Wi-Fi') : _('USB')));
			service.push(metricRow(_('Endpoint'), s.endpoint || '—'));
			service.push(metricRow(_('Upstream'), s.upstream ? _('Connected') : _('Disconnected')));
			service.push(metricRow(_('Client'), s.client ? _('Connected') : _('Disconnected')));
			service.push(metricRow(_('Uptime'), formatUptime(s.uptimeSeconds)));
			service.push(metricRow(_('Opens'), formatNumber(s.opens)));
			service.push(metricRow(_('Errors'), formatNumber(s.errors)));
		}
		if (s.lastError)
			service.push(metricRow(_('Last error'), s.lastError));

		var cards = [ metricCard(_('Service'), service) ];

		if (running) {
			var device = s.device || {};
			var deviceRows = [];
			if (device.model)
				deviceRows.push(metricRow(_('Model'), device.model));
			if (device.nodeNum)
				deviceRows.push(metricRow(_('Node'), '0x' + Number(device.nodeNum).toString(16)));
			if (device.firmware)
				deviceRows.push(metricRow(_('Firmware'), device.firmware));
			if (device.region)
				deviceRows.push(metricRow(_('Region'), device.region));
			if (device.preset)
				deviceRows.push(metricRow(_('Preset'), device.preset));
			if (device.bandwidth)
				deviceRows.push(metricRow(_('Bandwidth'),
					'%s kHz'.format(device.bandwidth)));
			if (device.spreadFactor)
				deviceRows.push(metricRow(_('Spread factor'), 'SF%s'.format(device.spreadFactor)));
			if (device.codingRate)
				deviceRows.push(metricRow(_('Coding rate'), '4/%s'.format(device.codingRate)));
			if (device.hopLimit)
				deviceRows.push(metricRow(_('Hop limit'), formatNumber(device.hopLimit)));
			if (device.txPower)
				deviceRows.push(metricRow(_('TX power'), '%s dBm'.format(device.txPower)));
			if (device.role)
				deviceRows.push(metricRow(_('Role'), device.role));
			if (deviceRows.length > 0)
				deviceRows.push(metricRow(_('Wi-Fi'), device.hasWifi ? _('Yes') : _('No')));
			else
				deviceRows.push(metricRow(_('Device'), _('No device metadata yet.')));
			cards.push(metricCard(_('Heltec'), deviceRows));

			cards.push(metricCard(_('Traffic'), [
				metricRow(_('Frames in'), formatNumber(s.framesIn)),
				metricRow(_('Frames out'), formatNumber(s.framesOut)),
				metricRow(_('Bytes in'), formatBytes(s.bytesIn)),
				metricRow(_('Bytes out'), formatBytes(s.bytesOut))
			]));
		}
		else {
			cards.push(E('div', { 'class': 'cbi-section' }, [
				E('p', { 'class': 'cbi-section-descr' },
					_('Start the gateway to see metrics.'))
			]));
		}

		var relay = this.relay;
		var relayRows = [
			metricRow(_('State'), relay && relay.version
				? _('Running') : _('Stopped')),
			metricRow(_('Autostart'), this.relayEnabled ? _('Enabled') : _('Disabled'))
		];
		if (relay && relay.version) {
			relayRows.push(metricRow(_('Version'), relay.version));
			relayRows.push(metricRow(_('Connections'), formatNumber(relay.connections)));
			relayRows.push(metricRow(_('Envelopes'), formatNumber(relay.envelopes)));
			relayRows.push(metricRow(_('Peers'), formatNumber(relay.peers)));
		}
		cards.push(E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Soty relay')),
			E('div', { 'class': 'table' }, [ E('table', { 'class': 'table' }, relayRows) ]),
			E('p', { 'class': 'cbi-section-descr' },
				relay ? _('The router relay is configured in its own panel.')
					: _('Relay status unavailable.')),
			E('a', {
				'class': 'btn cbi-button',
				'href': L.url('admin', 'services', 'dtm_relay', 'settings')
			}, _('Open relay panel'))
		]));

		return E('div', {}, cards);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null,

	service: function(action) {
		poll.stop();
		return callInitAction('dtm_lora_gw', action).then(function(res) {
			if (!res || res.result !== true)
				throw new Error(_('Command failed'));
		}).then(function() {
			return new Promise(function(resolve) {
				window.setTimeout(resolve, 1200);
			});
		}).then(L.bind(function() {
			return getStatus().then(L.bind(function(status) {
				this.status = status;
				var node = document.getElementById('dtm-lora-status');
				if (node)
					node.replaceChildren(this.renderStatus());
				ui.addNotification(null,
					E('p', _('Service action completed: %s').format(action)), 'info');
			}, this));
		}, this)).catch(function(e) {
			ui.addNotification(null,
				E('p', _('Command failed: %s').format(e.message)), 'danger');
		});
	}
});
