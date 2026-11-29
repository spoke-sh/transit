"""Regenerate ANTLR, check complete statements, and compare covered Postgres ASTs."""
import hashlib
import json
import re
from query.sql.reference import ROOT, generate, tree, antlr_ast, pg_ast


def corpus():
    data = json.loads((ROOT / 'contracts/sql/corpus/statements.json').read_text())
    assert data['version'] == 1
    for source in data['upstream']:
        raw = (ROOT / 'contracts/sql/corpus' / source['path']).read_bytes()
        assert hashlib.sha256(raw).hexdigest() == source['sha256']
    for case in data['select']:
        if 'upstream' in case:
            source = case['upstream']
            lines = (ROOT / 'contracts/sql/corpus' / source['path']).read_text().splitlines()
            assert case['sql'] == '\n'.join(lines[source['first_line'] - 1:source['last_line']])
    return data


def documentation_examples():
    from antlr4 import InputStream
    from TransitExtensionsLexer import TransitExtensionsLexer
    from TransitExtensionsParser import TransitExtensionsParser

    grammar = (ROOT / 'contracts/sql/TransitExtensions.g4').read_text()
    extensions = re.search(r'extensionStatement\s*:(.*?);', grammar, re.S).group(1)
    required = set(re.findall(r'\b[a-z]\w*\b', extensions)) | {'selectStatement', 'mutationStatement', 'snapshotClause'}
    covered = set()
    count = 0

    def visit(node):
        if hasattr(node, 'getRuleIndex'):
            covered.add(TransitExtensionsParser.ruleNames[node.getRuleIndex()])
            for child in node.getChildren():
                visit(child)

    directory = ROOT / 'docs/handbook/reference/sql'
    for path in [directory.with_suffix('.md'), *sorted(directory.glob('*.md'))]:
        if path.name == 'application.md':
            continue  # Its complete program uses the separate application grammar proof.
        for block in re.findall(r'^```sql\n(.*?)^```', path.read_text(), re.M | re.S):
            # Split on lexer terminators, preserving semicolons inside strings/comments.
            start = 0
            ends = [token.stop + 1 for token in TransitExtensionsLexer(InputStream(block)).getAllTokens()
                    if token.type == TransitExtensionsLexer.SEMI] + [len(block)]
            for end in ends:
                statement = block[start:end].strip()
                start = end
                if statement:
                    rule = {'parameters': 'parameterTemplate', 'relational': 'relationalQuery', 'authorization': 'authorizationStatement'}.get(path.stem, 'statement')
                    try:
                        parsed = tree(statement, rule)
                    except ValueError as exc:
                        raise ValueError(f'{path.relative_to(ROOT)}: {statement}') from exc
                    visit(parsed)
                    count += 1
    assert required <= covered, f'Missing SQL reference examples: {sorted(required - covered)}'
    print(f'SQL documentation: {count} examples parse; every statement and snapshot suffix covered (syntax only).')


def check():
    import pglast
    from pglast.parser import get_postgresql_version
    assert pglast.__version__ == 'v7.13' and get_postgresql_version() == (17, 7)
    generate()
    data = corpus()
    for case in data['select']:
        actual = antlr_ast(case['sql'])
        assert actual == pg_ast(case['sql']), (case['id'], actual, pg_ast(case['sql']))
    for case in data.get('table_select', []):
        assert antlr_ast(case['sql']) == pg_ast(case['sql']), case
    for case in data['reject']:
        try:
            tree(case['sql'])
        except ValueError:
            assert not case.get('reference', False), case['id']
        else:
            assert case.get('reference', False), f"invalid/out-of-profile syntax accepted: {case['id']}"
        from pglast.parser import parse_sql_json, ParseError
        try:
            parse_sql_json(case['sql'])
            accepted = True
        except ParseError:
            accepted = False
        assert accepted == case['postgres'], case['id']
    for sql in data['extensions']:
        tree(sql)
    for sql in (
        "PUT INTO settings KEY 'id' VALUE ROW('alice', FALSE) IF ABSENT",
        "PUT INTO settings VALUES ('a', $1), (X'62', $2) IF PRESENT",
        "GET FROM settings KEY $1",
        "DELETE FROM settings KEY 'id'",
        "DELETE FROM settings KEYS ('a', X'62')",
        'AUTHORIZE SINK token AS ROLE "Effect Role"',
        'AUTHORIZE SINK token AS ROLE CURRENT_ROLE',
    ):
        tree(sql)
    for invalid in (
        "CREATE SOURCE q FROM HTTP CONNECTION api",
        "CREATE SOURCE q FROM HTTP CONNECTION api WITH (capture_stream='raw')",
        "CREATE SOURCE q FROM HTTP CONNECTION api INTO raw WITH (method='GET')",
        "CREATE SOURCE q FROM HTTP CONNECTION api INTO STREAM raw",
        "CREATE SOURCE q FROM HTTP CONNECTION api INTO STREAM raw WITH ()",
        "CREATE SOURCE q FROM HTTP CONNECTION api INTO STREAM raw WITH (path=SECRET('path'))",
        "REFRESH SOURCE q",
        "ACTIVATE SOURCE q trailing",
        "AUTHORIZE SINK q",
        "RESUME SINK q AS ROLE other",
        "PUT INTO settings KEY 'id'",
        "PUT INTO settings KEY 'id' VALUE DEFAULT",
        "PUT INTO settings VALUES (('id', 1))",
        "GET FROM settings KEY 'id' WHERE TRUE",
        "DELETE FROM settings KEYS ()",
    ):
        try: tree(invalid)
        except ValueError: pass
        else: raise AssertionError(('invalid declaration/workload syntax accepted', invalid))
    for statement in ('SELECT id FROM items', 'SHOW TABLES', 'DESCRIBE items', 'EXPLAIN SELECT id FROM items'):
        tree(statement + " AS OF SNAPSHOT 'selector'")
        tree(statement + " AS OF SNAPSHOT 'selector' IN SCHEMA public")
        tree(statement + " AS OF SNAPSHOT 'selector' IN SCHEMA \"Old Schema\"")
        if statement != 'SHOW TABLES':
            tree(statement + " AS OF SNAPSHOT 'source' PROJECTING TO CURRENT")
            tree(statement + " AS OF SNAPSHOT 'source' IN SCHEMA public PROJECTING TO SNAPSHOT 'target'")
    for invalid in ('FOR SYSTEM_TIME AS OF 240', "DELETE FROM items AS OF SNAPSHOT 'selector'", "SHOW TABLES AS OF SNAPSHOT 'source' PROJECTING TO CURRENT"):
        try: tree(invalid)
        except ValueError: pass
        else: raise AssertionError(('invalid historical syntax accepted', invalid))
    from query.sql.relational import reference_check
    reference_check()
    documentation_examples()
    print(f"SQL grammar: {len(data['select'])} SELECT ASTs agree with libpg_query; "
          f"{sum(not c.get('reference', False) for c in data['reject'])} syntax exclusions; {len(data['extensions'])} extensions; zero ANTLR diagnostics.")
    return data


if __name__ == '__main__':
    check()
