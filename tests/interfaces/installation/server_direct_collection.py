"""Installed automatic collection across owner loss with retained Table history."""
from contextlib import contextmanager
import ctypes
import hashlib
import json
from pathlib import Path
import signal
import subprocess
import sys
import time

from interfaces.installation.server_application_faults import ExistingKey, native, post
from interfaces.installation.server_direct_history import ORIGINAL, prepare_history
from interfaces.installation.server_direct_projection import segment_rows
from interfaces.installation.server_direct_tables import caller_identity, installed_case
from storage.local.collection import Allocation, checkpoint, inventory
from storage.local.collection_reuse import Reuse
from storage.local.wal import metadata, native_record


# Keep new passes ineligible throughout seed and recovery. An active pass must
# resume even when the threshold is raised on restart.
HIGH = 1_000_000


def settings(fixture, threshold):
    node = json.loads((fixture.installation / 'node.json').read_bytes())
    assert node['local_directory'] == str(fixture.installation / 'data/native')
    assert node['storage']['object_storage'] is None
    assert node['storage']['maintenance']['collection_every_records'] == threshold
    assert node['maintenance']['interval_ms'] == 1000 and node['maintenance']['operation_timeout_ms'] == 2000
    return node


def scheduler(fixture, threshold, interval):
    key = ExistingKey(fixture.root, fixture.installation / 'root.seed')
    request = native(key, fixture.record()['realm'], 0, dict(storage={}))
    observed = post(fixture.config['ports']['node'], '/v1/query', request, retry_unavailable=True)['body']['storage']
    assert observed['backend'] == 'local' and observed['object_tier'] is None
    assert observed['settings']['collection_every_records'] == threshold
    activity = observed['maintenance']
    assert activity['enabled'] and activity['interval_ms'] == interval and activity['operation_timeout_ms'] == 2000
    return activity


def check_scheduler(fixture, threshold, interval):
    activity = scheduler(fixture, threshold, interval)
    assert activity['failed_steps'] == 0, activity
    print(f"Scheduler at {interval}ms completed {activity['completed_steps']} steps since reopen", flush=True)


@contextmanager
def node_process(fixture, node, *, clock_fault=None):
    """Run one exclusive owner. Only the clock refusal uses a decorated node."""
    assert fixture.process is None
    path = fixture.root / 'resume.json'
    path.write_text(json.dumps(node))
    command = [fixture.cli, '__transit_role_v1', 'node']
    environment = fixture.environment
    if clock_fault:
        executable, cursor = clock_fault
        command = [executable, '__transit_role_v1', 'node', '__test_native_node']
        environment = dict(environment, TEST_TRANSIT_COLLECTION_CLOCK_CURSOR=str(cursor))
    with (fixture.root / ('clock.log' if clock_fault else 'resume.log')).open('ab') as log:
        with subprocess.Popen([*command, str(path)],
                              cwd=fixture.root, env=environment, stdin=subprocess.DEVNULL,
                              stdout=log, stderr=log) as child:
            try:
                yield child
                assert child.poll() is None
            finally:
                if child.poll() is None:
                    child.kill()
                assert child.wait(timeout=20) == -signal.SIGKILL


@contextmanager
def resume_node(fixture, *, threshold, interval, interrupt=False):
    node = settings(fixture, threshold)
    node['storage']['maintenance']['collection_every_records'] = HIGH
    node['maintenance']['interval_ms'] = interval
    with node_process(fixture, node) as child:
        # After detecting the intent, even one status query can race the unlink.
        if interrupt:
            check_scheduler(fixture, HIGH, interval)
        yield child
        if not interrupt:
            check_scheduler(fixture, HIGH, interval)


