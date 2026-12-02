"""Validate the CI matrix files against the host limits and the cluster layout."""
import itertools
import sys
from pathlib import Path

TESTS = {'check_link', 'vlan_isolation', 'unicast', 'bidir', 'incast', 'multicast', 'filter', 'sizes', 'depth', 'soak', 'gaps',
         'latency', 'messages', 'message_throughput', 'pfc', 'pfc_incast', 'late_receiver'}
# Several senders or receivers share a port only through the switch.
SWITCH_TESTS = {'incast', 'multicast', 'filter', 'pfc_incast'}
# Latency frames return to the own card, through the switch, the pair link or a looped port.
RETURN_TESTS = {'latency', 'messages'}
MESSAGE_TESTS = {'messages', 'message_throughput'}
MODES = {'unicast', 'bidir', 'multicast', 'incast', 'latency'}
TARGETS = {'sw_emu', 'hw_emu'}
TOPOLOGIES = {'loopback', 'direct', 'switch', 'pair'}
MIN_FRAME, MAX_FRAME, MAX_RANKS = 32, 16384, 10
HEADER_BYTES, MAX_MESSAGE = 32, 2**31


def groups(path):
    """Yield one dictionary per matrix combination of one file."""
    for block in path.read_text().split('\n\n'):
        lines = [line.strip() for line in block.splitlines()]
        lines = [line for line in lines if line and not line.startswith('#')]
        if not lines:
            continue
        keys = [line.split('=', 1)[0] for line in lines]
        values = [line.split('=', 1)[1].split(',') for line in lines]
        for combination in itertools.product(*values):
            yield dict(zip(keys, combination))


def numbers(text, name, low, high):
    for item in text.split('+'):
        if not item.isdigit() or not low <= int(item) <= high:
            raise ValueError('{} {} is outside {} to {}'.format(name, item, low, high))
    return [int(item) for item in text.split('+')]


