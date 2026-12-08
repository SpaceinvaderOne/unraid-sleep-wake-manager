#!/usr/bin/env python3
"""Offline manifest runner. Requires macOS sandbox-exec; no unsafe fallback.

Only paths are rewritten in expanded INLINE text. The real rc wrapper is used
with an inert daemon. Package management, RTC, process lookup and at are stubs.
GNU grep -P and sed -i syntax is adapted for the Mac, not installer decisions.
Scratch directories are retained for inspection, never recursively cleaned up.
"""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

NAME = 'sleep.wake.manager'
REPO = Path(__file__).resolve().parent.parent


def stub():
    root = Path(os.environ['LIFECYCLE_ROOT']).resolve()
    cmd, args = Path(sys.argv[0]).name, sys.argv[1:]
    if cmd == 'sleepwake':
        cmd = 'daemon'
    def safe(value):
        p = Path(value).resolve()
        if root not in p.parents:
            raise RuntimeError('refusing path outside scratch: ' + value)
        return p
    def log(text):
        with (root / 'calls').open('a') as f:
            f.write(text + '\n')
    if cmd in ('daemon', 'rtcwake', 'removepkg', 'at', 'pgrep', 'sleep'):
        log(cmd + ' ' + ' '.join(args))
        if cmd == 'daemon' and args[:1] == ['maintenance']:
            assert args[1] in ('begin', 'ready', 'install-open')
            if args[1] != 'install-open':
                assert len(args) == 3 and args[2].isdigit()
            else:
                assert len(args) == 2
            return 1 if (root / ('fail-' + args[1])).exists() else 0
        if cmd == 'pgrep':
            return 0 if (root / 'process-active').exists() else 1
        if cmd == 'at':
            assert args[:2] == ['-M', '-f'] and args[3:] == ['now']
            staged = safe(args[2])
            # Capture rather than start: run this job separately after post-install.
            shutil.copyfile(staged, root / 'queued.sh')
        if cmd == 'removepkg':
            assert args == [NAME]
        if cmd == 'rtcwake':
            assert args == ['-m', 'disable']
        return 0
    if cmd == 'md5sum':
        p = safe(args[0])
        if not p.exists():
            return 1
        print(hashlib.md5(p.read_bytes()).hexdigest(), p)
        return 0
    if cmd == 'grep' and '-Po' in args:
        pattern = args[1]
        text = safe(args[2]).read_text() if len(args) > 2 else sys.stdin.read()
        if pattern == r'^\S+':
            hits = re.findall(r'^\S+', text, re.M)
        elif pattern == r'^mdState=\K.*':
            hits = re.findall(r'^mdState=(.*)', text, re.M)
        else:
            raise RuntimeError('unreviewed grep -P pattern: ' + pattern)
        if hits:
            print('\n'.join(hits))
        return 0 if hits else 1
    if cmd == 'grep':
        return subprocess.call(['/usr/bin/grep'] + args)
    if cmd == 'sed':
        if args[0] == '-i':
            safe(args[-1])
            expr = re.sub(r'^(\d+) i (.*)$', lambda m: m[1] + 'i\\\n' + m[2] + '\n', args[1])
            args = ['-i', '', expr] + args[2:]
        return subprocess.call(['/usr/bin/sed'] + args)
    if cmd == 'mkdir':
        assert args[0] == '-p'
        for p in args[1:]:
            safe(p).mkdir(parents=True, exist_ok=True)
    elif cmd == 'cp':
        assert len(args) == 2
        shutil.copyfile(safe(args[0]), safe(args[1]))
    elif cmd == 'chmod':
        for p in args[1:]:
            safe(p).chmod(int(args[0], 8))
    elif cmd == 'rm':
        assert args[0] in ('-f', '-rf')
        for value in args[1:]:
            p = safe(value)
            if p.is_dir():
                # Resolve and inspect every recursive-delete target first.
                entries = list(p.rglob('*'))
                assert all(root in x.resolve().parents for x in entries)
                log('remove-tree ' + str(p) + ' entries=' + str(len(entries)))
                shutil.rmtree(p)
            elif p.exists():
                p.unlink()
    else:
        raise RuntimeError('unreviewed command: ' + cmd)
    return 0


