#!/usr/bin/env node
/**
 * Stdio entry point for the bridge.
 *
 * Implements the MCP protocol using the official SDK over stdin/stdout,
 * which is what Claude Desktop, Claude Code, and most local MCP clients
 * speak. The HTTP/SSE entry (`server.ts`) is unaffected — both transports
 * share the same `buildTools(adapter)` registry, so the tool surface is
 * identical regardless of how a client reaches it.
 *
 * Critical invariant: stdout is the JSON-RPC channel. Anything we want to
 * log MUST go to stderr. `setLogOutputToStderr(true)` flips the logger
 * before any tool can run.
 *
 * Wire it into Claude Desktop with:
 *   {
 *     "mcpServers": {
 *       "stackone-github-bridge": {
 *         "command": "node",
 *         "args": ["C:\\path\\to\\dist\\stdio.js"],
 *         "env": { "GITHUB_TOKEN": "ghp_..." }
 *       }
 *     }
 *   }
 */

import { Server } from '@modelcontextprotocol/sdk/server/index.js';
import { StdioServerTransport } from '@modelcontextprotocol/sdk/server/stdio.js';
import {
  CallToolRequestSchema,
  ListToolsRequestSchema
} from '@modelcontextprotocol/sdk/types.js';

import { loadConfig } from './config';
import { createGitHubAdapter } from './adapters/factory';
import { GitHubAuth } from './auth/github';
import { createTokenStore } from './auth/tokenStore';
import { AppError } from './lib/errors';
import { log, setLogLevel, setLogOutputToStderr } from './lib/logger';
import { buildTools } from './tools/registry';

async function main(): Promise<void> {
  // Flip BEFORE the first log call so nothing leaks into stdout.
  setLogOutputToStderr(true);

  const config = loadConfig();
  setLogLevel(config.logLevel);

  const tokenStore = createTokenStore(config.github.tokenStorePath);
  const auth = new GitHubAuth(config.github, tokenStore);
  const adapter = createGitHubAdapter(config, auth);
  const tools = buildTools(adapter);

  const server = new Server(
    {
      name: 'stackone-github-bridge',
      version: '1.0.0'
    },
    {
      capabilities: { tools: {} }
    }
  );

  server.setRequestHandler(ListToolsRequestSchema, async () => {
    return {
      tools: tools.map(t => ({
        name: t.name,
        description: t.description,
        // MCP spec calls this `inputSchema`; our internal field is `schema.input`.
        inputSchema: t.schema.input
      }))
    };
  });

  server.setRequestHandler(CallToolRequestSchema, async request => {
    const toolName = request.params.name;
    const tool = tools.find(t => t.name === toolName);
    if (!tool) {
      return {
        content: [{ type: 'text', text: `Unknown tool: ${toolName}` }],
        isError: true
      };
    }

    try {
      const result = await tool.invoke(request.params.arguments ?? {});
      return {
        content: [
          {
            type: 'text',
            text: typeof result === 'string' ? result : JSON.stringify(result, null, 2)
          }
        ]
      };
    } catch (err) {
      const message =
        err instanceof AppError
          ? `${err.code}: ${err.message}`
          : err instanceof Error
            ? err.message
            : 'unknown error';
      log.warn('tool call failed', { tool: toolName, error: message });
      return {
        content: [{ type: 'text', text: message }],
        isError: true
      };
    }
  });

  const transport = new StdioServerTransport();
  await server.connect(transport);
  log.info('stdio MCP server ready', { tools: tools.length });
}

main().catch(err => {
  // Any unhandled error during startup goes to stderr and exits non-zero
  // so the parent process (Claude Desktop) shows a clear failure.
  const message = err instanceof Error ? err.message : String(err);
  process.stderr.write(`stdio server failed to start: ${message}\n`);
  process.exit(1);
});
