/**
 * Light tests for the stdio entry point.
 *
 * We don't try to re-test every tool over stdio — that's covered by the HTTP
 * integration tests against the shared `buildTools()` registry. Instead we
 * verify the two things that ARE stdio-specific:
 *   - the JSON-RPC initialize + tools/list handshake works end to end
 *   - stdout stays clean: NO log lines leak into it (logs go to stderr)
 */

import * as assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import * as path from 'node:path';
import { describe, it } from 'node:test';

const STDIO_BIN = path.resolve(__dirname, '..', 'dist', 'stdio.js');

interface Response {
  jsonrpc: string;
  id?: number;
  result?: any;
  error?: any;
}

function driveStdio(messages: object[]): Promise<{ stdoutLines: string[]; stderr: string }> {
  return new Promise((resolve, reject) => {
    const proc = spawn(process.execPath, [STDIO_BIN], {
      env: { ...process.env, LOG_LEVEL: 'info' }
    });

    let stdout = '';
    let stderr = '';
    proc.stdout.on('data', d => (stdout += d.toString()));
    proc.stderr.on('data', d => (stderr += d.toString()));
    proc.on('error', reject);

    for (const m of messages) {
      proc.stdin.write(JSON.stringify(m) + '\n');
    }
    proc.stdin.end();

    proc.on('close', () => {
      const lines = stdout.split('\n').map(l => l.trim()).filter(Boolean);
      resolve({ stdoutLines: lines, stderr });
    });

    setTimeout(() => {
      proc.kill();
      reject(new Error('stdio probe timed out'));
    }, 10_000);
  });
}

describe('stdio MCP entry', () => {
  it('completes the initialize handshake and lists all tools', async () => {
    const { stdoutLines } = await driveStdio([
      {
        jsonrpc: '2.0',
        id: 1,
        method: 'initialize',
        params: {
          protocolVersion: '2024-11-05',
          capabilities: {},
          clientInfo: { name: 'test', version: '0' }
        }
      },
      { jsonrpc: '2.0', method: 'notifications/initialized' },
      { jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} }
    ]);

    const responses = stdoutLines.map(l => JSON.parse(l) as Response);
    const init = responses.find(r => r.id === 1);
    const list = responses.find(r => r.id === 2);

    assert.ok(init, 'must receive initialize response');
    assert.equal(init!.result.serverInfo.name, 'stackone-github-bridge');

    assert.ok(list, 'must receive tools/list response');
    const names = list!.result.tools.map((t: { name: string }) => t.name).sort();
    assert.deepEqual(names, [
      'echo',
      'github.get_repository',
      'github.get_user',
      'github.list_issues',
      'github.list_pull_requests',
      'github.list_repositories',
      'github.search_issues',
      'greet',
      'perplexity.search',
      'perplexity.search.stream'
    ]);
  });

  it('keeps stdout clean: every line on stdout is JSON-RPC, never a log record', async () => {
    const { stdoutLines, stderr } = await driveStdio([
      {
        jsonrpc: '2.0',
        id: 1,
        method: 'initialize',
        params: {
          protocolVersion: '2024-11-05',
          capabilities: {},
          clientInfo: { name: 'test', version: '0' }
        }
      },
      { jsonrpc: '2.0', method: 'notifications/initialized' },
      { jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} }
    ]);

    for (const line of stdoutLines) {
      const parsed = JSON.parse(line);
      assert.equal(parsed.jsonrpc, '2.0', `stdout line is not JSON-RPC: ${line}`);
      // Log records have a "level" field; protocol responses do not.
      assert.equal(parsed.level, undefined, `stdout line looks like a log record: ${line}`);
    }

    // Logs DID go to stderr.
    assert.match(stderr, /stdio MCP server ready/);
  });
});
