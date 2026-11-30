"""Recover signed Document reads and finite queries through the native storage owner."""
import argparse
import json
import os
from pathlib import Path
from unittest.mock import patch

from storage.providers.cold_storage import ColdStore
from storage.tables.direct_table_service import run


def exercise(node, caller, backend):
    if backend == "local":
        run(node, caller, "retained-documents")
        run(node, caller, "document-pin-refresh")
        return
    with ColdStore(tls=True) as cold:
        config = Path(cold.directory.name) / "document-tier.json"
        config.write_text(json.dumps(cold.native_config()))
        config.chmod(0o600)
        with patch.dict(os.environ, {"TRANSIT_TEST_RETAINED_OBJECT_STORAGE": str(config)}):
            run(node, caller, "retained-documents")
        assert cold.native_data_objects() > 0, "Document recovery did not publish immutable objects"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("node")
    parser.add_argument("caller")
    parser.add_argument("--backend", choices=("s3", "local"), default="s3")
    args = parser.parse_args()
    exercise(args.node, args.caller, args.backend)
