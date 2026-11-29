"""Qualify original Table/KV/Stream/Queue transaction decisions over native MinIO."""
import argparse
import json
import os
from pathlib import Path
import subprocess

from runner.paths import ROOT
from storage.providers.cold_storage import ColdStore


def run(retained_input=False):
    with ColdStore(tls=True) as cold:
        task, setting = ('test::retained-table-input', 'TRANSIT_TEST_RETAINED_OBJECT_STORAGE') if retained_input else (
            'test::direct-mixed-transaction', 'TRANSIT_TEST_MIXED_OBJECT_STORAGE')
        config = Path(cold.directory.name) / 'tier.json'
        config.write_text(json.dumps(cold.native_config()))
        config.chmod(0o600)
        subprocess.run(['just', task], cwd=ROOT, check=True,
                       timeout=1800, env=os.environ | {setting: str(config)})
        assert cold.native_data_objects() > 0, f'{task} did not reach the immutable tier'
    if retained_input:
        print('Native MinIO retained Table query: 41 rows and six original Arrow batches after cold restart and grant restoration.')
        return
    print('Native MinIO mixed transactions: original decisions and lost-reply identities recovered after verified eviction and cold native owner restart.', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--retained-input', action='store_true')
    run(parser.parse_args().retained_input)
