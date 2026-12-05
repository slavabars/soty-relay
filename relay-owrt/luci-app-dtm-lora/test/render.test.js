'use strict';

// Headless render test for the LuCI views. LuCI itself runs only in a browser,
// so this harness provides the small runtime surface the views use (E, _, uci,
// fs, form, ...). A malformed view or a render that throws on real status data
// fails here instead of only in the router UI.
//
//   node luci-app-dtm-lora/test/render.test.js

const assert = require('assert');
const fs = require('fs');
const path = require('path');

const viewDir = path.join(__dirname, '..', 'htdocs', 'luci-static',
	'resources', 'view', 'dtm_lora');

if (!String.prototype.format) {
	// Mirrors the subset of LuCI's cbi.js format() that the views use.
	String.prototype.format = function(...args) {
		let i = 0;
		return String(this).replace(
			/%(?:-?\d+)?(?:\.(\d+))?([%bcdsufoxXqhjtm])/g,
			(match, precision, type) => {
				if (type === '%')
					return '%';
				const value = args[i++];
				if (type === 'f') {
					const number = parseFloat(value) || 0;
					return precision !== undefined
						? number.toFixed(parseInt(precision, 10))
						: String(number);
				}
				if (type === 'd' || type === 'u')
					return String(Math.floor(Number(value) || 0));
				if (type === 'x')
					return Number(value).toString(16);
				return String(value);
			});
	};
}

function textOf(node) {
	if (node === null || node === undefined)
		return '';
	if (Array.isArray(node))
		return node.map(textOf).join(' ');
	if (typeof node === 'string' || typeof node === 'number')
		return String(node);
	if (node.children !== undefined)
		return textOf(node.children);
	return '';
}

function makeRuntime(options) {
	const notifications = [];
	const optionsSeen = [];
	const pollTimers = [];
	const rpcCalls = [];
	const status = options.status;
	const relay = options.relay;

	function E(tag, attrs, children) {
		if (Array.isArray(tag))
			return tag;
		if (attrs !== undefined && (typeof attrs === 'string' ||
			typeof attrs === 'number' || Array.isArray(attrs) ||
			(attrs && attrs.tag))) {
			children = attrs;
			attrs = {};
		}
		const node = {
			tag: tag,
			attrs: attrs || {},
			children: children === undefined ? [] : children
		};
		node.replaceChildren = function(next) { this.children = next; };
		return node;
	}

	const uciValues = options.uci || {};
	const uci = {
		load: () => Promise.resolve(),
		get: (config, section, option) =>
			uciValues[[config, section, option].join('.')]
	};

	const fileApi = {
		exec_direct: (file) => {
			if (file.indexOf('dtm-lora-status') >= 0)
				return Promise.resolve(JSON.stringify(status));
			if (file.indexOf('dtm-relay-status') >= 0) {
				return relay === null
					? Promise.reject(new Error('helper unavailable'))
					: Promise.resolve(JSON.stringify(relay));
			}
			return Promise.reject(new Error('unexpected helper: ' + file));
		}
	};

	const ui = {
		addNotification: (...args) => notifications.push(args),
		createHandlerFn: (ctx, fn) => fn
	};

	const poll = {
		add: (fn, interval) => { pollTimers.push([fn, interval]); },
		stop: () => {}
	};

	class Option {
		constructor(type, name, title, desc) {
			this.type = type;
			this.name = name;
			this.title = title;
			this.desc = desc;
			this.values = [];
			this.dependsOn = [];
			optionsSeen.push(this);
		}
		value(value, label) { this.values.push([value, label]); return this; }
		depends(option, value) { this.dependsOn.push([option, value]); return this; }
	}

	class Section {
		constructor(type, ...rest) {
			this.type = type;
			this.rest = rest;
			this.options = [];
		}
		option(type, name, title, desc) {
			const option = new Option(type, name, title, desc);
			this.options.push(option);
			return option;
		}
	}

	class Map {
		constructor(config, title, desc) {
			this.config = config;
			this.title = title;
			this.desc = desc;
			this.sections = [];
		}
		section(type, ...rest) {
			const section = new Section(type, ...rest);
			this.sections.push(section);
			return section;
		}
		render() {
			const children = [this.title];
			for (const section of this.sections) {
				children.push(E('h3', {}, section.rest[2] || ''));
				for (const option of section.options) {
					children.push(E('label', {}, option.title));
					if (option.desc !== undefined && option.desc !== null)
						children.push(E('div', {}, option.desc));
					for (const entry of option.values)
						children.push(E('option', {}, entry[1]));
				}
			}
			return Promise.resolve(E('div', { 'class': 'cbi-map' },
				children));
		}
		super() { return Promise.resolve(); }
	}

	const form = {
		Map,
		NamedSection: 'NamedSection',
		DummyValue: 'DummyValue',
		Flag: 'Flag',
		ListValue: 'ListValue',
		Value: 'Value'
	};

	const runtime = {
		E,
		_: (text) => text,
		L: {
			url: (...parts) => '/' + parts.join('/'),
			bind: (fn, ctx) => fn.bind(ctx)
		},
		uci,
		fs: fileApi,
		rpc: {
			declare: (descriptor) => (...args) => {
				rpcCalls.push({ object: descriptor.object,
					method: descriptor.method, args });
				return Promise.resolve({ result: true });
			}
		},
		poll,
		ui,
		form,
		view: { extend: (obj) => obj },
		document: { getElementById: () => null },
		window: { setTimeout: (fn) => fn() },
		notifications,
		optionsSeen,
		pollTimers,
		rpcCalls
	};
	return runtime;
}

