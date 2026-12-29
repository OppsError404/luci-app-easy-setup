// rpcd plugin for luci-app-easy-setup.
//
// Only the asynchronous file.exec starts from rpcd's main-loop VM: the worker
// owns its own ubus connection, so its iwinfo/UCI calls cannot self-deadlock
// against the plugin that dispatched it.
//
// This is the trust boundary between a LuCI session and a root worker, so
// arguments are re-validated here, secrets travel only in EASY_SETUP_ARGS
// (never argv, which is world-readable), replies must be bounded JSON, and
// an unfinished migration fails every method closed.
'use strict';

import { connect } from 'ubus';
import * as migration from 'easy_setup.migration';

let bus = connect();

const signatures = {
 get_config:{scope:''},get_ap_config:{},get_radio_config:{},get_radio_capabilities:{},
 status_wan:{fast:false},status_wireless:{},get_channels:{radio:''},get_wan_devices:{},
 get_smart_ap_config:{},get_guest_config:{},status_guest:{},scan_aps:{radio:''},get_wisp_config:{},
 save_wan:{proto:'',device:'',mtu:'',mac:'',peerdns:false,username:'',password:'',ipaddr:'',netmask:'',gateway:'',dns:'',packet_steering:'',wan_ipv6:false,lan_ipv6:false,allservers:false},
 save_wireless:{save_type:'',band:'',radio_sec:'',iface_sec:'',ssid:'',enc:'',key:'',hidden:'',iface_disabled:'',dev_disabled:'',roam:'',isolate:'',wnm:'',channel:'',htmode:'',txpower:'',country:'',noscan:''},
 reconnect_wan:{},delete_iface:{iface_sec:''},save_offload:{flow_offload:false,hw_flow_offload:false},save_pkt_steering:{packet_steering:''},
 save_smart_ap:{old_ssid:'',ssid:'',enc:'',key:'',hidden:'',disabled:'',isolate:'',roam:'',wnm:'',restore_devices:'',disabled_bands:'',is_candidate:false},delete_smart_ap:{ssid:''},save_radio_enabled:{target:'',iface_sec:'',device_sec:'',enabled:''},
 save_wisp:{radio_sec:'',ssid:'',bssid:'',security:'',key:'',channel:'',width:'',rule:'',mtu:'',dns:'',peer_dns:false,phase:''},delete_wisp:{radio_sec:''},verify_wisp:{radio_sec:''},
 save_guest:{band:'',radio_sec:'',iface_sec:'',ssid:'',enc:'',key:'',hidden:'',disabled:'',isolate:'',roam:'',ipaddr:''},delete_guest_band:{iface_sec:'',radio_sec:''},fix_guest_dependencies:{},
 apply_changes:{timeout:90},confirm_changes:{},rollback_changes:{},discard_changes:{},get_apply_status:{},probe_connectivity:{},
};

// Bounds. The request bound matches the historical 64 KiB limit; the reply
// bound keeps a runaway worker from being copied into rpcd's heap.
const MAX_REQUEST = 65536;
const MAX_REPLY = 1048576;
const WORKER = '/usr/share/ucode/easy_setup/worker.uc';
const UCODE = '/usr/bin/ucode';

// `ubus_rpc_session` is injected by LuCI's admin/ubus controller and is part of
// every rpcd signature; it is not part of the caller-visible contract.
const INJECTED = 'ubus_rpc_session';

function args_valid(signature, args) {
	if (type(args) != 'object')
		return false;

	for (let key in keys(args)) {
		if (key == INJECTED)
			continue;
		if (!(key in signature))
			return false;
	}

	return true;
}

function fail(message, extra) {
	return { success: false, error: message, ...(extra || {}) };
}

function reply_value(stdout) {
	if (type(stdout) != 'string' || length(stdout) > MAX_REPLY)
		return null;

	let parsed;

	try {
		parsed = json(trim(stdout));
	}
	catch (e) {
		return null;
	}

	// Both the plugin contract and the frontend assume a JSON object.
	return type(parsed) == 'object' && parsed != null ? parsed : null;
}

let methods = {};

// Checked once when the plugin loads, not per request. Postinst reloads rpcd
// only after activation, so an early reload cannot serve a mixed runtime.
let blocked = false;

try {
	blocked = migration.blocked() == true;
}
catch (e) {
	// An unreadable gate must not open the runtime.
	blocked = true;
}

function register(method, signature) {
	// The declared signature must include the injected session key, otherwise
	// rpcd would reject every call before the handler runs.
	signature[INJECTED] = '';

	methods[method] = {
		args: signature,
		call: (request) => {
			if (blocked)
				return fail('Easy Setup package migration is in progress',
					{ busy: true, retry_ms: 500 });

			let args = request?.args;

			if (!args_valid(signature, args))
				return fail('Invalid Easy Setup arguments');

			let encoded = sprintf('%J', args);

			if (length(encoded) > MAX_REQUEST)
				return fail('Request too large');

			if (!bus)
				return fail('ubus connection unavailable');

			let deferred = bus.defer('file', 'exec', {
				command: UCODE,
				params: [ WORKER, method ],
				env: { EASY_SETUP_ARGS: encoded },
			}, (status, response) => {
				if (status != 0 || !response || response.code != 0) {
					request.reply(fail('Easy Setup worker failed',
						{ code: status || response?.code || 1 }));
					return;
				}

				let result = reply_value(response.stdout);

				request.reply(result ?? fail('Invalid Easy Setup worker response'));
			});

			return deferred || fail('Unable to start Easy Setup worker');
		},
	};
}

for (let method in signatures)
	register(method, signatures[method]);

return { easy_setup: methods };
