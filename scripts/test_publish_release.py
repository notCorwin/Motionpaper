"""End-to-end publisher contract tests; all GitHub operations use a local mock."""

import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

PUBLISHER = Path(__file__).with_name("publish-release.sh")
REPOSITORY = "owner/repo"
BASE = f"https://github.com/{REPOSITORY}/releases/download"
DATE = "2026-01-02T03:04:05Z"

MOCK_GH = r'''#!/usr/bin/env python3
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import sys

path = Path(os.environ['MOCK_GH_STATE'])
s = json.loads(path.read_text())
a = sys.argv[1:]
s.setdefault('calls', []).append(a)

def save():
    path.write_text(json.dumps(s))

def fail(message, status=400):
    save()
    print(f'gh: {message} (HTTP {status})', file=sys.stderr)
    raise SystemExit(1)

def out(value):
    print(value if isinstance(value, str) else json.dumps(value))

def find_release(tag=None, release_id=None):
    return next((r for r in s['releases'] if (tag is not None and r['tag_name'] == tag) or
                 (release_id is not None and str(r['id']) == str(release_id))), None)

def api_args(values):
    method, route, jq, payload = 'GET', None, None, {}
    i = 0
    while i < len(values):
        value = values[i]
        if value == '--method':
            i += 1; method = values[i]
        elif value == '--jq':
            i += 1; jq = values[i]
        elif value in ('-f', '-F'):
            i += 1
            key, v = values[i].split('=', 1)
            payload[key] = (v == 'true') if value == '-F' and v in ('true', 'false') else v
        elif value == '--input':
            i += 1
            payload.update(json.loads(Path(values[i]).read_text()))
        elif value == '--paginate':
            pass
        elif value.startswith('-'):
            fail('unexpected option ' + value)
        elif route is None:
            route = value
        else:
            fail('unexpected API argument ' + value)
        i += 1
    prefix = 'repos/' + s['repository'] + '/'
    if not route or not route.startswith(prefix):
        fail('unexpected route ' + str(route))
    return method, route[len(prefix):], jq, payload

def api():
    method, route, jq, p = api_args(a[1:])
    if method == 'GET' and route == 'releases?per_page=100':
        out(s['releases'])
    elif method == 'GET' and route == 'releases/latest':
        if not s.get('latest'): fail('no latest release', 404)
        out(s['latest'] if jq == '.tag_name' else {'tag_name': s['latest']})
    elif method == 'GET' and route.startswith('git/ref/tags/'):
        tag = route[len('git/ref/tags/'):]
        obj = s['tags'].get(tag)
        if not obj: fail('missing tag', 404)
        out({'object': obj})
    elif method == 'GET' and route.startswith('git/tags/'):
        obj = s.get('tag_objects', {}).get(route[len('git/tags/'):])
        if not obj: fail('missing tag object', 404)
        out({'object': obj})
    elif method == 'POST' and route == 'releases':
        if find_release(tag=p['tag_name']): fail('release exists', 422)
        release_id = max([r['id'] for r in s['releases']] + [0]) + 1
        release = {'id': release_id, 'tag_name': p['tag_name'], 'target_commitish': p['target_commitish'],
                   'name': p['name'], 'body': p['body'], 'draft': p['draft'], 'prerelease': p['prerelease'],
                   'published_at': None, 'assets': []}
        s['releases'].append(release)
        out(release)
    elif route.startswith('releases/') and '/assets/' not in route:
        release = find_release(release_id=route[len('releases/'):])
        if not release: fail('missing release', 404)
        if method == 'GET':
            out(release)
        elif method == 'PATCH':
            # GitHub ignores target_commitish when the tag already exists.
            for key in ('name', 'body', 'draft'):
                if key in p: release[key] = p[key]
            if release['draft'] is False and not release['published_at']:
                release['published_at'] = '2026-01-02T03:04:05Z'
            if release['draft'] is False:
                for asset in release['assets']:
                    asset['browser_download_url'] = f"https://github.com/{s['repository']}/releases/download/{release['tag_name']}/{asset['name']}"
            if p.get('make_latest') == 'true': s['latest'] = release['tag_name']
            out(release)
        else: fail('unsupported release method')
    else:
        fail('unexpected API request ' + method + ' ' + route)
    save()

if a[0] == 'api':
    api()
elif a[:2] == ['release', 'upload']:
    release = find_release(tag=a[2])
    if release is None: fail('missing release', 404)
    item_path = Path(a[3])
    if any(item['name'] == item_path.name for item in release['assets']):
        fail('asset exists', 422)
    if '--clobber' in a: fail('DMG must not be clobbered')
    if s.get('upload_fail') == 'before':
        s.pop('upload_fail')
        fail('injected upload failure', 500)
    content = item_path.read_bytes()
    tag = 'untagged-draft' if release['draft'] else release['tag_name']
    asset = {'id': max([item['id'] for r in s['releases'] for item in r['assets']] + [0]) + 1,
             'name': item_path.name, 'state': 'uploaded', 'size': len(content),
             'digest': 'sha256:' + hashlib.sha256(content).hexdigest(), 'created_at': '2026-01-02T03:04:05Z',
             'content': base64.b64encode(content).decode(),
             'browser_download_url': f"https://github.com/{s['repository']}/releases/download/{tag}/{item_path.name}"}
    if s.get('wrong_dmg_size'): asset['size'] += 1
    release['assets'].append(asset)
    if s.get('upload_fail') == 'after':
        s.pop('upload_fail')
        fail('injected upload failure', 500)
    save()
elif a[:2] == ['release', 'download']:
    release = find_release(tag=a[2])
    name = a[a.index('--pattern') + 1]
    dest = Path(a[a.index('--dir') + 1])
    asset = next((item for item in release['assets'] if item['name'] == name), None)
    if asset is None: fail('missing asset', 404)
    content = base64.b64decode(asset['content'])
    if s.get('tamper_download'): content += b'tampered'
    dest.mkdir(parents=True, exist_ok=True)
    (dest / name).write_bytes(content)
    save()
else:
    fail('unsupported command ' + ' '.join(a))
'''


