#!/usr/bin/env python3
# check: any-runtime
# Links between the Markdown files lead to a file and a heading that are there, and a file named in the code is there too.
import os, re, subprocess, sys

os.chdir(os.environ['ROOT'])
if not os.path.exists('.git'):
    print('git lists the files, and this copy has none')
    sys.exit(77)
files = subprocess.run(['git', 'ls-files', '-z', '-co', '--exclude-standard'], capture_output=True, text=True, check=True).stdout.split('\0')
texts = {}
for file in filter(os.path.isfile, files):
    try:
        with open(file, encoding='utf-8') as f:
            texts[file] = f.read()
    except UnicodeDecodeError:
        pass
names = {os.path.basename(file) for file in texts if file.endswith('.md')}


def anchors(text):
    headings = re.findall(r'^#+ +(.*?) *$', re.sub(r'^```.*?^```', '', text, flags=re.M | re.S), re.M)
    return {re.sub(r'[^\w\- ]', '', h.lower()).replace(' ', '-') for h in headings}


dead = []
for file, text in texts.items():
    dead += [f'{file}: {name}' for name in re.findall(r'(?<![\w*$/{}])(?:docs/)?([a-z][\w-]*\.md)\b', text) if name not in names]
    if not file.endswith('.md'):
        continue
    for link in re.findall(r'\]\(([^)\s]+)\)', re.sub(r'`[^`\n]*`', '', text)):
        path, _, anchor = link.partition('#')
        target = os.path.normpath(os.path.join(os.path.dirname(file), path)) if path else file
        if ':' in link:
            continue
        if not os.path.exists(target) or anchor and anchor not in anchors(texts.get(target, '')):
            dead.append(f'{file}: {link}')
print('\n'.join(sorted(set(dead))) or 'ok')
sys.exit(bool(dead))
