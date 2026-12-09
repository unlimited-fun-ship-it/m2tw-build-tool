#!/usr/bin/env python3
"""Branch labels and published-run retention for the REX/M2EX pipeline.

Policy: keep the newest KEEP runs overall, the newest KEEP_PER_BRANCH runs of
every source branch (default 1), and any run ids pinned in keep.txt.  A
branches/<slug> symlink always points at the newest kept run for each branch so
the saved build of every branch stays easy to find.

Branch labels come from the source state/manifest (source.branch, recorded by
rex-import-source.sh --branch).  Older manifests without the field fall back to
a name derived from source.input_basename (import-foo -> foo, m2tw-2022 -> 2022).

CLI:
  runs.py label --input NAME [--ref REF]
  runs.py label --manifest MANIFEST
  runs.py prune --root ROOT [--keep N] [--keep-per-branch N] [--dry-run] [--json]
  runs.py list  --root ROOT [--json]
  runs.py sync  --root ROOT [--json]      # migrate legacy index/state, refresh links
"""

import argparse
import json
import os
import re
import shutil
import sys

_LABEL_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$')
_HEADER = ['run_id', 'published_utc', 'config', 'target', 'format',
           'source_commit', 'status', 'branch']
_INDEX_NAME = 'index.tsv'
_BRANCHES_DIR = 'branches'


# --- branch labels ---------------------------------------------------------
def valid_label(label):
    """True when label is safe to pass through git refs and path names."""
    return bool(label) and bool(_LABEL_RE.match(label)) and '..' not in label


def derive_label(input_basename, ref=''):
    """Best-effort branch label from a source name, e.g. import-foo -> foo."""
    name = (input_basename or '').strip()
    for suffix in ('.tar.gz', '.tgz', '.zip', '.tar'):
        if name.lower().endswith(suffix):
            name = name[: -len(suffix)]
            break
    if name.startswith('import-'):
        name = name[len('import-'):]
    if name.startswith('m2tw-'):
        name = name[len('m2tw-'):]
    name = name.strip().strip('/')
    if not name:
        name = (ref or '').strip()
    return name or 'unknown'


def manifest_branch(manifest):
    """Branch label recorded in a run manifest (or legacy fallback)."""
    source = manifest.get('source') or {}
    branch = (source.get('branch') or '').strip()
    if branch:
        return branch
    return derive_label(source.get('input_basename') or '', source.get('ref') or '')


def slug(label):
    """Filesystem-safe, flat version of a branch label."""
    text = re.sub(r'[^A-Za-z0-9._-]+', '_', (label or '').strip())
    text = text.strip('._-')
    return (text or 'unknown')[:80]


# --- scanning --------------------------------------------------------------
def load_runs(root):
    """All published stage-4 runs, newest first."""
    runs_dir = os.path.join(root, 'runs')
    runs = []
    if not os.path.isdir(runs_dir):
        return runs
    try:
        names = sorted(os.listdir(runs_dir))
    except OSError:
        return runs
    for name in names:
        directory = os.path.join(runs_dir, name)
        manifest_path = os.path.join(directory, 'manifest.json')
        if not os.path.isdir(directory) or not os.path.isfile(manifest_path):
            continue
        try:
            with open(manifest_path, encoding='utf-8') as handle:
                manifest = json.load(handle)
        except Exception:
            continue
        if manifest.get('stage') != 4:
            continue
        runs.append({
            'name': name,
            'dir': directory,
            'published_utc': manifest.get('published_utc') or '',
            'branch': manifest_branch(manifest),
            'manifest': manifest,
        })
    runs.sort(key=lambda run: (run['published_utc'], run['name']), reverse=True)
    return runs


def pinned_ids(root):
    path = os.path.join(root, 'keep.txt')
    if not os.path.isfile(path):
        return set()
    pinned = set()
    try:
        with open(path, encoding='utf-8') as handle:
            for line in handle:
                line = line.strip()
                if line and not line.startswith('#'):
                    pinned.add(line)
    except OSError:
        pass
    return pinned


def newest_by_branch(runs):
    newest = {}
    for run in runs:  # newest first, so first seen wins
        newest.setdefault(run['branch'], run)
    return newest