def change_grant(fixture, command):
    """Do not let the scheduler consume the pending intent during a grant change."""
    node = settings(fixture, HIGH)
    node['maintenance'] = None
    node['table']['queue_transfers'] = None
    key = ExistingKey(fixture.root, fixture.installation / 'root.seed')
    realm = fixture.record()['realm']
    port = fixture.config['ports']['node']
    with node_process(fixture, node):
        current = post(port, '/v1/query', native(key, realm, 0, dict(storage={})), retry_unavailable=True)
        assert not current['body']['storage']['maintenance']['enabled']
        request = native(key, realm, 0, command, current['principal_sequence'] + 1)
        # A lost reply can retry only this exact signed sequence.
        saved = fixture.root / f"{next(iter(command))}.json"
        saved.write_text(json.dumps(request))
        receipt = post(port, '/v1/command', json.loads(saved.read_text()), retry_unavailable=True)
        assert receipt['position'] == current['position']
    wal = fixture.installation / 'data/native/wal'
    accepted = json.loads(native_record(wal, fixture.record()['definition'], receipt['position'], 5))['operation']
    assert accepted['position'] == receipt['position'] and accepted['next']['position'] == receipt['position'] + 1
    assert accepted['request'] == request['request']


def check_refusals(fixture, reuse, clock_fixture, deadline):
    node = settings(fixture, HIGH)
    maintenance = node['maintenance']
    principal = maintenance['principal']
    public = ExistingKey(fixture.root, maintenance['seed_file']).public
    # Installation's realm-wide admin, effect and delivery permissions.
    grant = dict(subject=principal, public_key=public, permissions=1 | 32 | 128, pid=None)
    for failure, command, fault in (
        ('denied', dict(revoke=principal), None),
        ('clock', dict(grant=grant), (clock_fixture, reuse.cursor)),
    ):
        change_grant(fixture, command)
        reuse.blocked()
        with node_process(fixture, node, clock_fault=fault) as child:
            while True:
                assert child.poll() is None and time.monotonic() < deadline, failure
                activity = scheduler(fixture, HIGH, 1000)
                if activity['failed_steps']:
                    assert activity['last_failure'] == failure, activity
                    break
                time.sleep(.1)
        if fault:
            expected = f'Direct deletion cursor {reuse.cursor}: adjtimex unavailable'
            assert expected in (fixture.root / 'clock.log').read_text().splitlines()
        reuse.blocked()
        print(f'Maintenance {failure} at pending cursor {reuse.cursor}, '
              f"{activity['failed_steps']} failed steps, allocation intact", flush=True)


