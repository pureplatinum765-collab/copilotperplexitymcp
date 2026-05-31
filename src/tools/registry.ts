/**
 * Single source of truth for the MCP tool catalogue.
 *
 * Both the HTTP server (src/server.ts) and the stdio entry (src/stdio.ts)
 * build their tool registry from this function so the surface stays
 * identical across transports.
 */

import type { GitHubAdapter } from '../adapters/types';
import { createGitHubTools } from './github';
import { echoTool } from './echoTool';
import { greetTool } from './greetTool';
import { perplexityStreamTool, perplexityTool } from './perplexityTool';

export interface McpTool<TInput = any, TOutput = any> {
  name: string;
  description: string;
  schema: {
    input: object;
    output: object;
  };
  invoke(input: TInput): Promise<TOutput>;
}

export function buildTools(adapter: GitHubAdapter): McpTool[] {
  return [
    echoTool,
    greetTool,
    perplexityTool,
    perplexityStreamTool,
    ...createGitHubTools(adapter)
  ];
}
