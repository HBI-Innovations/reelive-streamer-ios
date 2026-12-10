/**
 * ReLive App — WebSocket Relay Server  (korrekte Topologie)
 * Ablage: src/services/relayServer.js
 *
 * Topologie:
 *   iOS Streamer  → wss://.../streamer/{bridgeId}          (eine Verbindung)
 *   Web Controller → wss://.../bridge/control/{bridgeId}   (empfängt connect-Events)
 *                  + wss://.../bridge/data/{bridgeId}/{id}  (Datenaustausch)
 *
 * Ablauf:
 *   1. Web öffnet /bridge/control/{bridgeId} und wartet
 *   2. iOS verbindet sich auf /streamer/{bridgeId}
 *   3. Relay → sendet {type:"connect", data:{connectionId}} an Web via /bridge/control
 *   4. Web öffnet /bridge/data/{bridgeId}/{connectionId}
 *   5. Relay bridget alle Nachrichten: iOS /streamer ↔ Web /bridge/data
 *
 * npm install ws uuid
 */

import { WebSocketServer } from "ws";
import { v4 as uuidv4 } from "uuid";
import { getDb } from "../db/database.js";
import { requireAdmin } from "../middleware/auth.js";

const PREFIX = "/reeliveapp-remote-control-relay";

// bridgeId → WebSocket des Web-Controllers (wartet auf Connect-Events)
const controlSockets = new Map();

// bridgeId → WebSocket des iOS Streamers
const streamerSockets = new Map();

// `${bridgeId}/${connectionId}` → WebSocket des Web-Controllers (Datenaustausch)
const dataSockets = new Map();

// bridgeId → Set<WebSocket> — Online-Status-Abonnenten
const statusSubscribers = new Map();

// ── WebSocket-Upgrade-Handler ────────────────────────────────────────────────

export function attachRelay(server) {
  const wss = new WebSocketServer({ noServer: true });

  server.on("upgrade", (req, socket, head) => {
    const url = req.url;
    if (!url.startsWith(PREFIX)) return;

    const path = url.slice(PREFIX.length);

    const streamerMatch = path.match(/^\/streamer\/([^/]+)$/);
    const controlMatch  = path.match(/^\/bridge\/control\/([^/]+)$/);
    const dataMatch     = path.match(/^\/bridge\/data\/([^/]+)\/([^/]+)$/);
    const statusMatch   = path.match(/^\/status\/([^/]+)$/);

    if (streamerMatch) {
      wss.handleUpgrade(req, socket, head, (ws) =>
        handleStreamer(ws, streamerMatch[1])
      );
    } else if (controlMatch) {
      wss.handleUpgrade(req, socket, head, (ws) =>
        handleControl(ws, controlMatch[1])
      );
    } else if (dataMatch) {
      wss.handleUpgrade(req, socket, head, (ws) =>
        handleData(ws, dataMatch[1], dataMatch[2])
      );
    } else if (statusMatch) {
      wss.handleUpgrade(req, socket, head, (ws) =>
        handleStatus(ws, statusMatch[1])
      );
    } else {
      socket.destroy();
    }
  });
}

// ── Handler: iOS Streamer ────────────────────────────────────────────────────
// iOS App verbindet sich hier. Relay benachrichtigt den Web-Controller
// und bridget danach Nachrichten zwischen iOS und Web-Data-Socket.

function handleStreamer(ws, bridgeId) {
  const existing = streamerSockets.get(bridgeId);
  if (existing?.readyState === existing?.OPEN) existing.close();
  streamerSockets.set(bridgeId, ws);
  broadcastStatus(bridgeId, true);

  // Web-Controller benachrichtigen dass iOS verbunden ist
  const connectionId = uuidv4();
  const control = controlSockets.get(bridgeId);
  if (control?.readyState === control?.OPEN) {
    control.send(JSON.stringify({ type: "connect", data: { connectionId } }));
  }

  // Nachrichten von iOS → an zugehöriges Web-Data-Socket weiterleiten
  ws.on("message", (data) => {
    const dataKey = findDataKey(bridgeId);
    if (dataKey) {
      const dataWs = dataSockets.get(dataKey);
      if (dataWs?.readyState === dataWs?.OPEN) dataWs.send(data);
    }
  });

  ws.on("close", () => {
    if (streamerSockets.get(bridgeId) === ws) {
      streamerSockets.delete(bridgeId);
      broadcastStatus(bridgeId, false);
    }
    // Zugehörige Data-Verbindung schließen
    for (const [key, dataWs] of dataSockets.entries()) {
      if (key.startsWith(`${bridgeId}/`)) {
        dataWs.close();
        dataSockets.delete(key);
      }
    }
  });

  ws.on("error", () => {});
}

