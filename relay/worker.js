const ROOM = /^\/v1\/room\/([0-9a-f]{64})$/;
const PUSH = /^\/v1\/push\/([0-9a-f]{64})$/;

const JOIN_PAGE = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Sinty invitation</title>
<style>
body { font: 16px/1.5 system-ui, sans-serif; max-width: 34rem; margin: 4rem auto; padding: 0 1.5rem; color: #222; }
h1 { font-size: 1.5rem; }
a.button { display: inline-block; padding: .6rem 1.2rem; border-radius: 999px; background: #3584e4; color: #fff; text-decoration: none; }
code { word-break: break-all; }
</style>
</head>
<body>
<h1>You are invited to work together</h1>
<p>Open this invitation on a computer or phone running Sinty. The person who sent it decides whether to let you in.</p>
<p><a class="button" id="open" href="#">Open in Nearby</a></p>
<p>If nothing happens, open Nearby, choose Join with a Link and paste this address:</p>
<p><code id="link"></code></p>
<script>
document.getElementById("link").textContent = location.href;
document.getElementById("open").href = "sinty-join:" + location.href;
</script>
</body>
</html>`;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const room = url.pathname.match(ROOM);
    if (room) {
      if (request.headers.get("Upgrade") !== "websocket") return new Response("expected a websocket\n", { status: 426 });
      return env.ROOMS.get(env.ROOMS.idFromName(room[1])).fetch(request);
    }
    if (PUSH.test(url.pathname)) return new Response("push is not offered by this relay\n", { status: 501 });
    if (url.pathname === "/join") {
      return new Response(JOIN_PAGE, {
        headers: {
          "content-type": "text/html; charset=utf-8",
          "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'",
          "referrer-policy": "no-referrer",
        },
      });
    }
    if (url.pathname === "/") return new Response("Sinty relay\n");
    return new Response("not found\n", { status: 404 });
  },
};

export class Room {
  constructor(state) {
    this.state = state;
  }

  async fetch() {
    if (this.state.getWebSockets().length >= 2) return new Response("this room is full\n", { status: 409 });
    const [client, server] = Object.values(new WebSocketPair());
    this.state.acceptWebSocket(server);
    const others = this.state.getWebSockets().filter((ws) => ws !== server);
    if (others.length === 1) {
      others[0].send("peer");
      server.send("peer");
    }
    return new Response(null, { status: 101, webSocket: client });
  }

  webSocketMessage(ws, message) {
    if (typeof message === "string") return;
    for (const other of this.state.getWebSockets()) {
      if (other !== ws) other.send(message);
    }
  }

  webSocketClose(ws, code) {
    this.leave(ws, code);
  }

  webSocketError(ws) {
    this.leave(ws, 1011);
  }

  leave(ws, code) {
    for (const other of this.state.getWebSockets()) {
      if (other !== ws) other.send("gone");
    }
    try {
      ws.close(code === 1005 || code === 1006 ? 1000 : code, "left");
    } catch (e) {
    }
  }
}