class Pass:
    def __init__(self, history, seed, item):
        self.root = history.data / 'native'
        self.definition = history.definition
        self.genesis = seed['genesis']
        self.item = item
        self.cursor = seed[item.owner]
        self.queue = self.root / f'{item.owner}-allocations/queue'
        cursor, self.activity, marker = inventory(self.queue, item.owner, self.definition, self.cursor)
        assert cursor == 0 and marker == item.marker
        self.target = None
        self.progress = (0, 0)
        self.intent = False
        self.pending = None
        self.phase = None
        self.started = time.monotonic()
        self.item.verify(self.root)

    def bind(self, state):
        cut = state['cut']
        assert state['phase'] == 'mark' and cut['genesis'] == self.genesis
        assert self.item.epoch < cut['storage_epoch'] and self.cursor < state['inventory_end']
        assert self.activity <= state['source_activity']
        entry = native_record(self.root / 'wal', self.definition, cut['position'] - 1, 5)
        fence = json.loads(entry)['operation']
        assert fence['request']['command'] == {'storage_fence': {}}
        assert fence['next'] == cut
        sample = fence['time']
        assert state['grace_until_ms'] == sample['unix_ms'] + sample['error_ms'] + 360_000
        self.target = {name: state[name] for name in ('cut', 'inventory_end', 'source_activity', 'grace_until_ms')}
        print(f"{self.item.owner} cut {cut['position']} epoch {cut['storage_epoch']}, "
              f"source {state['source_activity']}, allocation {self.cursor}/{state['inventory_end']}, "
              f"grace through {state['grace_until_ms']}", flush=True)

    def observe(self):
        state = checkpoint(self.root, self.item.owner, self.definition)
        if state is None:
            assert self.target is None
            return
        if self.target is None:
            self.bind(state)
        assert all(state[name] == value for name, value in self.target.items()), 'Replaced active collection'
        phase = state['phase']
        rank = {'mark': 0, 'wait': 1, 'sweep': 2, 'deleting': 2, 'complete': 3}[phase]
        if rank == 0:
            position = state['roots']['record'] if self.item.owner == 'native' else state['work']['cursor']
        else:
            position = state['reclaimed_objects'] + state['retained_objects']
        assert (rank, position) >= self.progress, 'Collection progress retreated'
        if rank != self.progress[0]:
            assert rank == self.progress[0] + 1, 'Missed collection phase'
            print(f'{self.item.owner} {phase} after {time.monotonic() - self.started:.2f}s', flush=True)
        pending = state['pending']
        if pending and pending['cursor'] == self.cursor:
            assert pending['allocation'] == self.item.allocation, 'Wrong pending deletion'
            self.intent = True
        if phase == 'complete':
            assert self.intent, 'Missed candidate intent'
        self.phase, self.progress, self.pending = phase, (rank, position), pending

    def failure_note(self):
        # Sweep counters can miss a lost acknowledgement. Keep the actual
        # inventory observation distinct from the last verified checkpoint.
        try:
            _, tail, _ = metadata(self.queue, self.definition, 0)
            cursor, _, _ = inventory(self.queue, self.item.owner, self.definition, tail - 1)
        except Exception as error:
            cursor = f'unavailable ({type(error).__name__})'
        cut = self.target and (self.target['cut']['position'], self.target['cut']['storage_epoch'],
                               self.target['inventory_end'])
        return (f'{self.item.owner} last verified cut={cut} phase={self.phase} progress={self.progress} '
                f'pending={self.pending}, candidate={self.cursor}, observed FIFO cursor={cursor}')

    def check_grace(self):
        assert self.phase == 'wait'
        self.item.verify(self.root)
        assert time.time_ns() // 1_000_000 < self.target['grace_until_ms'], 'Missed reader grace'

    def check_floor(self):
        assert self.progress[0] == 2
        wal = self.root / 'wal'
        _, tail, _ = metadata(wal, self.definition, 0)
        current = json.loads(native_record(wal, self.definition, tail - 1, 5))['operation']['next']
        assert current['genesis'] == self.genesis and current['position'] == tail
        assert current['time_floor_ms'] > self.target['grace_until_ms']
        self.item.verify(self.root)

    def settled(self):
        if self.phase != 'complete':
            return False
        floor, _, cleaned = metadata(self.queue, self.definition, 0)
        return cleaned == floor == self.target['inventory_end']

    def verify(self):
        self.observe()
        assert self.settled()
        self.item.verify(self.root, removed=True)
        _, tail, _ = metadata(self.queue, self.definition, 0)
        cursor, activity, _ = inventory(self.queue, self.item.owner, self.definition, tail - 1)
        assert cursor == self.target['inventory_end'] and activity >= self.target['source_activity']
        print(f'{self.item.owner} consumed {self.cursor} and cleaned through '
              f'{self.target["inventory_end"]}, removed {self.item.key}', flush=True)


def await_phase(child, passes, label, ready, seconds, poll):
    deadline = time.monotonic() + seconds
    while True:
        assert child.poll() is None, (label, child.returncode)
        for owner in passes:
            owner.observe()
        if all(ready(owner) for owner in passes):
            return
        assert time.monotonic() < deadline, (label, [(p.item.owner, p.phase, p.progress) for p in passes])
        time.sleep(poll)


def collect(fixture, history, helper, clock_fixture):
    native = history.data / 'native'
    settings(fixture, HIGH)
    fixture.stop(kill=True)
    for owner in ('native', 'data'):
        assert checkpoint(native, owner, history.definition) is None
    seed = json.loads(subprocess.check_output([helper], cwd=fixture.root, timeout=60))
    block = Allocation(history.definition, seed['epoch'], 'native/b/' + bytes(seed['block']).hex(),
                       b'unpublished native block')
    segment = Allocation(history.definition, seed['epoch'], 'table-segments/unpublished.tseg', b'x' * 65537)
    independent = Allocation(history.definition, seed['epoch'], 'table/untouched.data', b'independent owner bytes')
    independent.verify(native)
    passes = [Pass(history, seed, item) for item in (block, segment)]
    reuse = Reuse(native, history.definition, seed)
    try:
        run_passes(fixture, history, passes, reuse, helper, clock_fixture)
        independent.verify(native)
        fixture.reopen()
        check_scheduler(fixture, HIGH, 1000)
        for owner in passes:
            owner.verify()
        reuse.intact()
    except Exception as error:
        for owner in passes:
            error.add_note(owner.failure_note())
        raise