function loadView(name, runtime) {
	const source = fs.readFileSync(path.join(viewDir, name + '.js'), 'utf8');
	const factory = new Function('view', 'form', 'uci', 'fs', 'rpc', 'poll',
		'ui', 'L', 'E', '_', 'document', 'window', 'Promise', source);
	return factory(runtime.view, runtime.form, runtime.uci, runtime.fs,
		runtime.rpc, runtime.poll, runtime.ui, runtime.L, runtime.E,
		runtime._, runtime.document, runtime.window, Promise);
}

const runningStatus = {
	ok: true,
	ts: 1796503455214,
	version: '1.7.24+42',
	mode: 'usb',
	endpoint: 'usb /dev/ttyACM0',
	upstream: true,
	client: true,
	uptimeSeconds: 3725,
	opens: 3,
	errors: 1,
	framesIn: 54,
	framesOut: 2,
	bytesIn: 1720,
	bytesOut: 16,
	lastError: 'EOF',
	lastErrorAt: 1796503410000,
	device: {
		nodeNum: 2455041584,
		model: 'HELTEC_V4',
		firmware: '2.7.26.54e0d8d',
		region: 'EU_868',
		preset: 'MEDIUM_FAST',
		bandwidth: 250,
		spreadFactor: 9,
		codingRate: 5,
		hopLimit: 3,
		txPower: 27,
		role: 'CLIENT',
		hasWifi: true
	}
};

const relayStatus = {
	version: '1.7.24+42',
	connections: 2,
	envelopes: 17,
	peers: 3
};

async function overviewWith(status, relay) {
	const runtime = makeRuntime({ status, relay });
	const view = loadView('overview', runtime);
	const data = await view.load();
	const node = view.render(data);
	const text = textOf(node);
	assert.ok(text.length > 0, 'overview rendered nothing');
	assert.ok(!/undefined|NaN|\[object Object\]/.test(text),
		'overview leaked an unresolved value: ' + text);
	return { text, runtime, node };
}

