'use strict';

import {
	sample_conntrack_flow, prune_conntrack_flows, conntrack_poll_gap,
	parse_conntrack_line, conntrack_key, count_conntrack_ips, nlbw_totals
} from '../packages/maofan-data/root/usr/share/maofan/conntrack-accounting.uc';

function expect_delta(delta, rx, tx, label) {
	assert(delta[0] == rx && delta[1] == tx, label);
}

let baselines = {};
let prior_rx = 18000000000;
let prior_tx = 200000000;

expect_delta(sample_conntrack_flow(baselines, 'existing', prior_rx, prior_tx, 0),
	0, 0, 'first observation establishes a baseline without counting old bytes');
for (let mono in [6, 12, 18, 24, 30, 36, 42])
	prune_conntrack_flows(baselines, mono);
expect_delta(sample_conntrack_flow(baselines, 'existing', prior_rx, prior_tx, 48),
	0, 0, 'a reappearing flow with unchanged counters adds zero bytes');
prune_conntrack_flows(baselines, 54);
expect_delta(sample_conntrack_flow(baselines, 'existing', prior_rx + 144, prior_tx + 28, 60),
	144, 28, 'a reappearing flow adds only bytes since last seen');
expect_delta(sample_conntrack_flow(baselines, 'existing', 72, prior_tx + 56, 66),
	0, 28, 'a reset rebaselines only the affected direction');
expect_delta(sample_conntrack_flow(baselines, 'existing', 172, prior_tx + 66, 72),
	100, 10, 'a reset does not lose later increments');
expect_delta(sample_conntrack_flow(baselines, 'unseen', prior_rx, prior_tx, 72),
	0, 0, 'an unseen flow might have started before the current sampling window');
prune_conntrack_flows(baselines, 192);
assert(length(keys(baselines)) == 0, 'old missing baselines expire');
expect_delta(sample_conntrack_flow(baselines, 'existing', prior_rx, prior_tx, 198),
	0, 0, 'a reappearance after expiry establishes a new baseline');
baselines = {};

for (let sequence = 0; sequence < 4100; sequence++)
	sample_conntrack_flow(baselines, 'missing-' + sequence, 1, 1, 200);
sample_conntrack_flow(baselines, 'active', 100, 50, 206);
prune_conntrack_flows(baselines, 206);
assert(length(keys(baselines)) == 4097 && baselines.active != null,
	'only missing flows count toward the cache cap');
expect_delta(sample_conntrack_flow(baselines, 'missing-4099', prior_rx, prior_tx, 212),
	0, 0, 'a reappearance after cache eviction establishes a new baseline');

let client_ip = '10.0.0.2', owners = { '10.0.0.2': 'a' };
expect_delta(sample_conntrack_flow(baselines, 'udp-once', 504, 79, 214, owners, client_ip, 'a'),
	504, 79, 'a one-sample flow on a stable client includes the first bytes');
expect_delta(sample_conntrack_flow(baselines, 'udp-once', 504, 79, 217, owners, client_ip, 'a'),
	0, 0, 'a repeated sample cannot book the same datagram twice');
expect_delta(sample_conntrack_flow(baselines, 'udp-once', 12, 110, 220, owners, client_ip, 'a'),
	0, 31, 'a reset is not a new flow and leaves the other direction intact');
expect_delta(sample_conntrack_flow(baselines, 'udp-once', 1300, 1100, 223, owners, client_ip, 'b'),
	0, 0, 'a lease change starts a fresh baseline even with a cached tuple');
expect_delta(sample_conntrack_flow(baselines, 'late-hint', 1800000000, 700, 224, {}, client_ip, 'a'),
	0, 0, 'a complete dump before address discovery does not establish ownership');
expect_delta(sample_conntrack_flow(baselines, 'incomplete', 604, 25, 225, null, client_ip, 'a'),
	0, 0, 'after an incomplete dump an unseen flow might have been missed');
expect_delta(sample_conntrack_flow(baselines, 'incomplete', 654, 58, 228, owners, client_ip, 'a'),
	50, 33, 'normal deltas resume on the next complete sample');

// A late DHCP hint does not prove the connection just started.
expect_delta(sample_conntrack_flow(baselines, 'late', 1800000000, 700, 214),
	0, 0, 'even a counter below 2 GiB may be old');
expect_delta(sample_conntrack_flow(baselines, 'late', 1800001000, 20, 217),
	1000, 0, 'a TX reset keeps the RX delta');
expect_delta(sample_conntrack_flow(baselines, 'late', 1800001010, 70, 220),
	10, 50, 'both counters advance from the new baseline');

