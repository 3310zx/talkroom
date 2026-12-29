/**
 * Talkroom Cloudflare Worker + D1 自动云同步后端（零依赖、免费额度）。
 *
 * 接口：
 * - GET  /health         健康检查（无需鉴权）
 * - POST /v1/cloud/sync  增量双向同步会话元数据（sync_uuid）与消息（server_id）
 *                        鉴权：Header `Authorization: Bearer <SYNC_TOKEN>`
 */

function json(data, status = 200) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "access-control-allow-origin": "*",
      "access-control-allow-headers": "content-type, authorization",
      "access-control-allow-methods": "GET, POST, OPTIONS",
    },
  });
}

function isAuthorized(request, env) {
  const expected = env.SYNC_TOKEN || "";
  if (!expected) return false;
  const auth = request.headers.get("authorization") || "";
  if (!auth.startsWith("Bearer ")) return false;
  const token = auth.slice(7).trim();
  if (token.length !== expected.length) return false;
  // 常量时间比较，避免时序侧信道
  let diff = 0;
  for (let i = 0; i < token.length; i++) {
    diff |= token.charCodeAt(i) ^ expected.charCodeAt(i);
  }
  return diff === 0;
}

export default {
  async fetch(request, env) {
    if (request.method === "OPTIONS") {
      return json({ ok: true });
    }

    const url = new URL(request.url);
    if (url.pathname === "/health" && request.method === "GET") {
      return json({
        status: "ok",
        service: "talkroom_cloud_sync",
        protocol_version: 1,
      });
    }

    if (url.pathname === "/v1/cloud/sync" && request.method === "POST") {
      if (!isAuthorized(request, env)) {
        return json({ error: "unauthorized", message: "同步令牌无效或未配置" }, 401);
      }

      let body;
      try {
        body = await request.json();
      } catch {
        return json({ error: "bad_request", message: "JSON 解析失败" }, 400);
      }

      const db = env.DB;
      const now = Date.now();
      const convSince = Number(body.conversations_since || 0);
      const msgSince = Number(body.messages_since || 0);
      const limit = Math.min(Math.max(Number(body.limit || 200), 1), 500);

      // 1. 合并客户端上传的会话（按 sync_uuid，updated_at 较新者胜）
      const incomingConvs = Array.isArray(body.conversations) ? body.conversations : [];
      for (const c of incomingConvs) {
        if (!c || typeof c.sync_uuid !== "string" || !c.sync_uuid) continue;
        const updatedAt = Number(c.updated_at || now);
        await db
          .prepare(
            `INSERT INTO conversations (
              sync_uuid, title, model_id, system_prompt, temperature, max_tokens,
              top_p, frequency_penalty, presence_penalty, pinned, archived,
              deleted_at, last_message, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(sync_uuid) DO UPDATE SET
              title = excluded.title,
              model_id = excluded.model_id,
              system_prompt = excluded.system_prompt,
              temperature = excluded.temperature,
              max_tokens = excluded.max_tokens,
              top_p = excluded.top_p,
              frequency_penalty = excluded.frequency_penalty,
              presence_penalty = excluded.presence_penalty,
              pinned = excluded.pinned,
              archived = excluded.archived,
              deleted_at = excluded.deleted_at,
              last_message = excluded.last_message,
              updated_at = excluded.updated_at
            WHERE excluded.updated_at >= conversations.updated_at`
          )
          .bind(
            c.sync_uuid,
            String(c.title || "新会话"),
            c.model_id ?? null,
            c.system_prompt ?? null,
            c.temperature ?? null,
            c.max_tokens ?? null,
            c.top_p ?? null,
            c.frequency_penalty ?? null,
            c.presence_penalty ?? null,
            c.pinned ? 1 : 0,
            c.archived ? 1 : 0,
            c.deleted_at ?? null,
            String(c.last_message || ""),
            Number(c.created_at || updatedAt),
            updatedAt
          )
          .run();
      }

      // 2. 合并客户端上传的消息（按 (device_id, created_at) 幂等去重）
      const incomingMsgs = Array.isArray(body.messages) ? body.messages : [];
      for (const m of incomingMsgs) {
        if (!m || !m.conversation_sync_uuid || !m.device_id || !m.created_at) continue;
        const attachmentsJson =
          m.attachments !== undefined && m.attachments !== null
            ? typeof m.attachments === "string"
              ? m.attachments
              : JSON.stringify(m.attachments)
            : null;
        await db
          .prepare(
            `INSERT INTO messages (
              conversation_sync_uuid, device_id, role, content, content_type,
              status, model_id, prompt_tokens, completion_tokens,
              reasoning_content, reasoning_duration_ms, reasoning_tokens,
              cached_tokens, duration_ms, error_message, attachments_json,
              created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(device_id, created_at) DO UPDATE SET
              content = excluded.content,
              status = excluded.status,
              model_id = excluded.model_id,
              prompt_tokens = excluded.prompt_tokens,
              completion_tokens = excluded.completion_tokens,
              reasoning_content = excluded.reasoning_content,
              reasoning_duration_ms = excluded.reasoning_duration_ms,
              reasoning_tokens = excluded.reasoning_tokens,
              cached_tokens = excluded.cached_tokens,
              duration_ms = excluded.duration_ms,
              error_message = excluded.error_message,
              attachments_json = excluded.attachments_json,
              updated_at = excluded.updated_at
            WHERE excluded.updated_at > messages.updated_at`
          )
          .bind(
            String(m.conversation_sync_uuid),
            String(m.device_id),
            String(m.role || "user"),
            String(m.content || ""),
            String(m.content_type || "text"),
            String(m.status || "done"),
            m.model_id ?? null,
            m.prompt_tokens ?? null,
            m.completion_tokens ?? null,
            m.reasoning_content ?? null,
            m.reasoning_duration_ms ?? null,
            m.reasoning_tokens ?? null,
            m.cached_tokens ?? null,
            m.duration_ms ?? null,
            m.error_message ?? null,
            attachmentsJson,
            Number(m.created_at),
            Number(m.updated_at || m.created_at || now)
          )
          .run();
      }

      // 3. 拉取云端增量会话
      const convRes = await db
        .prepare(
          `SELECT sync_uuid, title, model_id, system_prompt, temperature, max_tokens,
                  top_p, frequency_penalty, presence_penalty, pinned, archived,
                  deleted_at, last_message, created_at, updated_at
           FROM conversations
           WHERE updated_at > ?
           ORDER BY updated_at ASC
           LIMIT ?`
        )
        .bind(convSince, limit)
        .all();

      const conversationsOut = (convRes.results || []).map((row) => ({
        ...row,
        pinned: row.pinned === 1,
        archived: row.archived === 1,
      }));

      // 4. 拉取云端增量消息
      const msgRes = await db
        .prepare(
          `SELECT server_id, conversation_sync_uuid, device_id, role, content,
                  content_type, status, model_id, prompt_tokens, completion_tokens,
                  reasoning_content, reasoning_duration_ms, reasoning_tokens,
                  cached_tokens, duration_ms, error_message, attachments_json,
                  created_at, updated_at
           FROM messages
           WHERE server_id > ?
           ORDER BY server_id ASC
           LIMIT ?`
        )
        .bind(msgSince, limit)
        .all();

      const messagesOut = (msgRes.results || []).map((row) => {
        let attachments = null;
        if (row.attachments_json) {
          try {
            attachments = JSON.parse(row.attachments_json);
          } catch {
            attachments = null;
          }
        }
        const { attachments_json, ...rest } = row;
        return {
          ...rest,
          ...(attachments ? { attachments } : {}),
        };
      });

      return json({
        ok: true,
        conversations: conversationsOut,
        messages: messagesOut,
        server_time: now,
      });
    }

    return json({ error: "not_found" }, 404);
  },
};
