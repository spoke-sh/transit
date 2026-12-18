"""Render reflected browser schemas as TypeScript, including recursive references."""
import json
import re


def ts(schema, references):
    if '$ref' in schema:
        reference = schema['$ref']
        if reference not in references:
            raise ValueError(f'Unresolved schema reference {reference}')
        return references[reference]
    if 'const' in schema:
        return json.dumps(schema['const'])
    if 'anyOf' in schema or 'oneOf' in schema:
        return '(' + ' | '.join(ts(item, references) for item in schema.get('anyOf', schema.get('oneOf'))) + ')'
    if 'enum' in schema:
        return ' | '.join(json.dumps(item) for item in schema['enum'])
    kind = schema['type']
    if kind in ('integer', 'number'):
        return 'number'
    if kind in ('null', 'boolean', 'string'):
        return kind
    if kind == 'array':
        return f"Array<{ts(schema['items'], references)}>"
    if kind == 'object':
        required = schema.get('required', [])
        fields = (f"{json.dumps(k)}{'' if k in required else '?'}: {ts(v, references)}"
                  for k, v in schema.get('properties', {}).items())
        return '{ ' + '; '.join(fields) + ' }'
    raise ValueError(f'Unsupported schema type {kind}')


def declarations_at(roots):
    """Render roots embedded at exact JSON pointers in one enclosing document."""
    definitions = {}
    names = set()

    def add(pointer, name, schema):
        if not re.fullmatch(r'[A-Za-z_][A-Za-z_0-9]*', name) or name in names:
            raise ValueError(f'Invalid or repeated reflected type name {name}')
        names.add(name)
        definitions[pointer] = (name, schema)
        for child, value in schema.get('$defs', {}).items():
            add(f'{pointer}/$defs/{child}', f'{name}_{child}', value)

    for pointer, (name, schema) in roots.items():
        add(pointer, name, schema)
    references = {pointer: name for pointer, (name, _) in definitions.items()}
    return '\n'.join(f'export type {name} = {ts(schema, references)};'
                     for name, schema in definitions.values()) + '\n'