def asset(tag, name, content=b"fixture DMG"):
    return {
        "id": 1, "name": name, "state": "uploaded", "size": len(content),
        "digest": "sha256:" + hashlib.sha256(content).hexdigest(), "created_at": DATE,
        "content": base64.b64encode(content).decode(), "browser_download_url": f"{BASE}/{tag}/{name}",
    }


def released(commit, release_id=1, version="1.2.3", draft=False):
    tag = "v" + version
    name = f"Motionpaper-{tag}.dmg"
    item = asset("untagged-draft" if draft else tag, name)
    item["id"] = release_id * 10
    return {"id": release_id, "tag_name": tag, "target_commitish": commit, "name": tag, "body": "body",
            "draft": draft, "prerelease": False, "published_at": None if draft else DATE, "assets": [item]}


def empty_state():
    return {"repository": REPOSITORY, "tags": {}, "releases": [],
            "latest": None, "calls": []}


def add_release(state, item):
    state["releases"].append(item)
    state["tags"][item["tag_name"]] = {"type": "commit", "sha": item["target_commitish"]}


def uploads(calls):
    return [call for call in calls if call[:2] == ["release", "upload"]]


class PublishReleaseTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        (self.root / "dist").mkdir()
        (self.root / "bin").mkdir()
        gh = self.root / "bin" / "gh"
        gh.write_text(MOCK_GH, encoding="utf-8")
        gh.chmod(0o755)
        self.state_path = self.root / "state.json"

    def publish_in(self, root, state, commit, version="1.2.3", content=b"new package"):
        (root / "dist").mkdir(exist_ok=True)
        (root / "bin").mkdir(exist_ok=True)
        gh = root / "bin" / "gh"
        if not gh.exists():
            gh.write_text(MOCK_GH, encoding="utf-8")
            gh.chmod(0o755)
        state_path = root / "state.json"
        name = f"Motionpaper-v{version}.dmg"
        (root / "dist" / name).write_bytes(content)
        state_path.write_text(json.dumps(state), encoding="utf-8")
        env = os.environ.copy()
        env.update({"PATH": f"{root / 'bin'}:{env['PATH']}", "MOCK_GH_STATE": str(state_path),
                    "GH_TOKEN": "mock", "GITHUB_REPOSITORY": REPOSITORY, "RELEASE_COMMIT": commit,
                    "MOTIONPAPER_VERSION": version,
                    "PYTHONDONTWRITEBYTECODE": "1"})
        result = subprocess.run(["bash", str(PUBLISHER)], cwd=root, env=env, text=True, capture_output=True)
        state = json.loads(state_path.read_text())
        return result, state

    def publish(self, state, commit, version="1.2.3", content=b"new package"):
        return self.publish_in(self.root, state, commit, version=version, content=content)

    def assert_success(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_creates_tagged_release_with_one_verified_dmg(self):
        commit = "a" * 40
        state = empty_state()
        state["tags"]["v1.2.3"] = {"type": "tag", "sha": "c" * 40}
        state["tag_objects"] = {"c" * 40: {"type": "commit", "sha": commit}}
        notes = self.root / "Support" / "ReleaseNotes" / "1.2.3.md"
        notes.parent.mkdir(parents=True)
        notes.write_text("Release notes\n", encoding="utf-8")
        result, state = self.publish(state, commit)
        self.assert_success(result)
        self.assertEqual(state["latest"], "v1.2.3")
        release, = state["releases"]
        self.assertEqual(release["body"], notes.read_text())
        self.assertFalse(release["draft"])
        package, = release["assets"]
        self.assertEqual(package["name"], "Motionpaper-v1.2.3.dmg")
        self.assertEqual(package["browser_download_url"], f"{BASE}/v1.2.3/{package['name']}")
        self.assertEqual(package["digest"], "sha256:" + hashlib.sha256(b"new package").hexdigest())
        offset = len(state["calls"])
        result, state = self.publish(state, commit, content=b"different rebuild")
        self.assert_success(result)
        self.assertEqual(state["releases"], [release])
        self.assertFalse(uploads(state["calls"][offset:]))

    def test_interrupted_dmg_upload_resumes_from_draft(self):
        commit = "a" * 40

        def run_case(when):
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                state = empty_state()
                state["tags"]["v1.2.3"] = {"type": "commit", "sha": commit}
                state["upload_fail"] = when
                first_result, first_state = self.publish_in(root, state, commit)
                offset = len(first_state["calls"])
                second_result, second_state = self.publish_in(root, first_state, commit, content=b"different retry")
                return when, first_result, first_state, offset, second_result, second_state

        with ThreadPoolExecutor(max_workers=2) as executor:
            cases = list(executor.map(run_case, ("before", "after")))

        for when, first_result, first_state, offset, second_result, second_state in cases:
            with self.subTest(when=when):
                self.assertNotEqual(first_result.returncode, 0)
                self.assertTrue(first_state["releases"][0]["draft"])
                self.assertIsNone(first_state["latest"])
                self.assert_success(second_result)
                self.assertEqual(second_state["latest"], "v1.2.3")
                self.assertEqual(len(uploads(second_state["calls"][offset:])), 0 if when == "after" else 1)
                package, = second_state["releases"][0]["assets"]
                expected = b"new package" if when == "after" else b"different retry"
                self.assertEqual(base64.b64decode(package["content"]), expected)

    def test_invalid_dmg_upload_metadata_does_not_publish(self):
        commit = "a" * 40
        state = empty_state()
        state["tags"]["v1.2.3"] = {"type": "commit", "sha": commit}
        state["wrong_dmg_size"] = True
        result, state = self.publish(state, commit)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(state["releases"][0]["draft"])
        self.assertIsNone(state["latest"])

    def test_rejects_mismatched_draft_target(self):
        commit = "a" * 40
        state = empty_state()
        draft = released(commit, draft=True)
        add_release(state, draft)
        draft["target_commitish"] = "b" * 40
        result, state = self.publish(state, commit)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("target_commitish", result.stderr)
        self.assertTrue(state["releases"][0]["draft"])

    def test_tampered_existing_draft_dmg_is_not_published(self):
        commit = "a" * 40
        state = empty_state()
        add_release(state, released(commit, version="1.2.3", draft=True))
        state["tamper_download"] = True
        result, state = self.publish(state, commit)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(state["releases"][0]["draft"])

    def test_stable_backfill_keeps_highest_latest_and_updates_only_own_release(self):
        old, high = "a" * 40, "b" * 40
        state = empty_state()
        high_release = released(high, 3, "1.10.0")
        add_release(state, high_release)
        state["latest"] = "v1.10.0"
        state["tags"]["v1.2.3"] = {"type": "commit", "sha": old}
        result, state = self.publish(state, old)
        self.assert_success(result)
        self.assertEqual(state["latest"], "v1.10.0")
        self.assertEqual(state["releases"][0], high_release)

    def test_missing_latest_is_repaired_to_highest_stable(self):
        commit = "a" * 40
        state = empty_state()
        add_release(state, released(commit, version="1.2.3"))
        result, state = self.publish(state, commit)
        self.assert_success(result)
        self.assertEqual(state["latest"], "v1.2.3")

    def test_reusing_an_older_release_preserves_its_assets(self):
        commit = "a" * 40
        state = empty_state()
        stable = released(commit)
        stable["assets"].append(asset("v1.2.3", f"Motionpaper-1.2.3-{commit[:12]}.dmg"))
        stable["assets"].append(asset("v1.2.3", "notes.txt", b"notes"))
        stable["assets"].append(asset("v1.2.3", "update.json", b"{}"))
        add_release(state, stable)
        result, state = self.publish(state, commit)
        self.assert_success(result)
        self.assertEqual(state["releases"], [stable])
        self.assertFalse(uploads(state["calls"]))

    def test_rejects_inconsistent_dmg_alias(self):
        commit = "a" * 40
        state = empty_state()
        stable = released(commit)
        stable["assets"].append(asset("v1.2.3", f"Motionpaper-1.2.3-{commit[:12]}.dmg", b"corrupt DMG"))
        add_release(state, stable)
        result, state = self.publish(state, commit)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("different digest", result.stderr)
        self.assertEqual(state["releases"], [stable])

    def test_rejects_obsolete_draft_manifest(self):
        commit = "a" * 40
        state = empty_state()
        draft = released(commit, draft=True)
        draft["assets"].append(asset("untagged-draft", "update.json", b"{}"))
        add_release(state, draft)
        result, state = self.publish(state, commit)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("obsolete update.json asset", result.stderr)
        self.assertEqual(state["releases"], [draft])
        self.assertIsNone(state["latest"])

    def test_published_stable_wrong_tag_extra_dmg_and_invalid_url_are_rejected(self):
        commit = "a" * 40

        def run_case(fault):
            with tempfile.TemporaryDirectory() as tmp:
                state = empty_state()
                stable = released(commit, version="1.2.3")
                add_release(state, stable)
                state["latest"] = "v1.2.3"
                if fault == "tag": state["tags"]["v1.2.3"]["sha"] = "b" * 40
                if fault == "extra": stable["assets"].append(asset("v1.2.3", "extra.dmg"))
                if fault == "url": stable["assets"][0]["browser_download_url"] = "https://example.com/evil"
                if fault == "digest": stable["assets"][0]["digest"] = "sha256:" + "A" * 64
                result, final_state = self.publish_in(Path(tmp), state, commit)
                return fault, result, final_state

        with ThreadPoolExecutor(max_workers=4) as executor:
            cases = list(executor.map(run_case, ("tag", "extra", "url", "digest")))

        for fault, result, state in cases:
            with self.subTest(fault=fault):
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertFalse(uploads(state["calls"]))


if __name__ == "__main__":
    unittest.main()
