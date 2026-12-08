import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { AppEssentialsManager, compareSemver, detectInstallChannel, parseUpdateFeedPayload, redactText, selectBestArtifact, } from './index.js';
test('redactText strips tokens and credentials', () => {
    const dirty = 'Authorization: Bearer my-secret-jwt-123456 and https://alice:hunter2@example.com ghp_1234567890abcdef';
    const clean = redactText(dirty);
    assert.doesNotMatch(clean, /my-secret-jwt-123456/);
    assert.doesNotMatch(clean, /hunter2/);
    assert.doesNotMatch(clean, /ghp_1234567890abcdef/);
});
test('semver comparison handles v prefixes and prereleases', () => {
    assert.ok(compareSemver('v0.2.0', '0.1.9') > 0);
    assert.ok(compareSemver('1.0.0', '1.0.0-rc.1') > 0);
    assert.equal(compareSemver('v1.2.3', '1.2.3'), 0);
});
test('detectInstallChannel classifies packaged vs direct vs dev', () => {
    assert.equal(detectInstallChannel('C:\\Program Files\\WindowsApps\\DevCentr.App\\app.exe', {}), 'msstore');
    assert.equal(detectInstallChannel('C:\\Users\\x\\AppData\\Local\\Microsoft\\WinGet\\Packages\\Foo\\foo.exe', {}), 'winget');
    assert.equal(detectInstallChannel('Z:\\code\\app\\target\\debug\\app.exe', {}), 'dev');
    assert.equal(detectInstallChannel('C:\\Program Files\\Vibrato\\Vibrato.exe', {}), 'direct');
});
test('parseUpdateFeedPayload supports canonical and legacy formats', () => {
    const canonical = parseUpdateFeedPayload({
        schema: 'devcentr.update-feed/v1',
        version: 'v0.3.0',
        artifacts: [
            { os: 'windows', arch: 'x64', kind: 'zip', name: 'app.zip', url: 'https://x/a.zip', sha256: 'a'.repeat(64) },
            { os: 'windows', arch: 'x64', kind: 'nsis', name: 'app-setup.exe', url: 'https://x/s.exe', sha256: 'b'.repeat(64) },
        ],
    });
    assert.ok(canonical);
    assert.equal(selectBestArtifact(canonical.artifacts, 'windows', 'x64')?.kind, 'nsis');
    const legacy = parseUpdateFeedPayload({
        version: '0.4.0',
        artifacts: {
            'windows-x64': {
                setup: { name: 'Vibrato-Setup.exe', url: 'https://x/v.exe', sha256: 'c'.repeat(64) },
            },
        },
    });
    assert.ok(legacy);
    assert.equal(legacy.artifacts[0]?.name, 'Vibrato-Setup.exe');
});
test('AppEssentialsManager initializes rotating logs and exports redacted dump', async () => {
    const dir = mkdtempSync(path.join(tmpdir(), 'app-essentials-test-'));
    try {
        const mgr = new AppEssentialsManager({
            appId: 'test-app',
            appName: 'TestApp',
            version: '1.2.3',
            repoSlug: 'dev-centr/test-app',
            logsDir: path.join(dir, 'logs'),
            configDir: path.join(dir, 'config'),
            dataDir: path.join(dir, 'data'),
            extraDebugFieldsProvider: () => ({ API_TOKEN: 'ghp_supersecrettoken1234', Mode: 'test' }),
        });
        const snap = await mgr.getSnapshot();
        assert.equal(snap.currentVersion, '1.2.3');
        assert.match(snap.debugReportMarkdown, /\[REDACTED\]/);
        assert.doesNotMatch(snap.debugReportMarkdown, /ghp_supersecrettoken1234/);
        const { path: dumpPath } = await mgr.exportDebugDump();
        const dumpText = readFileSync(dumpPath, 'utf8');
        assert.match(dumpText, /# TestApp Diagnostics/);
    }
    finally {
        rmSync(dir, { recursive: true, force: true });
    }
});
