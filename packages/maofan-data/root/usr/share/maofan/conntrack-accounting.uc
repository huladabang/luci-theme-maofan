'use strict';

const MISSING_FLOW_TTL = 120;
const MAX_MISSING_FLOWS = 4096;

export function sample_conntrack_flow(baselines, key, rx, tx, mono, previous_owners, ip, mac) {
	let prior = baselines[key];
	baselines[key] = [rx, tx, mono];

	// Late address discovery and a lease changing hands can reveal old
	// counters. A genuinely new flow may only appear in this one sample.
	if (previous_owners && previous_owners[ip] != mac)
		return [0, 0];
	if (!prior)
		return previous_owners ? [rx, tx] : [0, 0];
	if (mono < prior[2] || mono - prior[2] >= MISSING_FLOW_TTL)
		return [0, 0];

	return [
		rx >= prior[0] ? rx - prior[0] : 0,
		tx >= prior[1] ? tx - prior[1] : 0
	];
};

// Large tables are sampled less often to keep CPU low. A TCP entry closed by
// RST lives only 10 s, so stay below that when no nlbwmon ledger covers it.
export function conntrack_poll_gap(count, tick, sole_source) {
	let gap = count > 3000 ? 15 : (count > 800 ? 12 : (count > 300 ? 9 : 3));
	return sole_source ? min(gap, int(9 / tick) * tick) : gap;
};

export function prune_conntrack_flows(baselines, mono) {
	let missing_count = 0;
	for (let key, baseline in baselines) {
		if (baseline[2] == mono)
			continue;
		if (mono - baseline[2] >= MISSING_FLOW_TTL || missing_count >= MAX_MISSING_FLOWS)
			delete baselines[key];
		else
			missing_count++;
	}
};

// nf_conntrack prints the original and reply tuples in this order, even
// for UNREPLIED flows. Keep their counters separate when one is absent.
function field_number(tuple, field) {
	let start = index(tuple, field);
	if (start < 0)
		return null;
	let n = int(substr(tuple, start + length(field)), 10);
	return n >= 0 ? n : null;
}

function conntrack_tuples(line) {
	if (index(line, '\t') >= 0)
		line = replace(line, /\t/g, ' ');
	return split(line, 'src=');
}

function conntrack_endpoints(parts) {
	if (length(parts) < 2)
		return null;
	let orig = split(parts[1], ' ', 3);
	if (!length(orig[1]))
		orig = split(parts[1], /\s+/, 3);
	if (!length(orig[0]) || substr(orig[1], 0, 4) != 'dst=' || length(orig[1]) <= 4)
		return null;
	return {
		src_ip: orig[0],
		dst_ip: substr(orig[1], 4),
		reply_src: split(parts[2] ?? '', ' ', 2)[0]
	};
}

export function parse_conntrack_line(line, details) {
	let parts = conntrack_tuples(line);
	let flow = conntrack_endpoints(parts);
	if (!flow)
		return null;
	let hdr = split(trim(parts[0]), /\s+/);
	if (length(hdr) < 5)
		return null;
	let orig = parts[1], reply = parts[2] ?? '';
	flow.proto = lc(hdr[2]);
	flow.src_port = field_number(orig, ' sport=');
	flow.dst_port = field_number(orig, ' dport=');
	flow.b1 = field_number(orig, ' bytes=');
	flow.b2 = field_number(reply, ' bytes=');
	if (flow.src_port == null)
		flow.icmp_id = field_number(orig, ' id=');
	if (details) {
		flow.timeout = +hdr[4] || 0;
		flow.state = flow.proto == 'tcp' ? (hdr[5] ?? '') : '';
		flow.packets = (field_number(orig, ' packets=') ?? 0) + (field_number(reply, ' packets=') ?? 0);
		flow.assured = index(line, '[ASSURED]') >= 0;
		flow.unreplied = index(line, '[UNREPLIED]') >= 0;
		flow.offload = index(line, '[OFFLOAD]') >= 0 || index(line, '[HW_OFFLOAD]') >= 0;
	}
	return flow;
}

export function conntrack_key(flow, src, dst) {
	return flow.proto + '|' + src + '|' + (flow.src_port ?? flow.icmp_id ?? '') + '|' + dst + '|' + (flow.dst_port ?? '');
}

// The overview only needs addresses. Count distinct endpoints once per
// connection, including the real server behind a forwarded WAN address.
export function count_conntrack_ips(counts, line) {
	let flow = conntrack_endpoints(conntrack_tuples(line));
	if (!flow)
		return;
	let src = flow.src_ip, dst = flow.dst_ip, reply = flow.reply_src;
	counts[src] = (counts[src] ?? 0) + 1;
	if (dst && dst != src)
		counts[dst] = (counts[dst] ?? 0) + 1;
	if (reply && reply != dst && reply != src)
		counts[reply] = (counts[reply] ?? 0) + 1;
}

// Guard against nlbwmon 32-bit counter wraparound on PPE/NSS hardware offload (#52)
const U32_WRAP = 4294967296;
function clean_u32(bytes, pkts) {
	let b = +bytes || 0;
	let p = +pkts || 0;
	if (p >= U32_WRAP && b >= U32_WRAP && b < p * 40) {
		let w = int(p / U32_WRAP);
		b -= w * U32_WRAP;
		if (b < 0)
			b = b % U32_WRAP;
	}
	return b > 0 ? b : 0;
}

export function nlbw_totals(usage) {
	if (type(usage?.columns) != 'array')
		return null;
	let cols = {};
	for (let i, k in usage.columns)
		cols[k] = +i;
	let totals = {};
	for (let row in usage.data ?? []) {
		let mac = lc(row[cols.mac] ?? '');
		if (!mac || mac == '00:00:00:00:00:00')
			continue;
		if (!totals[mac])
			totals[mac] = { rx: 0, tx: 0 };
		totals[mac].rx += clean_u32(row[cols.rx_bytes], row[cols.rx_pkts]);
		totals[mac].tx += clean_u32(row[cols.tx_bytes], row[cols.tx_pkts]);
	}
	return totals;
};
