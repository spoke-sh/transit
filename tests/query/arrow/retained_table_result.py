"""Decode the original six retained IPC streams independently of the query worker."""
from pathlib import Path

from query.arrow.fuze_logical_arrow import arrow_cell, read_stream
from query.files.fuze_file_query import cell_bytes


def verify(profile):
    files = sorted(profile.parent.glob(profile.name + '.retained-*.arrow'))
    assert files == [Path(f'{profile}.retained-{i}.arrow') for i in range(6)], files
    types = [{'int64': {}}, {'int64': {}}, {'utf8': {}}, {'list': {'type': {'utf8': {}}, 'nullable': True}}]
    schema = None
    ordinal = 0

    def atom(kind, value):
        return {'value': {'atom': {kind: value}}}

    for path in files:
        current, batches = read_stream(path.read_bytes())
        if schema is None:
            schema = current
            assert schema.names == ['id', 'value', 'label', 'names']
        assert schema.equals(current, check_metadata=True)
        assert sum(batch.num_rows for batch in batches) == min(8, 41 - ordinal)
        for batch in batches:
            for row in range(batch.num_rows):
                key = -(2**63) if ordinal == 0 else ordinal
                number = 2**63 - 1 if ordinal == 1 else 2**53 + 1
                expected = (atom('signed', str(key)), {'null': {}} if ordinal % 5 == 0 else atom('signed', str(number)),
                            atom('utf8', 'query'), {'value': {'list': [atom('utf8', '東京'), atom('utf8', 'Ada')]}})
                for column, (cell, descriptor) in enumerate(zip(expected, types, strict=True)):
                    assert arrow_cell(batch.column(column), row, descriptor) == cell_bytes(cell, descriptor), (ordinal, column)
                ordinal += 1
    assert ordinal == 41
    joined_schema, joined_batches = read_stream(Path(f'{profile}.joined.arrow').read_bytes())
    assert joined_schema.names == ['id']
    values = [arrow_cell(batch.column(0), row, types[0]) for batch in joined_batches for row in range(batch.num_rows)]
    assert values == [cell_bytes(atom('signed', '9'), types[0])]