(async function main() {
	const running = await overviewWith(runningStatus, relayStatus);
	for (const expected of ['HELTEC_V4', '2.7.26.54e0d8d', 'EU_868',
		'MEDIUM_FAST', '250 kHz', 'SF9', '4/5', '27 dBm', 'CLIENT',
		'usb /dev/ttyACM0', 'Frames in', '1.7 KiB', 'Last error', 'EOF',
		'1 h 2 min', 'Soty relay', 'Envelopes', 'Radio settings',
		'Open relay panel']) {
		assert.ok(running.text.indexOf(expected) >= 0,
			'overview is missing "' + expected + '": ' + running.text);
	}
	assert.ok(running.text.indexOf('No device metadata yet.') < 0,
		'overview claims missing metadata while the device is known');
	assert.strictEqual(running.runtime.pollTimers.length, 1,
		'overview does not refresh metrics');
	var renderedAgain = running.runtime.pollTimers[0][0]();
	assert.ok(renderedAgain && typeof renderedAgain.then === 'function',
		'poll callback is not awaitable');

	const stopped = await overviewWith({ ok: false, upstream: false }, null);
	for (const expected of ['Stopped', 'Start the gateway to see metrics.',
		'Relay status unavailable.']) {
		assert.ok(stopped.text.indexOf(expected) >= 0,
			'stopped overview is missing "' + expected + '": ' + stopped.text);
	}
	assert.ok(stopped.text.indexOf('HELTEC_V4') < 0,
		'stopped overview shows stale device data');

	const emptyDevice = await overviewWith({
		ok: true,
		upstream: true,
		device: {}
	}, relayStatus);
	assert.ok(emptyDevice.text.indexOf('No device metadata yet.') >= 0,
		'an empty device card has no fallback: ' + emptyDevice.text);

	const runtime = makeRuntime({
		status: runningStatus,
		relay: relayStatus,
		uci: {
			'dtm_lora_gw.gw.enabled': '1',
			'dtm_relay.relay.enabled': '1',
			'dtm_relay.relay.federation': '1'
		}
	});
	const settings = loadView('settings', runtime);
	await settings.load();
	const settingsNode = await settings.render();
	const settingsText = textOf(settingsNode);
	for (const expected of ['Gateway settings', 'Soty radio', 'Soty relay',
		'Connection', 'USB', 'Wi-Fi', 'Host', 'Status port', 'Relay port',
		'Seed addresses']) {
		assert.ok(settingsText.indexOf(expected) >= 0,
			'settings is missing "' + expected + '"');
	}
	assert.ok(!/undefined|NaN/.test(settingsText),
		'settings leaked an unresolved value: ' + settingsText);

	function option(name) {
		return runtime.optionsSeen.filter((o) => o.name === name);
	}
	assert.strictEqual(option('connection').length, 1);
	assert.deepStrictEqual(option('connection')[0].values.map((v) => v[0]),
		['usb', 'wifi']);
	assert.deepStrictEqual(option('device')[0].dependsOn, [['connection', 'usb']]);
	assert.deepStrictEqual(option('host')[0].dependsOn, [['connection', 'wifi']]);
	assert.strictEqual(option('status_port')[0].datatype, 'range(0,65535)');
	assert.strictEqual(option('reconnect')[0].default, '2s');

	assert.strictEqual(option('host')[0].validate('gw', '192.168.1.100'), true);
	assert.notStrictEqual(option('host')[0].validate('gw', 'bad host'), true);
	assert.strictEqual(option('device')[0].validate('gw', '/dev/ttyACM0'), true);
	assert.notStrictEqual(option('device')[0].validate('gw', 'ttyACM0'), true);
	assert.strictEqual(option('reconnect')[0].validate('gw', '250ms'), true);
	assert.notStrictEqual(option('reconnect')[0].validate('gw', '2'), true);
	assert.strictEqual(option('seeds')[0].validate('relay', ''), true);
	assert.strictEqual(option('seeds')[0].validate('relay',
		'wss://soty.su/soty-ws|' + 'a'.repeat(64)), true);
	assert.notStrictEqual(option('seeds')[0].validate('relay',
		'http://soty.su'), true);

	settings.super = () => Promise.resolve();
	await settings.handleSaveApply(null, '0');
	assert.deepStrictEqual(runtime.rpcCalls.map((call) => call.args[0]).sort(),
		['dtm_lora_gw', 'dtm_relay'],
		'Save & Apply must restart both services');
	assert.ok(runtime.notifications.some((entry) =>
		entry[2] === 'info' && /restarted/.test(textOf(entry[1]))),
		'Save & Apply did not report the restarts');

	process.stdout.write('PASS: LuCI views render with live-shaped status\n');
})().catch((error) => {
	process.stderr.write('FAIL: ' + ((error && error.stack) || error) + '\n');
	process.exit(1);
});