def parse_branch_spec(spec):
    """Parse a retention branch list.

    '*'/'all' -> None (every branch), '' -> empty set (none), otherwise a
    comma-separated set of branch labels.
    """
    text = (spec or '').strip()
    if text in ('*', 'all', 'ALL'):
        return None
    if not text:
        return set()
    labels = {item.strip() for item in text.split(',') if item.strip()}
    for label in labels:
        if not valid_label(label):
            raise ValueError('invalid branch label: %s' % label)
    return labels


def guest_keep(root, spec):
    """Run ids the guest (Windows) outbox may keep: newest host run of each allowed branch."""
    allowed = parse_branch_spec(spec)
    newest = newest_by_branch(load_runs(root))
    keep = {}
    for branch, run in sorted(newest.items()):
        if allowed is None or branch in allowed:
            keep[branch] = run['name']
    return keep


def select_keep(runs, keep_n, pinned, keep_per_branch=1):
    """Run ids to keep: newest keep_n overall, keep_per_branch per branch, pinned.

    ``runs`` must be newest first.  The per-branch rule always keeps at least
    the newest run of every branch (keep_per_branch=1 is the historical
    behaviour); ``keep_n`` runs are kept on top of that and pinned ids are
    always kept.  Returns (keep_set, newest_by_branch).
    """
    if keep_per_branch < 1:
        raise ValueError('keep_per_branch must be >= 1')
    keep = {run['name'] for run in runs[:keep_n]}
    newest = newest_by_branch(runs)
    counts = {}
    for run in runs:  # newest first: the first N runs of a branch are its newest
        branch = run['branch']
        seen = counts.get(branch, 0)
        if seen < keep_per_branch:
            keep.add(run['name'])
            counts[branch] = seen + 1
    for run in runs:
        if run['name'] in pinned:
            keep.add(run['name'])
    return keep, newest


# --- branch links ----------------------------------------------------------
def _atomic_symlink(target, link_path):
    directory = os.path.dirname(link_path)
    tmp = os.path.join(directory, '.%s.tmp.%d' % (os.path.basename(link_path), os.getpid()))
    if os.path.lexists(tmp):
        os.unlink(tmp)
    os.symlink(target, tmp)
    os.replace(tmp, link_path)


def refresh_links(root, newest_runs, dry_run=False):
    """Point branches/<slug> at each branch's newest run; write branches/index.tsv.

    Returns {slug: run_id} for the links that exist (or would be created).
    """
    branches_dir = os.path.join(root, _BRANCHES_DIR)
    links = {}
    rows = []
    for branch in sorted(newest_runs):
        run = newest_runs[branch]
        link_name = slug(branch)
        links[link_name] = run['name']
        manifest = run['manifest']
        rows.append([branch, run['name'], run['published_utc'],
                     (manifest.get('source') or {}).get('commit_short', ''),
                     (manifest.get('request') or {}).get('config', ''),
                     (manifest.get('request') or {}).get('target', '')])
    if dry_run:
        return links
    os.makedirs(branches_dir, exist_ok=True)
    for entry in os.listdir(branches_dir):
        path = os.path.join(branches_dir, entry)
        if entry == _INDEX_NAME:
            continue
        if os.path.islink(path):
            os.unlink(path)
    for branch, run in sorted(newest_runs.items()):
        link_path = os.path.join(branches_dir, slug(branch))
        try:
            _atomic_symlink(os.path.join('..', 'runs', run['name']), link_path)
        except OSError:
            continue
    index_path = os.path.join(branches_dir, _INDEX_NAME)
    tmp = index_path + '.tmp.%d' % os.getpid()
    with open(tmp, 'w', encoding='utf-8') as handle:
        handle.write('branch\trun_id\tpublished_utc\tcommit_short\tconfig\ttarget\n')
        for row in rows:
            handle.write('\t'.join(str(value) for value in row) + '\n')
    os.replace(tmp, index_path)
    return links