// ── Handler: Web Controller Control-Kanal ───────────────────────────────────
// Web-Frontend öffnet diesen Kanal und empfängt {type:"connect"} wenn iOS kommt.

function handleControl(ws, bridgeId) {
  const existing = controlSockets.get(bridgeId);
  if (existing?.readyState === existing?.OPEN) existing.close();
  controlSockets.set(bridgeId, ws);

  ws.on("close", () => {
    if (controlSockets.get(bridgeId) === ws) controlSockets.delete(bridgeId);
  });

  ws.on("error", () => {});
}

// ── Handler: Web Controller Data-Kanal ──────────────────────────────────────
// Web-Frontend öffnet diesen Kanal für den eigentlichen Datenaustausch mit iOS.

function handleData(ws, bridgeId, connectionId) {
  const key = `${bridgeId}/${connectionId}`;
  dataSockets.set(key, ws);

  // Nachrichten von Web → an iOS weiterleiten
  ws.on("message", (data) => {
    const streamer = streamerSockets.get(bridgeId);
    if (streamer?.readyState === streamer?.OPEN) streamer.send(data);
  });

  ws.on("close", () => {
    dataSockets.delete(key);
  });

  ws.on("error", () => {});
}

// ── Handler: Live-Status-Abonnement ─────────────────────────────────────────

function handleStatus(ws, bridgeId) {
  if (!statusSubscribers.has(bridgeId)) statusSubscribers.set(bridgeId, new Set());
  statusSubscribers.get(bridgeId).add(ws);
  ws.send(JSON.stringify({ online: isOnline(bridgeId) }));

  ws.on("close", () => statusSubscribers.get(bridgeId)?.delete(ws));
  ws.on("error", () => {});
}

function broadcastStatus(bridgeId, online) {
  const subs = statusSubscribers.get(bridgeId);
  if (!subs?.size) return;
  const msg = JSON.stringify({ online });
  for (const ws of subs) {
    if (ws.readyState === ws.OPEN) ws.send(msg);
  }
}

function isOnline(bridgeId) {
  const ws = streamerSockets.get(bridgeId);
  return ws != null && ws.readyState === ws.OPEN;
}

function findDataKey(bridgeId) {
  for (const key of dataSockets.keys()) {
    if (key.startsWith(`${bridgeId}/`)) return key;
  }
  return null;
}

// ── HTTP-Routen ──────────────────────────────────────────────────────────────

export function attachRoutes(app) {
  const db = getDb();

  app.post("/api/app/tables/:tableId/remote-control", requireAdmin, (req, res) => {
    const { tableId } = req.params;
    const { password, bridge_id } = req.body;

    if (!password || !bridge_id) {
      return res.status(400).json({ error: "password und bridge_id erforderlich" });
    }

    const table = db.prepare("SELECT id FROM tables WHERE id = ?").get(tableId);
    if (!table) return res.status(404).json({ error: "Tisch nicht gefunden" });

    db.prepare(
      `UPDATE tables
       SET remote_control_password  = ?,
           remote_control_bridge_id = ?
       WHERE id = ?`
    ).run(password, bridge_id, tableId);

    res.json({ ok: true });
  });

  app.get("/api/app/tables/:tableId/remote-control", requireAdmin, (req, res) => {
    const { tableId } = req.params;

    const row = db
      .prepare(
        `SELECT name,
                remote_control_password  AS password,
                remote_control_bridge_id AS bridge_id
         FROM tables WHERE id = ?`
      )
      .get(tableId);

    if (!row) return res.status(404).json({ error: "Tisch nicht gefunden" });
    if (!row.password) return res.status(404).json({ error: "Noch kein iPhone für diesen Tisch verbunden" });

    res.json({
      table_name: row.name,
      password:   row.password,
      bridge_id:  row.bridge_id,
      relay_url:  "wss://buzzershot.reelive.de/reeliveapp-remote-control-relay",
      online:     isOnline(row.bridge_id),
    });
  });

  app.get("/api/admin/remote-control/status", requireAdmin, (req, res) => {
    const rows = db
      .prepare(
        `SELECT id, name, remote_control_bridge_id AS bridge_id
         FROM tables
         WHERE remote_control_bridge_id IS NOT NULL
         ORDER BY name`
      )
      .all();

    res.json(rows.map((t) => ({
      table_id:   t.id,
      table_name: t.name,
      online:     isOnline(t.bridge_id),
      remote_url: `https://buzzershot.reelive.de/remote/${t.id}`,
    })));
  });
}