def message_frames(message, size):
    """Frames of one message, every frame carries the headers in front of its share of the payload."""
    if size <= HEADER_BYTES:
        raise ValueError('messages need frames above {} bytes'.format(HEADER_BYTES))
    return -(-message // (size - HEADER_BYTES))


def check_run(combination, keys, optional=frozenset()):
    if not keys <= set(combination) <= keys | optional:
        raise ValueError('unexpected keys {}'.format(sorted(combination)))
    sizes = numbers(combination['SIZES'], 'frame size', MIN_FRAME, MAX_FRAME)
    packets = numbers(combination['PKTS'], 'frame count', 1, 2**32 - 1)
    iterations = numbers(combination['ITERATIONS'], 'iterations', 1, 2**32 - 1)[0]
    frames = 1
    if 'MESSAGES' in combination:
        messages = numbers(combination['MESSAGES'], 'message payload', 1, MAX_MESSAGE)
        frames = max(message_frames(message, size) for message in messages for size in sizes)
    if max(packets) * iterations * frames > 2**32 - 1:
        raise ValueError('frames per sender exceed 32 bits')
    return sizes, packets


def check_topology(topology, ranks, ports):
    """Rank and port rules of the topologies, shared by the hardware and the emulation cases."""
    if topology not in TOPOLOGIES:
        raise ValueError('unknown TOPOLOGY {}'.format(topology))
    if not 1 <= ranks <= MAX_RANKS:
        raise ValueError('RUN_RANKS {} is outside 1 to {}'.format(ranks, MAX_RANKS))
    if topology == 'direct' and ranks % 2:
        raise ValueError('direct links pair the ranks, so they need an even rank count')
    if topology in ('loopback', 'pair') and ranks != 1:
        raise ValueError('{} stays inside one card and runs one rank'.format(topology))
    if not set(ports) <= {'0', '1'} or len(set(ports)) != len(ports):
        raise ValueError('PORTS lists ports 0 and 1 once each')
    if topology == 'pair' and len(ports) != 2:
        raise ValueError('pair connects port 0 with port 1, so it needs both ports')


def main(directory):
    directory = Path(directory)
    paths = [directory / 'hw-run.txt', *sorted(directory.glob('hw-run-*.txt'))]
    for path in paths:
        count = 0
        for combination in groups(path):
            check_run(combination, {'TEST', 'TOPOLOGY', 'RUN_RANKS', 'SIZES', 'PKTS', 'ITERATIONS', 'STRICT'},
                      {'PORTS', 'FIXED_LINKS', 'MESSAGES', 'MAX_FRAME', 'PAUSE', 'SWITCH_LAYOUT'})
            test, topology, ranks = combination['TEST'], combination['TOPOLOGY'], int(combination['RUN_RANKS'])
            ports = combination.get('PORTS', '0').split('+')
            layout = combination.get('SWITCH_LAYOUT')
            if topology == 'switch':
                if layout not in ('shared', 'per_port'):
                    raise ValueError('switch cases require SWITCH_LAYOUT shared or per_port')
                if layout == 'per_port' and test in RETURN_TESTS:
                    raise ValueError('{} needs a shared VLAN between both ports'.format(test))
            elif layout is not None:
                raise ValueError('SWITCH_LAYOUT belongs to switch cases')
            if test == 'vlan_isolation' and (topology != 'switch' or layout != 'per_port' or
                                             len(ports) != 2 or combination['STRICT'] != '1'):
                raise ValueError('vlan_isolation needs per_port switch links, both ports and STRICT=1')
            if test not in TESTS:
                raise ValueError('unknown TEST {}'.format(test))
            check_topology(topology, ranks, ports)
            if ('MESSAGES' in combination) != (test in MESSAGE_TESTS):
                raise ValueError('MESSAGES belongs to the message tests and they need it')
            if combination.get('FIXED_LINKS', '0') not in ('0', '1'):
                raise ValueError('FIXED_LINKS must be 0 or 1')
            if combination.get('FIXED_LINKS') == '1':
                if topology in ('direct', 'pair'):
                    raise ValueError('{} links need the optical switch, fixed links reach only the Ethernet switch'.format(topology))
                if ranks > 3:
                    raise ValueError('fixed links run on one node with three cards')
            if topology == 'switch' and test != 'check_link' and ranks < 2:
                raise ValueError('{} through the switch needs at least two ranks'.format(test))
            if test in SWITCH_TESTS and topology != 'switch':
                raise ValueError('{} shares a port between several ranks, which needs the switch'.format(test))
            if test in RETURN_TESTS and topology == 'direct':
                raise ValueError('{} frames return to the own card, which a direct link does not reach'.format(test))
            if test in RETURN_TESTS and topology == 'switch' and len(ports) != 2:
                raise ValueError('{} sends from one port of a card to its other port, so it needs both ports'.format(test))
            if test == 'pfc_incast' and ranks < 3:
                raise ValueError('incast through the switch needs at least two senders')
            if test == 'filter' and ranks < 3:
                raise ValueError('filter needs a sender, a member and a nonmember')
            if 'MAX_FRAME' in combination:
                numbers(combination['MAX_FRAME'], 'maximum frame size', 64, 9596)
                if topology == 'switch' and int(combination['MAX_FRAME']) > 9216:
                    raise ValueError('the switch limits frames to 9216 bytes')
            if combination.get('PAUSE', '3') != '3':
                raise ValueError('hardware sweeps use PFC priority 3')
            if combination['STRICT'] not in ('0', '1'):
                raise ValueError('STRICT must be 0 or 1')
            count += 1
        print('{}: {} jobs'.format(path.stem, count))
    count = 0
    for combination in groups(directory / 'emu-run.txt'):
        check_run(combination, {'TARGET', 'TOPOLOGY', 'RUN_RANKS', 'MODE', 'SIZES', 'PKTS', 'ITERATIONS'},
                  {'PAUSE', 'RX_INTERVAL', 'EXPECT_PAUSE', 'GROUP_MEMBERS', 'PORTS', 'CROSS_PORTS', 'MESSAGES'})
        topology, ranks = combination['TOPOLOGY'], int(combination['RUN_RANKS'])
        if 'MESSAGES' in combination and combination['MODE'] != 'latency':
            raise ValueError('MESSAGES needs the latency mode')
        if combination.get('PAUSE', '3') != '3':
            raise ValueError('emulation sweeps use PFC priority 3')
        numbers(combination.get('RX_INTERVAL', '1'), 'read interval', 1, 1024)
        if combination.get('EXPECT_PAUSE', 'receivers') not in ('receivers', 'senders', 'both'):
            raise ValueError('EXPECT_PAUSE must be receivers, senders or both')
        if 'GROUP_MEMBERS' in combination:
            members = numbers(combination['GROUP_MEMBERS'], 'group members', 1, MAX_RANKS)[0]
            if combination['MODE'] != 'multicast' or topology != 'switch' or members >= ranks - 1:
                raise ValueError('GROUP_MEMBERS needs multicast through the switch with at least one non-member')
        if combination['TARGET'] not in TARGETS:
            raise ValueError('unknown TARGET {}'.format(combination['TARGET']))
        if combination['MODE'] not in MODES:
            raise ValueError('unknown MODE {}'.format(combination['MODE']))
        ports = combination.get('PORTS', '0').split('+')
        check_topology(topology, ranks, ports)
        if topology == 'direct' and combination['MODE'] not in ('unicast', 'bidir'):
            raise ValueError('direct links take unicast or bidir traffic')
        if topology == 'switch' and ranks < 2:
            raise ValueError('the switch needs at least two ranks')
        if topology in ('loopback', 'pair') and combination['MODE'] not in ('unicast', 'bidir', 'latency'):
            raise ValueError('{} takes unicast, bidir or latency traffic'.format(topology))
        cross = combination.get('CROSS_PORTS', '0')
        if cross not in ('0', '1') or (cross == '1' and len(ports) != 2):
            raise ValueError('CROSS_PORTS needs both ports')
        if combination['MODE'] == 'latency' and topology != 'loopback' and cross != '1':
            raise ValueError('latency frames return to the own card, a looped port or CROSS_PORTS')
        if topology == 'pair' and cross != '1':
            raise ValueError('pair connects port 0 with port 1, so it needs CROSS_PORTS')
        count += 1
    print('emu-run: {} jobs'.format(count))
    builds = list(groups(directory / 'emu-build.txt'))
    for combination in builds:
        if set(combination) != {'TARGET'} or combination['TARGET'] not in TARGETS:
            raise ValueError('unexpected emulation build combination {}'.format(sorted(combination.items())))
    print('emu-build: {} jobs'.format(len(builds)))
    builds = list(groups(directory / 'dcmac-build.txt'))
    versions = {('2024.2', '2.5'), ('2025.1', '3.0')}
    for combination in builds:
        if set(combination) != {'TOOLCHAIN', 'DCMAC', 'BUILD_CPUS'}:
            raise ValueError('unexpected DCMAC build keys')
        if (combination['TOOLCHAIN'], combination['DCMAC']) not in versions or combination['BUILD_CPUS'] != '8':
            raise ValueError('unsupported DCMAC build configuration')
    runs = list(groups(directory / 'dcmac-run.txt'))
    for combination in runs:
        build = {key: combination[key] for key in ('TOOLCHAIN', 'DCMAC', 'BUILD_CPUS')}
        if build not in builds or set(combination) != set(build) | {'PROFILE', 'PAUSE', 'FPGA_NODE'}:
            raise ValueError('DCMAC runs must resolve to exactly one declared build')
        if combination['PROFILE'] not in {'functional', 'performance', 'continuous'}:
            raise ValueError('unknown DCMAC profile')
        if combination['DCMAC'] == '2.5' and combination['PROFILE'] != 'functional':
            raise ValueError('DCMAC 2.5 runs functional coverage only')
        if combination['FPGA_NODE'] != 'fpga1607' or combination['PAUSE'] != '3':
            raise ValueError('DCMAC uses the cabled V80 with PFC priority 3')
    print('dcmac-build: {} jobs, dcmac-run: {} jobs'.format(len(builds), len(runs)))


if __name__ == '__main__':
    try:
        main(sys.argv[1] if len(sys.argv) > 1 else 'ci/matrix')
    except ValueError as error:
        print('invalid matrix: {}'.format(error), file=sys.stderr)
        sys.exit(1)