# --- retention -------------------------------------------------------------
def prune(root, keep_n=1, keep_per_branch=1, dry_run=False):
    runs = load_runs(root)
    keep, newest = select_keep(runs, keep_n, pinned_ids(root), keep_per_branch)
    kept_runs = {branch: run for branch, run in newest.items() if run['name'] in keep}
    # Report every kept run grouped by branch (newest first), including pins.
    kept_per_branch = {}
    for run in runs:
        if run['name'] in keep:
            kept_per_branch.setdefault(run['branch'], []).append(run['name'])
    removed = []
    for run in runs:
        if run['name'] in keep:
            continue
        removed.append(run['name'])
        if not dry_run:
            shutil.rmtree(run['dir'], ignore_errors=True)
    links = refresh_links(root, kept_runs, dry_run)
    return {
        'kept': [run['name'] for run in runs if run['name'] in keep],
        'removed': removed,
        'keep': keep_n,
        'keep_per_branch': keep_per_branch,
        'kept_per_branch': kept_per_branch,
        'branches': {branch: run['name'] for branch, run in kept_runs.items()},
        'links': links,
        'dry_run': dry_run,
    }


def backfill_source_state(state_path):
    """Add source.branch to a legacy source-latest.json; returns the label."""
    if not state_path or not os.path.isfile(state_path):
        return ''
    try:
        with open(state_path, encoding='utf-8') as handle:
            record = json.load(handle)
    except Exception:
        return ''
    source = record.get('source') if isinstance(record, dict) else None
    if not isinstance(source, dict):
        return ''
    branch = (source.get('branch') or '').strip()
    if not branch:
        branch = derive_label(source.get('input_basename') or '', source.get('ref') or '')
        source['branch'] = branch
        tmp = state_path + '.tmp.%d' % os.getpid()
        with open(tmp, 'w', encoding='utf-8') as handle:
            json.dump(record, handle, indent=2, sort_keys=True)
        os.replace(tmp, state_path)
    return branch


def sync(root, source_state=''):
    """Migrate legacy index.tsv/state.json to branch-aware metadata; refresh links."""
    runs = load_runs(root)
    by_name = {run['name']: run for run in runs}
    index_path = os.path.join(root, _INDEX_NAME)
    rows = []
    if os.path.isfile(index_path):
        try:
            with open(index_path, encoding='utf-8') as handle:
                lines = [line.rstrip('\n') for line in handle]
        except OSError:
            lines = []
        if lines:
            old_header = lines[0].split('\t')
            for line in lines[1:]:
                if not line.strip():
                    continue
                values = line.split('\t')
                # tolerate extra/missing trailing columns
                record = dict(zip(old_header, values))
                if len(values) > len(old_header):
                    record['branch'] = values[-1]
                run_id = record.get('run_id', '')
                branch = record.get('branch', '')
                if not branch and run_id in by_name:
                    branch = by_name[run_id]['branch']
                record['branch'] = branch
                rows.append([record.get(name, '') for name in _HEADER])
    tmp = index_path + '.tmp.%d' % os.getpid()
    with open(tmp, 'w', encoding='utf-8') as handle:
        handle.write('\t'.join(_HEADER) + '\n')
        for row in rows:
            handle.write('\t'.join(str(value) for value in row) + '\n')
    os.replace(tmp, index_path)

    state_path = os.path.join(root, 'state.json')
    latest_branch = ''
    if os.path.isfile(state_path):
        try:
            with open(state_path, encoding='utf-8') as handle:
                state = json.load(handle)
        except Exception:
            state = None
        if isinstance(state, dict) and isinstance(state.get('latest'), dict):
            latest = state['latest']
            run_id = latest.get('run_id', '')
            if not latest.get('branch'):
                if run_id in by_name:
                    latest['branch'] = by_name[run_id]['branch']
                else:
                    latest['branch'] = 'unknown'
            latest_branch = latest.get('branch', '')
            tmp = state_path + '.tmp.%d' % os.getpid()
            with open(tmp, 'w', encoding='utf-8') as handle:
                json.dump(state, handle, indent=2, sort_keys=True)
            os.replace(tmp, state_path)

    source_branch = backfill_source_state(source_state)
    links = refresh_links(root, newest_by_branch(runs))
    return {
        'runs': len(runs),
        'branches': {run['branch']: run['name'] for run in runs},
        'latest_branch': latest_branch,
        'source_branch': source_branch,
        'links': links,
    }


