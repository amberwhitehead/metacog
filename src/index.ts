import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { createMetacogServer } from "./server.js";

const HOST = process.env.HOST ?? "127.0.0.1";
const PORT = Number(process.env.PORT ?? 8789);

function setCorsHeaders(res: ServerResponse): void {
	res.setHeader("Access-Control-Allow-Origin", "*");
	res.setHeader("Access-Control-Allow-Methods", "POST, OPTIONS");
	res.setHeader(
		"Access-Control-Allow-Headers",
		"Content-Type, Accept, Mcp-Session-Id, Mcp-Protocol-Version"
	);
}

function sendJson(res: ServerResponse, status: number, body: unknown): void {
	res.writeHead(status, { "Content-Type": "application/json" });
	res.end(JSON.stringify(body));
}

async function handleMcpRequest(
	req: IncomingMessage,
	res: ServerResponse
): Promise<void> {
	setCorsHeaders(res);

	if (req.method === "OPTIONS") {
		res.writeHead(204);
		res.end();
		return;
	}

	if (req.method !== "POST") {
		res.setHeader("Allow", "POST, OPTIONS");
		sendJson(res, 405, {
			jsonrpc: "2.0",
			error: { code: -32000, message: "Method not allowed." },
			id: null,
		});
		return;
	}

	const server = createMetacogServer();
	const transport = new StreamableHTTPServerTransport({
		sessionIdGenerator: undefined,
		enableJsonResponse: true,
	});

	res.on("close", () => {
		void transport.close();
		void server.close();
	});

	try {
		await server.connect(transport);
		await transport.handleRequest(req, res);
	} catch (err) {
		console.error("MCP request error:", err);
		if (!res.headersSent) {
			sendJson(res, 500, {
				jsonrpc: "2.0",
				error: { code: -32603, message: "Internal server error" },
				id: null,
			});
		}
	}
}

const httpServer = createServer((req, res) => {
	const url = new URL(req.url ?? "/", `http://${req.headers.host ?? "localhost"}`);

	if (url.pathname === "/health" && req.method === "GET") {
		sendJson(res, 200, { status: "ok" });
		return;
	}

	if (url.pathname === "/mcp" || url.pathname === "/mcp/") {
		void handleMcpRequest(req, res);
		return;
	}

	res.writeHead(404, { "Content-Type": "text/plain" });
	res.end("Not Found");
});

httpServer.listen(PORT, HOST, () => {
	console.log(`metacog MCP server listening on http://${HOST}:${PORT}/mcp`);
});

function shutdown(signal: string): void {
	console.log(`Received ${signal}, shutting down...`);
	httpServer.close(() => process.exit(0));
}

process.on("SIGINT", () => shutdown("SIGINT"));
process.on("SIGTERM", () => shutdown("SIGTERM"));