expect_delta(sample_conntrack_flow(baselines, 'late', 1800009010, 900, 340),
	0, 0, 'a long sampling gap expires the baseline even before the next prune');

let dnat = 'ipv4     2 tcp      6 45 ESTABLISHED src=198.51.100.3 dst=203.0.113.8 sport=3080 dport=443 packets=5 bytes=9876543210 ' +
	'src=10.0.0.2 dst=198.51.100.3 sport=8443 dport=3080 packets=1 bytes=700 [ASSURED] [HW_OFFLOAD] mark=0 use=2';
let counts = {};
count_conntrack_ips(counts, dnat);
assert(counts['10.0.0.2'] == 1 && counts['198.51.100.3'] == 1 && counts['203.0.113.8'] == 1,
	'DNAT includes the translated server as well as both original endpoints');
let f = parse_conntrack_line(dnat, true);
assert(f.reply_src == '10.0.0.2' && f.src_port == 3080 && f.dst_port == 443, 'keep original ports and translated address');
assert(f.b1 == 9876543210 && f.b2 == 700 && f.packets == 6, 'separate 64-bit byte counters and combine packets');
assert(f.assured && f.offload && !f.unreplied && f.state == 'ESTABLISHED' && f.timeout == 45, 'TCP status and flags');
let key = conntrack_key(f, f.src_ip, f.dst_ip);
assert(key == 'tcp|198.51.100.3|3080|203.0.113.8|443', 'unchanged TCP graph key');

let udp = 'ipv6     10 udp 17 30 src=2001:db8::1 dst=2001:db8::2 sport=55000 dport=53 [UNREPLIED] ' +
	'src=2001:db8::2 dst=2001:db8::1 sport=53 dport=55000 [OFFLOAD] mark=0';
count_conntrack_ips(counts, udp);
assert(counts['2001:db8::1'] == 1 && counts['2001:db8::2'] == 1, 'ordinary reverse tuple does not double count');
f = parse_conntrack_line(udp, true);
assert(f.proto == 'udp' && f.unreplied && f.offload && !f.assured && f.state == '', 'UDP status');
assert(f.b1 == null && f.b2 == null && f.packets == 0, 'accounting disabled is not an observed zero');

let ping = 'ipv4 2 icmp 1 20 src=10.0.0.2 dst=203.0.113.8 type=8 code=0 id=42 src=203.0.113.8 dst=10.0.0.2 type=0 code=0 id=42 bytes=0';
f = parse_conntrack_line(ping, false);
assert(f.b1 === null && f.b2 === 0 && f.src_port == null, 'do not shift a lone reply counter to the first direction');
assert(conntrack_key(f, f.src_ip, f.dst_ip) == 'icmp|10.0.0.2|42|203.0.113.8|', 'ICMP identifier separates flows');
f = parse_conntrack_line('ipv4 2 udp 17 5 src=10.0.0.2  dst=203.0.113.8\tsport=53 dport=44 src=203.0.113.8 dst=10.0.0.2', true);
assert(f.dst_ip == '203.0.113.8' && f.src_port == 53, 'extra whitespace between fields');
assert(parse_conntrack_line('invalid', false) == null, 'skip incomplete input');

let totals = nlbw_totals({
	columns: ['mac', 'tx_bytes', 'tx_pkts', 'rx_bytes', 'rx_pkts'],
	data: [
		['AA:00:00:00:00:01', 100, 2, 4294967308, 4294967297],
		['aa:00:00:00:00:01', 200, 2, 15, 1],
		['00:00:00:00:00:00', 50, 1, 50, 1]
	]
});
assert(length(keys(totals)) == 1 && totals['aa:00:00:00:00:01'].rx == 27 &&
	totals['aa:00:00:00:00:01'].tx == 300, 'nlbwmon MAC aggregation and 32-bit wrap correction');
assert(nlbw_totals(null) == null, 'unavailable nlbwmon is distinct from an empty traffic table');

assert(conntrack_poll_gap(100, 3, true) == 3 && conntrack_poll_gap(1000, 3, true) == 9 &&
	conntrack_poll_gap(5000, 3, true) == 9, 'conntrack-only sampling stays below the 10 s RST lifetime');
assert(conntrack_poll_gap(1000, 5, true) == 5 && conntrack_poll_gap(1000, 4, true) == 8,
	'the gap is a multiple of the collector tick');
assert(conntrack_poll_gap(1000, 3, false) == 12 && conntrack_poll_gap(5000, 3, false) == 15,
	'nlbwmon systems keep the CPU-saving throttle');

print('conntrack accounting tests passed\n');
