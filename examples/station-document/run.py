"""Two disconnected editor processes over one installed declarative Document."""
import argparse
import ctypes
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tests'))
from interfaces.cli.table_console import records
from interfaces.installation.server import Fixture
from interfaces.installation.board_workbench import direct_client
from editors import ExistingKey, Policy, create_login, editor_result, lost_acceptance, schedule


def run(cli, editor):
    assert ctypes.CDLL(None).prctl(36, 1, 0, 0, 0) == 0
    fixture = Fixture(cli, cli, cli)
    fixture.config['executables'] = {}
    fixture.path.write_text(json.dumps(fixture.config))
    success = False
    try:
        fixture.start()
        fixture.ready()
        completion = fixture.console("CREATE DOCUMENT field_notes (id INT64 NOT NULL) WITH (profile='causal_crdt', representation='tree', merge_window_revisions=4);\n")
        record = fixture.record()
        assert len(completion) == 1 and 'error' not in completion[0], completion
        account_dir = fixture.installation / 'sql/accounts' / fixture.console_config()['account']
        principal = json.loads((account_dir / 'account.json').read_text())['principals']['table']
        owner = dict(record['default_table']['connection'], principal=principal)
        signed, _ = direct_client(fixture, record['definition'], owner, account_dir / 'table.seed')
        selected = signed(dict(document_tree_lookup=dict(namespace=1, name='field_notes')))['document_tree_lookup']
        assert selected, completion
        existing, listed, described = fixture.console(
            "CREATE DOCUMENT IF NOT EXISTS field_notes (id INT64);\n"
            "SHOW DOCUMENTS;\nDESCRIBE DOCUMENT field_notes;\n")
        assert existing['completion']['outcome'] == 'unchanged', existing
        assert any('field_notes' in row.values() for row in records(listed)), listed
        assert len(records(described)) == 1 and 'id' in records(described)[0].values(), described
        declaration = selected['declaration']
        obj = dict(kind='domain', id=declaration['properties']['authorization'])
        policy = Policy(fixture)
        schema = policy.inspect(dict(object=obj))['body']['object']['parent']
        database = policy.inspect(dict(object=schema))['body']['object']['parent']
        port = fixture.config['ports']['node']
        target = dict(partition=dict(definition=record['definition'], interpretation=declaration['stored']['declaration']['interpretation'],
                                     partition=0), document=[17]*16)
        configs, roles = {}, {}
        for index, name in enumerate(('left', 'right'), 1):
            directory = fixture.root / name
            directory.mkdir(mode=0o700)
            seed = directory / 'editor.seed'
            with seed.open('x') as file:
                os.chmod(seed, 0o600)
                file.write(os.urandom(32).hex())
            principal = 91000 + index
            role = create_login(policy, 'notes_' + name, principal, ExistingKey(directory, seed).public)
            roles[name] = role
            for parent in (database, schema):
                policy.grant(parent, role, 1)
            policy.grant(obj, role, 15 if name == 'left' else 7)
            configs[name] = dict(catalog=dict(url=f'http://127.0.0.1:{port}', connection=dict(owner, principal=principal, role=None)),
                                 seed_file=str(seed), directory=str(directory), replica=[index]*16, target=target)

        def invoke(role, operation, command, *, service=None, pages=False, error=False):
            config = dict(configs[role], operation=operation, command={command: {}} if isinstance(command, str) else command)
            if service: config['catalog'] = dict(config['catalog'], service_url=service)
            path = Path(config['directory']) / 'editor.json'
            path.write_text(json.dumps(config))
            result = subprocess.run([editor, path], capture_output=True, text=True, timeout=60)
            return editor_result(result, command, pages, error)

        def restart():
            fixture.stop()
            fixture.start()
            fixture.ready()
        schedule(invoke, restart, lambda: policy.revoke(obj, roles['left'], 4),
                 lambda: policy.grant(obj, roles['left'], 4), lambda op: lost_acceptance(port, op))
        extension, = fixture.console("ALTER DOCUMENT field_notes ADD COLUMN author TEXT;\n")
        assert extension['completion']['outcome'] == 'applied', extension
        extended = signed(dict(document_tree_lookup=dict(namespace=1, name='field_notes')))['document_tree_lookup']
        assert extended['declaration']['seed'] == declaration['seed']
        next_definition = extended['declaration']['stored']['declaration']['interpretation']
        assert next_definition['object'] == target['partition']['interpretation']['object'] and next_definition['revision'] == 2
        renamed, = fixture.console("ALTER DOCUMENT field_notes RENAME TO saved_notes;\n")
        assert renamed['completion']['outcome'] == 'applied'
        assert signed(dict(document_tree_lookup=dict(namespace=1, name='field_notes')))['document_tree_lookup'] is None
        restart()
        dropped, absent = fixture.console("DROP DOCUMENT saved_notes;\nDROP DOCUMENT IF EXISTS saved_notes;\n")
        assert dropped['completion']['outcome'] == 'applied' and absent['completion']['outcome'] == 'unchanged'
        assert invoke('left', 102, 'observe')['receipt']['mutation']['accepted_revision'] == 3
        success = True
    finally:
        fixture.cleanup()
        if success: shutil.rmtree(fixture.root)
        else: print(f'Editor proof retained at {fixture.root}', file=sys.stderr)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--profile', choices=('local', 'compose', 'reference'), default='local')
    parser.add_argument('--server', type=Path, default=ROOT / 'zig-out/bin/transit')
    parser.add_argument('--editor', type=Path, default=ROOT / 'zig-out/bin/example-station-document')
    args = parser.parse_args()
    if args.profile == 'local':
        run(args.server.resolve(), args.editor.resolve())
    else:
        from placed import run as run_placed
        run_placed(args.profile)