def manifest(path):
    raw = path.read_text()
    if re.search(r'<!ENTITY\s+[^>]*(?:SYSTEM|PUBLIC)', raw):
        raise RuntimeError('external XML entities are forbidden')
    doc = ET.fromstring(raw)
    blocks = [x for x in doc.findall('FILE') if x.find('INLINE') is not None]
    assert len(blocks) == 4, 'review changed INLINE layout before execution'
    scripts = [x.findtext('INLINE') for x in blocks]
    assert not any(re.search(r'&[A-Za-z]\w*;', x) for x in scripts)
    return raw, doc, scripts


checks = failures = 0

def check(ok, label):
    global checks, failures
    checks += 1
    print(('PASS ' if ok else 'FAIL ') + label)
    failures += not ok


def main():
    if sys.platform != 'darwin' or not Path('/usr/bin/sandbox-exec').exists():
        print('SKIP manifest lifecycle: mandatory macOS sandbox-exec unavailable')
        return 0
    base = Path(tempfile.mkdtemp(prefix='swm-manifest-', dir='/tmp')).resolve()
    print('Scratch retained:', base)
    python = str(Path(sys.executable).resolve())
    tools = ['awk', 'cut', 'wc', 'tail', 'seq', 'grep', 'sed']
    allowed = ['/bin/bash', python] + ['/usr/bin/' + x for x in tools]
    framework_binary = Path(sys.prefix) / 'Resources/Python.app/Contents/MacOS/Python'
    if framework_binary.exists():
        allowed.append(str(framework_binary.resolve()))
    profile = base / 'sandbox.sb'
    profile.write_text('(version 1)\n(allow default)\n(deny network*)\n'
                       '(deny file-write*)\n(allow file-write* (subpath "' + str(base) + '") (literal "/dev/null"))\n'
                       '(deny process-exec)\n(allow process-exec (subpath "' + str(base) + '") ' +
                       ' '.join('(literal "' + x + '")' for x in allowed) + ')\n')
    def run(root, text, label):
        script = root / (label + '.sh')
        script.write_text(text)
        env = {'PATH': str(root / 'bin'), 'HOME': str(root), 'LC_ALL': 'C',
               'LIFECYCLE_ROOT': str(root)}
        result = subprocess.run(['/usr/bin/sandbox-exec', '-f', str(profile), '/bin/bash', str(script)],
                                cwd=root, env=env, capture_output=True, text=True, timeout=30)
        (root / (label + '.output')).write_text(result.stdout + result.stderr)
        return result
    def remap(text, root):
        # Map literal system paths, including those in the staged job and wrapper.
        text = re.sub(r'/(boot|usr|var|tmp|proc)(?=/)', lambda m: str(root) + m[0], text)
        # Slackware file lists are relative; awk constructs their absolute paths.
        return text.replace('print "/"$0', 'print "' + str(root) + '/"$0')
    probe = base / 'probe'
    probe.mkdir()
    # A failed sandbox must stop the suite before any manifest is executed.
    check(run(probe, 'echo safe', 'sandbox').returncode == 0, 'sandbox starts')
    check(run(probe, 'echo forbidden >/dev/zero', 'write-denied').returncode != 0,
          'sandbox refuses non-scratch writes')
    check(run(probe, '/usr/bin/true', 'exec-denied').returncode != 0,
          'sandbox refuses non-allowlisted executables')
    if failures:
        return 1
    manifests = [REPO / 'unraid-plugin' / (NAME + suffix) for suffix in ('.plg', '-portable.plg')]
    parsed = [manifest(p) for p in manifests]
    check(parsed[0][2] == parsed[1][2], 'normal and portable expanded lifecycle scripts agree')
    for path, (raw, doc, scripts) in zip(manifests, parsed):
        prefix = path.name
        package = next(x for x in doc.findall('FILE') if 'upgradepkg' in x.get('Run', ''))
        version = doc.get('version')
        package_name = NAME + '-' + version + '-x86_64.txz'
        local_package = REPO / 'packages/pluginmain' / package_name
        digest = hashlib.md5(local_package.read_bytes()).hexdigest()
        declared = re.search(r'<!ENTITY MD5\s+"([^"]+)"', raw)[1]
        check(digest == declared, prefix + ': pinned package MD5 matches bytes')
        if package.find('LOCAL') is not None:
            check(package.findtext('LOCAL') == '/boot/' + NAME + '-install/' + package_name,
                  prefix + ': portable path pins versioned local package')
            check(package.find('URL') is None, prefix + ': portable package needs no network')
            print('NOTE portable LOCAL has no MD5 element; entity checked offline, not enforced by LOCAL declaration')
        else:
            check(package.findtext('MD5') == digest, prefix + ': download checksum enforced')
        for case in ('fresh', 'update-off', 'update-on', 'array-stopped', 'legacy-flash',
                     'legacy-ram', 'stale-legacy', 'other-plugin', 'unrelated-section',
                     'same-value-other-section', 'enabled-two', 'enabled-monitor', 'active-removal',
                     'begin-failure', 'ready-failure', 'install-open-failure'):
            root = base / (prefix + '-' + case)
            root.mkdir()
            def put(rel, text):
                p = root / rel.lstrip('/')
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(text)
                return p
            bindir = root / 'bin'
            bindir.mkdir()
            stubfile = put('stub.py', '#!' + python + '\n' + Path(__file__).read_text())
            stubfile.chmod(0o755)
            for tool in ('grep', 'sed', 'md5sum', 'mkdir', 'cp', 'chmod', 'rm', 'at',
                         'rtcwake', 'removepkg', 'pgrep', 'sleep', 'daemon'):
                (bindir / tool).symlink_to(stubfile)
            for tool in ('awk', 'cut', 'wc', 'tail', 'seq'):
                (bindir / tool).symlink_to('/usr/bin/' + tool)
            cfgpath = '/boot/config/plugins/' + NAME + '/' + NAME + '.cfg'
            payload = '/usr/local/emhttp/plugins/' + NAME
            defaults = 'service="0"\ncustom="default"\n'
            put(payload + '/default.cfg', defaults)
            wrapper = REPO / ('source/' + NAME + payload + '/scripts/rc.sleepwake')
            rc = put(payload + '/scripts/rc.sleepwake', remap(wrapper.read_text(), root))
            rc.chmod(0o755)
            daemon = root / (payload + '/scripts/sleepwake').lstrip('/')
            daemon.symlink_to(bindir / 'daemon')
            put('/proc/mdstat', 'mdState=' + ('STOPPED' if case == 'array-stopped' else 'STARTED') + '\n')
            put('/var/log/packages/' + NAME, payload.lstrip('/') + '/default.cfg\n')
            own = 'sleep="plugins/' + NAME + '/Sleep.php"\n'
            display = own
            if case.startswith('legacy') or case == 'stale-legacy':
                display = 'sleep="plugins/dynamix.s3.sleep/Sleep.php"\n'
            if case == 'other-plugin':
                display = 'sleep="plugins/other.sleep/Sleep.php"\n'
            dynamix = '[confirm]\nsleep="1"\n[display]\n' + display + '[other]\nkeep="yes"\n'
            if case == 'unrelated-section':
                dynamix += 'sleep="1"\n'
            if case == 'same-value-other-section':
                dynamix += own
            dcfg = root / 'boot/config/plugins/dynamix/dynamix.cfg'
            dcfg.parent.mkdir(parents=True)
            if case != 'fresh':
                dcfg.write_text(dynamix)
                service = {'update-off': '0', 'enabled-two': '2', 'enabled-monitor': '3'}.get(case, '1')
                put(cfgpath, 'service="' + service + '"\ncustom="preserve"\n')
            saved = (root / cfgpath.lstrip('/')).read_bytes() if case != 'fresh' else None
            if case in ('legacy-flash', 'legacy-ram'):
                put(('/boot/config/plugins/' if case == 'legacy-flash' else '/var/log/plugins/') + 'dynamix.s3.sleep.plg', 'other registration')
            sentinel = put('/boot/config/plugins/other.plugin.plg', 'keep registration')
            neighbour = put('/var/run/other.plugin/state', 'keep runtime')
            cache = put('/boot/config/plugins/' + NAME + '/' + NAME + '.txz', 'stale package')
            matching_cache = case == 'update-off'
            if matching_cache:
                cache.write_bytes(local_package.read_bytes())
            pre = run(root, remap(scripts[0], root), 'pre')
            check(pre.returncode == 0, prefix + '/' + case + ': pre-install exits successfully')
            check(cache.exists() == matching_cache, prefix + '/' + case + ': only mismatched cache removed')
            staged = put('/tmp/swm_start_service', remap(scripts[1], root))
            staged.chmod(0o770)
            admission = put('/var/run/sleep.wake.manager.admission/test-marker', 'retained admission state')
            if case == 'install-open-failure':
                put('fail-install-open', 'refuse')
            post = run(root, remap(scripts[2], root), 'post')
            if case == 'install-open-failure':
                calls = (root / 'calls').read_text()
                check(post.returncode != 0, prefix + ': install-open failure aborts install')
                check('daemon maintenance install-open' in calls and 'at ' not in calls and 'daemon start' not in calls,
                      prefix + ': install-open failure prevents queue and service start')
                check((root / cfgpath.lstrip('/')).read_bytes() == saved and admission.exists(),
                      prefix + ': install-open failure preserves cfg and admission state')
                continue
            check(post.returncode == 0, prefix + '/' + case + ': post-install exits successfully')
            installed_cfg = root / cfgpath.lstrip('/')
            if case == 'fresh':
                check(not installed_cfg.exists(),
                      prefix + '/' + case + ': install leaves shipped defaults unsaved')
            else:
                check(installed_cfg.read_bytes() == saved,
                      prefix + '/' + case + ': install preserves saved settings')
            check(not staged.exists(), prefix + '/' + case + ': staging job removed')
            queued = root / 'queued.sh'
            check(queued.exists() == (case != 'array-stopped'), prefix + '/' + case + ': queue only with started array')
            if queued.exists():
                run(root, queued.read_text(), 'queued-run')
            calls = (root / 'calls').read_text()
            check('daemon maintenance install-open' in calls and
                  ('at ' not in calls or calls.index('daemon maintenance install-open') < calls.index('at ')),
                  prefix + '/' + case + ': admission reopened before queuing startup')
            check(('daemon start' in calls) == (case not in ('fresh', 'update-off', 'array-stopped')),
                  prefix + '/' + case + ': real rc wrapper starts only enabled service')
            if case in ('legacy-flash', 'legacy-ram', 'other-plugin'):
                check(dcfg.read_text() == dynamix, prefix + '/' + case + ': install preserves other button')
            if case in ('fresh', 'stale-legacy'):
                check(own in dcfg.read_text(), prefix + '/' + case + ': install claims available button')
            for rel in ('/var/run/' + NAME + '/state', '/tmp/' + NAME + '/custom'):
                put(rel, 'owned')
            if case == 'active-removal':
                put('process-active', 'inert simulated process')
                before_remove = dcfg.read_bytes()
            before_remove = dcfg.read_bytes()
            prior_calls = (root / 'calls').read_text()
            if case in ('begin-failure', 'ready-failure'):
                put('fail-' + case.split('-')[0], 'refuse')
            remove = run(root, remap(scripts[3], root), 'remove')
            removal_calls = (root / 'calls').read_text()[len(prior_calls):]
            begins = re.findall(r'^daemon maintenance begin (\d+)$', removal_calls, re.M)
            ready = re.findall(r'^daemon maintenance ready (\d+)$', removal_calls, re.M)
            check(bool(begins) and ('daemon stop' not in removal_calls or
                  removal_calls.index('daemon maintenance begin') < removal_calls.index('daemon stop')),
                  prefix + '/' + case + ': close admission before stopping service')
            if case in ('begin-failure', 'ready-failure'):
                check(remove.returncode != 0, prefix + '/' + case + ': failed maintenance aborts removal')
                check(dcfg.read_bytes() == before_remove and (root / cfgpath.lstrip('/')).read_bytes() == saved
                      and admission.exists(), prefix + '/' + case + ': failed maintenance preserves state')
                check(all(x not in removal_calls for x in ('rtcwake ', 'removepkg ', 'remove-tree ', 'daemon start', 'at ')),
                      prefix + '/' + case + ': failed maintenance prevents cleanup and start')
                if case == 'begin-failure':
                    check('daemon stop' not in removal_calls and not ready,
                          prefix + ': failed begin prevents stop and ready')
                else:
                    check(bool(ready) and ready == begins and removal_calls.index('daemon stop') <
                          removal_calls.index('daemon maintenance ready'),
                          prefix + ': ready uses same owner after stop')
                continue
            if case == 'active-removal':
                calls = (root / 'calls').read_text()
                check(remove.returncode != 0, prefix + ': refuses removal while operation stays active')
                check(dcfg.read_bytes() == before_remove and (root / cfgpath.lstrip('/')).read_bytes() == saved,
                      prefix + ': refused removal preserves registration and settings')
                check('rtcwake ' not in calls and 'removepkg ' not in calls and 'remove-tree ' not in calls,
                      prefix + ': refused removal performs no destructive cleanup')
                check('sleep-now|__integration-worker' in calls,
                      prefix + ': removal checks manual and detached operations too')
                continue
            check(bool(ready) and ready == begins and removal_calls.index('daemon stop') <
                  removal_calls.index('daemon maintenance ready') < removal_calls.index('rtcwake '),
                  prefix + '/' + case + ': same-owner ready follows stop and precedes cleanup')
            check(admission.read_text() == 'retained admission state',
                  prefix + '/' + case + ': removal retains separate admission state')
            check(remove.returncode == 0, prefix + '/' + case + ': removal exits successfully')
            check(all(not (root / x.lstrip('/')).exists() for x in
                      ('/boot/config/plugins/' + NAME, '/var/run/' + NAME, '/tmp/' + NAME)),
                  prefix + '/' + case + ': removal clears own cfg and runtime')
            check(sentinel.read_text() == 'keep registration' and neighbour.read_text() == 'keep runtime',
                  prefix + '/' + case + ': removal leaves neighbouring resources')
            remaining = dcfg.read_text()
            display_section = re.search(r'^\[display\]\n([^\[]*)', remaining, re.M)
            check(display_section is None or own not in display_section[1],
                  prefix + '/' + case + ': own display button removed')
            check('[confirm]\nsleep="1"\n' in remaining,
                  prefix + '/' + case + ': shared confirmation preference preserved')
            if case == 'same-value-other-section':
                check('[other]\nkeep="yes"\n' + own in remaining,
                      prefix + '/' + case + ': identical value in unrelated section preserved')
            if case in ('legacy-flash', 'legacy-ram', 'other-plugin'):
                check(remaining == dynamix, prefix + '/' + case + ': removal preserves other plugin keys')
            if case == 'unrelated-section':
                check('[other]\nkeep="yes"\nsleep="1"\n' in remaining,
                      prefix + '/' + case + ': removal preserves unrelated section key')
            calls = (root / 'calls').read_text()
            check('rtcwake -m disable' in calls and 'removepkg ' + NAME in calls,
                  prefix + '/' + case + ': alarm/package actions intercepted')
    for archived in sorted((REPO / 'packages/archive').glob('*-portable.plg')):
        raw, doc, _ = manifest(archived)
        name = NAME + '-' + doc.get('version') + '-x86_64.txz'
        candidates = [REPO / 'packages' / folder / name for folder in ('archive', 'pluginmain')]
        found = next((p for p in candidates if p.exists()), None)
        expected = re.search(r'<!ENTITY MD5\s+"([^"]+)"', raw)[1]
        check(found is not None and hashlib.md5(found.read_bytes()).hexdigest() == expected,
              archived.name + ': rollback package exists and matches pinned checksum')
        print('NOTE rollback package location:', found.relative_to(REPO) if found else 'MISSING')
    print(str(checks) + ' checks; ' + str(failures) + ' failures')
    print('Package install/removal and RTC are stubs; no live plugin-manager or hardware proof.')
    return 1 if failures else 0


if __name__ == '__main__':
    if 'LIFECYCLE_ROOT' in os.environ:
        sys.exit(stub())
    sys.exit(main())
