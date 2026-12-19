"""Refresh the tracked language guides from a local Git mirror. Never run during a site build."""
import argparse
import hashlib
import json
from pathlib import Path
import posixpath
import re
import subprocess
import textwrap

from sdk_checkout import ROOT, pinned_revision

HANDBOOK = ROOT / 'docs/handbook'


def refresh(mirror):
    revision = pinned_revision()

    def git(*args):
        return subprocess.check_output(['git', '-C', mirror, *args], text=True)

    if not re.fullmatch('[0-9a-f]{40}', revision) or git('rev-parse', revision + '^{commit}').strip() != revision:
        raise ValueError('expected a full SDK commit')
    prefix = f'https://github.com/spoke-sh/transit-sdks/blob/{revision}/'
    guides = {}
    for language in git('ls-tree', '-d', '--name-only', revision + ':sdks').splitlines():
        source = f'sdks/{language}/README.md'

        def link(match):
            target, fragment, anchor = match[1].partition('#')
            path = posixpath.normpath(posixpath.join(posixpath.dirname(source), target))
            git('cat-file', '-e', f'{revision}:{path}')
            return f']({prefix}{path}{fragment}{anchor})'

        markdown = git('show', f'{revision}:{source}')
        guides[language] = re.sub(r'\]\((?![a-z]+:|#)([^)]+)\)', link, markdown)

    excerpts = {}
    workload = (HANDBOOK / 'guides/workload-examples.md').read_text()
    for path, snippet in re.findall(r'<!-- source-excerpt: (examples/station-sdk/\S+) -->\n```\w+\n([\s\S]*?)\n```', workload):
        lines = git('show', f'{revision}:{path}').splitlines()
        count = len(snippet.splitlines())
        if not any(textwrap.dedent('\n'.join(lines[i:i + count])) == textwrap.dedent(snippet) for i in range(len(lines))):
            raise ValueError(f'excerpt differs from {path}')
        excerpts[path] = hashlib.sha256(snippet.encode()).hexdigest()

    output = HANDBOOK / 'sdk-guides'
    output.mkdir(exist_ok=True)
    for language, text in guides.items():
        (output / f'{language}.md').write_text(text)
    subprocess.run(['vp', 'fmt', '--write', *(f'sdk-guides/{name}.md' for name in guides)],
                   cwd=HANDBOOK, check=True)
    digests = {name: hashlib.sha256((output / f'{name}.md').read_bytes()).hexdigest() for name in guides}
    metadata = dict(revision=revision, guides=digests, excerpts=excerpts)
    (output / 'sources.json').write_text(json.dumps(metadata, indent=2) + '\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mirror', type=Path)
    refresh(parser.parse_args().mirror)
