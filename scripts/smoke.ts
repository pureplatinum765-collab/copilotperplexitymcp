#!/usr/bin/env node
/**
 * smoke.ts — end-to-end runtime smoke test.
 *
 * Spawns the compiled stdio MCP server and drives it through the same
 * handshake a real client (Claude Desktop, etc.) would do:
 *
 *   1. initialize        -> server identifies itself
 *   2. tools/list        -> assert all 10 tools present
 *   3. tools/call echo   -> assert the round trip works
 *
 * Exits 0 on success, 1 on any failure. Designed for CI: no network calls,
 * no external services, deterministic.
 *
 * Run with:  npm run smoke
 */

import { spawn } from 'node:child_process';
import * as path from 'node:path';

interface JsonRpcResponse {
  jsonrpc: '2.0';
  id?: number;
  result?: any;
  error?: { code: number; message: string };
}

const STDIO_BIN = path.resolve(__dirname, '..', 'dist', 'stdio.js');
const TIMEOUT_MS = 10_000;

const EXPECTED_TOOLS = [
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
];

function fail(msg: string): never {
  process.stderr.write(`SMOKE FAIL: ${msg}\n`);
  process.exit(1);
}

function ok(msg: string): void {
  process.stdout.write(`  ok  ${msg}\n`);
}

async function driveStdio(messages: object[]): Promise<JsonRpcResponse[]> {
  return new Promise((resolve, reject) => {
    const proc = spawn(process.execPath, [STDIO_BIN], {
      env: { ...process.env, LOG_LEVEL: 'error' }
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

    const timer = setTimeout(() => {
      proc.kill();
      reject(new Error(`stdio probe timed out after ${TIMEOUT_MS}ms\nstderr:\n${stderr}`));
    }, TIMEOUT_MS);

    proc.on('close', code => {
      clearTimeout(timer);
      if (code !== 0 && code !== null) {
        reject(new Error(`stdio process exited ${code}\nstderr:\n${stderr}`));
        return;
      }
      const lines = stdout.split('\n').map(l => l.trim()).filter(Boolean);
      try {
        resolve(lines.map(l => JSON.parse(l) as JsonRpcResponse));
      } catch (err) {
        reject(new Error(`could not parse stdout as JSON-RPC: ${(err as Error).message}\nstdout:\n${stdout}`));
      }
    });
  });
}

async function main(): Promise<void> {
  process.stdout.write('smoke: spawning dist/stdio.js\n');

  const responses = await driveStdio([
    {
      jsonrpc: '2.0',
      id: 1,
      method: 'initialize',
      params: {
        protocolVersion: '2024-11-05',
        capabilities: {},
        clientInfo: { name: 'smoke', version: '0' }
      }
    },
    { jsonrpc: '2.0', method: 'notifications/initialized' },
    { jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} },
    {
      jsonrpc: '2.0',
      id: 3,
      method: 'tools/call',
      params: { name: 'echo', arguments: { text: 'smoke-ok' } }
    }
  ]);

  // 1. initialize
  const init = responses.find(r => r.id === 1);
  if (!init?.result?.serverInfo?.name) {
    fail(`initialize did not return serverInfo: ${JSON.stringify(init)}`);
  }
  if (init.result.serverInfo.name !== 'stackone-github-bridge') {
    fail(`unexpected server name: ${init.result.serverInfo.name}`);
  }
  ok(`initialize -> ${init.result.serverInfo.name} v${init.result.serverInfo.version}`);

  // 2. tools/list
  const list = responses.find(r => r.id === 2);
  if (!list?.result?.tools) {
    fail(`tools/list did not return a tools array: ${JSON.stringify(list)}`);
  }
  const names: string[] = list.result.tools.map((t: { name: string }) => t.name).sort();
  if (names.length !== EXPECTED_TOOLS.length) {
    fail(`expected ${EXPECTED_TOOLS.length} tools, got ${names.length}: ${names.join(', ')}`);
  }
  for (let i = 0; i < EXPECTED_TOOLS.length; i++) {
    if (names[i] !== EXPECTED_TOOLS[i]) {
      fail(`tool mismatch at index ${i}: expected "${EXPECTED_TOOLS[i]}", got "${names[i]}"`);
    }
  }
  ok(`tools/list -> ${names.length} tools, matches registry`);

  // 3. tools/call echo
  const echo = responses.find(r => r.id === 3);
  const echoText: string | undefined = echo?.result?.content?.[0]?.text;
  if (!echoText || !echoText.includes('smoke-ok')) {
    fail(`echo round trip failed: ${JSON.stringify(echo)}`);
  }
  ok(`tools/call echo -> round-trip succeeded`);

  process.stdout.write('\nsmoke: PASS (all checks green)\n');
}

main().catch(err => {
  process.stderr.write(`smoke crashed: ${(err as Error).message}\n`);
  process.exit(1);
});
