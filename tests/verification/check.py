"""Validate proof ownership and reviewed limit classifications without a deployment."""
import hashlib
import json
from pathlib import Path
import re

from runner.paths import ROOT
from runner.task_coverage import read_recipes, validate_ownership, validate_required_tiers

DIRECTORY = Path(__file__).resolve().parent


def read(name, directory=DIRECTORY):
    value = json.loads((directory / name).read_text())
    assert value["version"] == 1, f"unsupported {name}"
    return value


def validate(suite, invariants, limits, recipes):
    assert suite["environments"].keys() == suite["lanes"].keys(), "unowned lane environment"
    for environment in suite["environments"].values():
        assert environment["shell"] and isinstance(environment["prepare"], list)
        assert all(command and all(isinstance(arg, str) for arg in command)
                   for command in environment["prepare"]), environment
    for tier, lanes in suite["tiers"].items():
        assert lanes and len(lanes) == len(set(lanes)), tier
        assert set(lanes) <= suite["lanes"].keys(), tier
    tasks, nesting = validate_ownership(suite, recipes)
    validate_required_tiers(suite, invariants, nesting)
    identifiers = set()
    for item in invariants["invariants"]:
        assert item["id"] not in identifiers, f"duplicate invariant: {item['id']}"
        identifiers.add(item["id"])
        for field in ("claim", "profile", "scenarios", "limits", "tasks", "implementation"):
            assert item[field], (item["id"], field)
        assert set(item["tasks"]) <= set(tasks), item["id"]
        for path in [item["owner"], *item["implementation"]]:
            if path.startswith("transit-sdks/"):
                # The paired SDK inventory checks its files against this same revision.
                relative = Path(path).relative_to("transit-sdks")
                assert ".." not in relative.parts and relative.parts[0] in {"bindings", "sdks", "tests"}, path
            else:
                assert (ROOT / path).is_file(), (item["id"], path)
        if item["model"] is not None:
            assert (ROOT / item["model"]).is_file(), item["id"]
    seen = set()
    for item in limits["limits"]:
        key = item["source"], item["symbol"]
        assert key not in seen, key
        seen.add(key)
        assert item["classification"] in {
            "total-cardinality", "operation", "working-set", "encoding", "quota-ceiling",
        }, key
        expression = re.search(r"pub const " + re.escape(item["symbol"]) +
                               r"(?:\s*:\s*\w+)?\s*=\s*([^;]+);", (ROOT / item["source"]).read_text())
        assert expression and expression[1] == item["expression"], f"review changed bound: {key}"
    # New max_* constants in these critical profiles need an explicit review.
    for source in {item["source"] for item in limits["limits"]}:
        for symbol in re.findall(r"pub const (max_\w+)(?:\s*:.*?)?\s*=", (ROOT / source).read_text()):
            assert (source, symbol) in seen, f"unclassified bound: {source}:{symbol}"
    for item in limits["identities"]:
        assert item["anchor"] in (ROOT / item["source"]).read_text(), item
    removed = {(item['source'], item['symbol']) for item in limits['removed_bounds']}
    assert len(removed) == len(limits['removed_bounds'])
    for source, symbol in removed:
        path = ROOT / source
        assert not path.exists() or not re.search(r"pub const " + re.escape(symbol) + r"\b", path.read_text()), (source, symbol)
    replacements = set()
    for item in limits['collections']:
        if item['replaces'] is not None:
            key = item['replaces']['source'], item['replaces']['symbol']
            assert key in removed and key not in replacements, key
            replacements.add(key)
        assert item['status'] in {'paged', 'segmented'} and item['meaning'], item
        assert item['anchor'] in (ROOT / item['source']).read_text(), item
    assert replacements == removed, f'unreviewed removed bound: {removed - replacements}'
    schema = json.loads((ROOT / 'contracts/transit-v1.schema.json').read_text())
    # Definition cutovers also change the raw SDK's canonical signing vectors.
    # Catch an edited request with a stale digest before building native callers.
    for case in read('sdk-operations-v1.json', ROOT / 'tests/fixtures/native')['cases']:
        document = json.loads(case['canonical'])
        assert document['definition'] == schema['x-transit']['definition'], case['name']
        assert json.dumps(document, separators=(',', ':')) == case['canonical'], case['name']
        assert hashlib.sha256((case['domain'] + case['canonical']).encode()).hexdigest() == case['sha256'], case['name']
    for name in ('Request', 'Query'):
        principal = schema['$defs'][name]['properties']['principal']
        assert principal['maximum'] == (1 << 53) - 1, principal

def main():
    suite = json.loads((ROOT / "tests/runner/suite.json").read_text())
    assert suite["version"] == 1, "unsupported suite.json"
    invariants, limits = [read(name) for name in ("invariants.json", "limits.json")]
    recipes = read_recipes(ROOT)
    validate(suite, invariants, limits, recipes)
    # Fail closed on lost ownership or silently changed implementation ceilings.
    import copy
    broken = copy.deepcopy(suite)
    broken["lanes"]["core"].append("test::missing-proof")
    try:
        validate(broken, invariants, limits, recipes)
    except AssertionError:
        pass
    else:
        raise AssertionError("unowned proof passed")
    broken = copy.deepcopy(limits)
    broken["limits"][0]["expression"] = "unreviewed change"
    try:
        validate(suite, invariants, broken, recipes)
    except AssertionError:
        pass
    else:
        raise AssertionError("limit drift passed")
    broken = copy.deepcopy(limits)
    broken['collections'].pop()
    try:
        validate(suite, invariants, broken, recipes)
    except AssertionError:
        pass
    else:
        raise AssertionError('missing current collection owner passed')
    print(f"Verification catalog: {len(invariants['invariants'])} invariants, "
          f"{len(limits['limits'])} classified bounds, and all task owners checked.")


if __name__ == "__main__":
    main()
