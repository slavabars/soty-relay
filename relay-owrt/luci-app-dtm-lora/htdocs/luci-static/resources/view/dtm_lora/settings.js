'use strict';
'require form';
'require rpc';
'require uci';
'require ui';
'require view';

var callInitAction = rpc.declare({
	object: 'luci',
	method: 'setInitAction',
	params: [ 'name', 'action' ],
	expect: { result: false }
});

function validateHost(value) {
	if (!value)
		return _('Expected a host name or IP address');
	return /^[A-Za-z0-9._:-]+$/.test(value) ? true : _('Expected a host name or IP address');
}

function validatePath(value) {
	if (!value)
		return true;
	return value.charAt(0) === '/' ? true : _('Expected an absolute path');
}

function validateDuration(value) {
	if (!value)
		return true;
	return /^[0-9]+(ms|s|m|h)$/.test(value) ? true : _('Expected a duration such as 2s');
}

return view.extend({
	load: function() {
		return uci.load('dtm_lora_gw');
	},

	render: function() {
		var lora = new form.Map('dtm_lora_gw', _('Soty radio'),
			_('Meshtastic LoRa gateway. USB or Wi-Fi; the gateway only relays opaque Soty envelopes.'));
		var gw = lora.section(form.NamedSection, 'gw', 'lora_gw', _('Gateway settings'));
		var o;

		o = gw.option(form.DummyValue, '_warning', _('Important'));
		o.rawhtml = false;
		o.default = _('Back up the router before changing settings. The gateway does not store envelope payloads or keys.');

		o = gw.option(form.Flag, 'enabled', _('Enabled'),
			_('Start the gateway automatically when the router boots.'));
		o.default = '1';
		o.rmempty = false;

		o = gw.option(form.ListValue, 'connection', _('Connection'),
			_('USB uses the Heltec attached to the router; Wi-Fi connects to the node TCP API.'));
		o.value('usb', _('USB'));
		o.value('wifi', _('Wi-Fi'));
		o.default = 'usb';
		o.rmempty = false;

		o = gw.option(form.Value, 'device', _('USB device'),
			_('Serial device for a Heltec V3/V4 connected to the router.'));
		o.default = '/dev/ttyACM0';
		o.placeholder = '/dev/ttyACM0';
		o.depends('connection', 'usb');
		o.validate = function(section_id, value) {
			return validatePath(value);
		};

		o = gw.option(form.Value, 'baud', _('Baud rate'),
			_('Nominal speed; USB CDC ignores it, a real UART does not.'));
		o.datatype = 'range(1200,921600)';
		o.default = '115200';
		o.depends('connection', 'usb');

		o = gw.option(form.Value, 'host', _('Host'),
			_('Meshtastic node address when the gateway connects over Wi-Fi.'));
		o.placeholder = '192.168.1.100';
		o.depends('connection', 'wifi');
		o.validate = function(section_id, value) {
			return validateHost(value);
		};

		o = gw.option(form.Value, 'device_port', _('Device port'),
			_('Meshtastic TCP port on the node (usually 4403).'));
		o.datatype = 'port';
		o.default = '4403';
		o.depends('connection', 'wifi');

		o = gw.option(form.Value, 'listen', _('API listen address'),
			_('LAN address for the local Meshtastic API. Do not expose it to the internet.'));
		o.default = '0.0.0.0';
		o.rmempty = false;

		o = gw.option(form.Value, 'port', _('API port'),
			_('Port the app connects to on the router.'));
		o.datatype = 'port';
		o.default = '4403';
		o.rmempty = false;

		o = gw.option(form.Value, 'status_listen', _('Status listen address'),
			_('Loopback address for the read-only /status endpoint used by this panel.'));
		o.default = '127.0.0.1';
		o.rmempty = false;

		o = gw.option(form.Value, 'status_port', _('Status port'),
			_('Local /status port. Set 0 to disable the panel metrics.'));
		o.datatype = 'range(0,65535)';
		o.default = '4404';
		o.rmempty = false;

		o = gw.option(form.Value, 'max_frame', _('Max frame'),
			_('Largest accepted Meshtastic frame in bytes.'));
		o.datatype = 'range(256,65535)';
		o.default = '4096';

		o = gw.option(form.Value, 'reconnect', _('Reconnect'),
			_('Delay before reopening the device or Wi-Fi link, for example 2s.'));
		o.default = '2s';
		o.validate = function(section_id, value) {
			return validateDuration(value);
		};


		return lora.render().then(function(node) {
			return E('div', {}, [
				node,
				E('p', { 'class': 'cbi-section-descr' }, [
					_('Relay settings are on '),
					E('a', {
						'href': L.url('admin', 'services', 'dtm_relay', 'settings')
					}, _('Services → Soty relay')),
					'.'
				])
			]);
		});
	},

	handleSaveApply: function(ev, mode) {
		return this.super('handleSaveApply', [ev, mode]).then(function() {
			return callInitAction('dtm_lora_gw', 'restart');
		}).then(function(result) {
			if (!result || result.result !== true)
				throw new Error(_('Command failed'));
			ui.addNotification(null,
				E('p', _('Settings saved; the gateway was restarted.')),
				'info');
		}).catch(function(e) {
			ui.addNotification(null,
				E('p', _('Settings saved, but a service did not restart: %s').format(e.message)),
				'warning');
		});
	}
});
