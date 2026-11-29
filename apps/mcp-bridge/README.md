# grist-mcp — MCP bridge for the Grist REST API

Passes the caller's `Authorization: Bearer <Grist API key>` header to Grist unchanged. The bridge does not validate, refresh, or store keys. Grist resolves the key to a user, and every tool runs with that user's permissions.

```bash
npm ci --registry https://registry.npmmirror.com && npm run build && node dist/server.js
```

Env: `GRIST_API_BASE` (default `http://127.0.0.1:8484/api`), `APP_HOME_URL` (used only to allow the public Host header), `BRIDGE_PORT` (default `8765`). 19 tools; see `src/server.ts`.

Client configuration example:

```json
{
  "mcpServers": {
    "grist": {
      "url": "https://grist.example.org/mcp",
      "headers": {
        "Authorization": "!printf 'Bearer %s' \"$(cat /Users/ken/.pi-pocket/grist-api-key)\""
      }
    }
  }
}
```