def run_passes(fixture, history, passes, reuse, helper, clock_fixture):
    maintenance = fixture.config['storage']['maintenance']
    maintenance['collection_every_records'] = 1
    fixture.reopen()
    settings(fixture, 1)
    check_scheduler(fixture, 1, 1000)
    await_phase(fixture.process, passes, 'start', lambda p: p.phase == 'mark', 90, .1)
    fixture.stop(kill=True)
    for owner in passes:
        owner.observe()
        assert owner.phase == 'mark'
        owner.item.verify(owner.root)

    # Shorten only the delay between bounded steps. Original cuts, time
    # samples, signed authority, syncs and per-step timeouts are unchanged.
    with resume_node(fixture, threshold=1, interval=5) as node:
        await_phase(node, passes, 'mark', lambda p: p.phase == 'wait', 360, .1)
    maintenance['collection_every_records'] = HIGH
    fixture.reopen()
    settings(fixture, HIGH)
    check_scheduler(fixture, HIGH, 1000)
    history.recover()
    fixture.stop(kill=True)
    for owner in passes:
        owner.observe()
        owner.check_grace()

    fixture.reopen()
    await_phase(fixture.process, passes, 'time fence', lambda p: p.progress[0] == 2, 420, .5)
    fixture.stop(kill=True)
    for owner in passes:
        owner.check_floor()
    _, direct = passes
    deadline = time.monotonic() + 600
    with resume_node(fixture, threshold=HIGH, interval=40, interrupt=True) as node:
        while True:
            assert node.poll() is None and time.monotonic() < deadline, 'Pending reuse deadline'
            for owner in passes:
                owner.observe()
            if direct.pending and direct.pending['cursor'] == reuse.cursor:
                assert direct.pending['allocation'] == reuse.old.allocation
                break
            assert direct.phase != 'complete', 'Missed reused segment intent'
            time.sleep(.01)
    reuse.stage(fixture.root, helper, direct.target)
    check_refusals(fixture, reuse, clock_fixture, deadline)
    with resume_node(fixture, threshold=HIGH, interval=40) as node:
        await_phase(node, passes, 'sweep', Pass.settled, deadline - time.monotonic(), .01)
        assert time.monotonic() < deadline, 'Sweep exceeded its original deadline'
    for owner in passes:
        owner.verify()
    reuse.settled()


def run(cli, helper, clock_fixture):
    assert ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) == 0
    helper = Path(helper).resolve()
    clock_fixture = Path(clock_fixture).resolve()
    for name, path in (('executable', cli), ('helper', helper), ('clock fixture', clock_fixture), ('driver', __file__)):
        with Path(path).open('rb') as stream:
            print(f'{name} SHA-256 {hashlib.file_digest(stream, "sha256").hexdigest()}', flush=True)

    def collection(fixture):
        key = ExistingKey(fixture.root, fixture.installation / 'caller.seed')
        record = fixture.record()
        print(f"Installed definition {record['definition']}", flush=True)
        identity = caller_identity(fixture, record, key)
        history, bounds = prepare_history(fixture)
        collect(fixture, history, helper, clock_fixture)
        assert caller_identity(fixture, fixture.record(), key) == identity
        assert fixture.record()['default_table'] == record['default_table']
        history.recover()
        native = history.data / 'native'
        (flushed, separate), (merged, combined) = history.pins
        for entry, row in zip(separate, ORIGINAL, strict=True):
            segment_rows(native, history.definition, [entry], flushed.columns, [row])
        segment_rows(native, history.definition, combined, merged.columns, ORIGINAL)
        history.replay(*bounds)
        merged.release()
        assert fixture.direct(dict(snapshot=merged.snapshot), expected=409)['err'] == 'QueryExpired'
        history.pins.pop()
        history.recover()
        history.release(*bounds)

    installed_case(cli, cli, cli, collection, collection_every_records=HIGH)


if __name__ == '__main__':
    run(*sys.argv[1:])