# --- CLI -------------------------------------------------------------------
def main(argv=None):
    parser = argparse.ArgumentParser(description='Branch labels and run retention.')
    sub = parser.add_subparsers(dest='command', required=True)

    label_p = sub.add_parser('label', help='print the branch label for a source/manifest')
    label_p.add_argument('--input', default='')
    label_p.add_argument('--ref', default='')
    label_p.add_argument('--manifest', default='')

    prune_p = sub.add_parser('prune', help='apply the retention policy')
    prune_p.add_argument('--root', required=True)
    prune_p.add_argument('--keep', type=int, default=1)
    prune_p.add_argument('--keep-per-branch', type=int, default=1,
                         help='newest runs to keep per source branch (default 1)')
    prune_p.add_argument('--dry-run', action='store_true')
    prune_p.add_argument('--json', action='store_true')

    list_p = sub.add_parser('list', help='list runs and branch links')
    list_p.add_argument('--root', required=True)
    list_p.add_argument('--json', action='store_true')

    guest_p = sub.add_parser('guest-keep', help='run ids the guest outbox may keep')
    guest_p.add_argument('--root', required=True)
    guest_p.add_argument('--branches', default='2022',
                         help="comma-separated branch labels, '*' for all, '' for none")
    guest_p.add_argument('--check-spec', action='store_true',
                         help='only validate --branches and exit')
    guest_p.add_argument('--json', action='store_true')

    sync_p = sub.add_parser('sync', help='migrate legacy metadata and refresh links')
    sync_p.add_argument('--root', required=True)
    sync_p.add_argument('--source-state', default='')
    sync_p.add_argument('--json', action='store_true')

    args = parser.parse_args(argv)

    if args.command == 'label':
        if args.manifest:
            try:
                with open(args.manifest, encoding='utf-8') as handle:
                    manifest = json.load(handle)
            except Exception as exc:
                print('cannot read manifest: %s' % exc, file=sys.stderr)
                return 3
            print(manifest_branch(manifest))
        else:
            print(derive_label(args.input, args.ref))
        return 0

    if args.command == 'guest-keep':
        try:
            keep = guest_keep(args.root, args.branches)
        except ValueError as exc:
            print(str(exc), file=sys.stderr)
            return 2
        if args.check_spec:
            return 0
        result = {'spec': args.branches, 'branches': keep,
                  'keep': [run_id for run_id in keep.values()]}
        if args.json:
            print(json.dumps(result, indent=2))
        else:
            for branch, run_id in keep.items():
                print('%s\t%s' % (branch, run_id))
        return 0

    if not os.path.isdir(args.root):
        print('artifacts root does not exist: %s' % args.root, file=sys.stderr)
        return 3

    if args.command == 'prune':
        if args.keep < 1:
            print('--keep must be >= 1', file=sys.stderr)
            return 2
        if args.keep_per_branch < 1:
            print('--keep-per-branch must be >= 1', file=sys.stderr)
            return 2
        result = prune(args.root, args.keep, args.keep_per_branch, args.dry_run)
        if args.json:
            print(json.dumps(result, indent=2))
        else:
            label = 'would remove' if args.dry_run else 'removed'
            print('kept (newest %d overall, newest %d per branch, pinned):'
                  % (args.keep, args.keep_per_branch))
            for name in result['kept']:
                print('  %s' % name)
            print('%s:' % label)
            for name in result['removed']:
                print('  %s' % name)
        return 0

    if args.command == 'list':
        runs = load_runs(args.root)
        newest = newest_by_branch(runs)
        result = {
            'runs': [{'run_id': run['name'], 'branch': run['branch'],
                      'published_utc': run['published_utc']} for run in runs],
            'branches': {branch: run['name'] for branch, run in sorted(newest.items())},
        }
        if args.json:
            print(json.dumps(result, indent=2))
        else:
            for branch, run in sorted(result['branches'].items()):
                print('%s\t%s' % (branch, run))
        return 0

    if args.command == 'sync':
        result = sync(args.root, args.source_state)
        if args.json:
            print(json.dumps(result, indent=2))
        else:
            for branch, run_id in sorted(result['branches'].items()):
                print('%s\t%s' % (branch, run_id))
        return 0

    return 2


if __name__ == '__main__':
    sys.exit(main())
