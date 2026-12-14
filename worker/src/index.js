// 人生故事 App 后端（Cloudflare Worker）
// 作用：藏住 API key，提供三个接口给 App：
//   POST /transcribe  录音 -> 文字（默认 Soniox；也可切换成任何 OpenAI 兼容的转写接口）
//   POST /chat        采访对话，流式返回下一句提问（快）
//   POST /story       根据整场采访写成“上篇·真实 / 下篇·如果”的故事，流式返回

const STAGES = [
  { key: 'warmup', label: '暖场', goal: '从具体、轻松的小事聊起：家乡在哪、小时候住的房子、一张老照片里的人。不要问大问题。' },
  { key: 'childhood', label: '童年', goal: '童年的家、父母兄弟姐妹、吃的玩的、印象最深的一件事。' },
  { key: 'school', label: '读书', goal: '上学的经历、老师同学、读到哪一步、为什么没再读下去或怎么读下去的。' },
  { key: 'work', label: '工作', goal: '第一份工作、换过的工作、吃过的苦、最骄傲的事。' },
  { key: 'family', label: '成家', goal: '怎么认识另一半、成家、孩子、家里的大事。' },
  { key: 'crossroads', label: '如果那年', goal: '找人生的岔路口。在已经聊到的转折点上，轻轻地问“如果那时选了另一条路，您觉得会怎样？”。不要直接问“有什么遗憾”。让老人自己说出那条没走的路，并追问那条路上的细节：会去哪、会做什么、身边会是谁。' },
];

export default {
  async fetch(request, env, ctx) {
    if (request.method === 'OPTIONS') return new Response(null, { headers: cors() });
    if (env.APP_TOKEN && request.headers.get('x-app-token') !== env.APP_TOKEN) {
      return json({ error: 'unauthorized' }, 401);
    }
    const { pathname } = new URL(request.url);
    try {
      if (request.method === 'GET' && pathname === '/') return json({ ok: true });
      if (request.method !== 'POST') return json({ error: 'method not allowed' }, 405);
      if (pathname === '/transcribe') return await transcribe(request, env, ctx);
      if (pathname === '/chat') return await chat(await request.json(), env);
      if (pathname === '/story') return await story(await request.json(), env);
      return json({ error: 'not found' }, 404);
    } catch (e) {
      return json({ error: String(e?.message || e) }, 500);
    }
  },
};

// ---------- 转写 ----------
async function transcribe(request, env, ctx) {
  const form = await request.formData();
  const file = form.get('file');
  if (!file || typeof file === 'string') return json({ error: 'missing file' }, 400);
  if ((env.STT_PROVIDER || 'soniox') === 'soniox') return await transcribeSoniox(file, env, ctx);
  const out = new FormData();
  out.append('file', file, file.name || 'audio.m4a');
  out.append('model', env.STT_MODEL || 'FunAudioLLM/SenseVoiceSmall');
  const base = (env.STT_BASE_URL || 'https://api.siliconflow.cn/v1').replace(/\/$/, '');
  const res = await fetch(`${base}/audio/transcriptions`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${env.STT_API_KEY}` },
    body: out,
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) return json({ error: data?.error?.message || data?.message || `stt ${res.status}` }, 502);
  // SenseVoice 有时会带 <|zh|><|NEUTRAL|> 之类的标签，去掉
  const text = String(data.text || '').replace(/<\|[^|]*\|>/g, '').trim();
  return json({ text });
}

// Soniox 异步转写：上传 -> 建任务 -> 轮询 -> 取文字 -> 清理
async function transcribeSoniox(file, env, ctx) {
  const base = 'https://api.soniox.com/v1';
  const auth = { Authorization: `Bearer ${env.STT_API_KEY}` };
  const call = async (path, init = {}) => {
    const res = await fetch(base + path, { ...init, headers: { ...auth, ...(init.headers || {}) } });
    const data = res.status === 204 ? {} : await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data?.message || data?.error_message || `soniox ${res.status}`);
    return data;
  };

  const up = new FormData();
  up.append('file', file, file.name || 'audio.m4a');
  const uploaded = await call('/files', { method: 'POST', body: up });
  let tid;
  try {
    const created = await call('/transcriptions', {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        model: env.STT_MODEL || 'stt-async-v6',
        file_id: uploaded.id,
        language_hints: ['zh', 'en'],
      }),
    });
    tid = created.id;
    const deadline = Date.now() + 90_000;
    for (;;) {
      const t = await call(`/transcriptions/${tid}`);
      if (t.status === 'completed') break;
      if (t.status === 'error' || t.status === 'failed') throw new Error(t.error_message || 'soniox 转写失败');
      if (Date.now() > deadline) throw new Error('转写超时');
      await new Promise((r) => setTimeout(r, 300));
    }
    const tr = await call(`/transcriptions/${tid}/transcript`);
    const text = String(tr.text ?? (tr.tokens || []).map((x) => x.text).join('')).trim();
    return json({ text });
  } finally {
    // 不留老人的录音在第三方服务器上
    const cleanup = (async () => {
      if (tid) await call(`/transcriptions/${tid}`, { method: 'DELETE' }).catch(() => {});
      await call(`/files/${uploaded.id}`, { method: 'DELETE' }).catch(() => {});
    })();
    if (ctx?.waitUntil) ctx.waitUntil(cleanup);
  }
}

// ---------- 采访对话 ----------
function interviewSystem(body) {
  const idx = Math.max(0, STAGES.findIndex((s) => s.key === body.stage));
  const stage = STAGES[idx];
  const next = STAGES[idx + 1];
  const name = body.narrator ? `讲述人称呼：${body.narrator}。` : '';
  const answered = Number(body.answersInStage || 0);
  return `你是一位温和、有耐心的人生故事采访者，正在陪一位中老年人聊他的一生，之后会把这些写成一本书。${name}

说话方式：
- 像晚辈陪长辈拉家常，口语、亲切，用“您”。
- 每次只说一两句：先对刚才的话有一个真诚、具体的回应（不要空泛夸奖），再问一个问题。
- 一次只问一个问题，问题要具体，容易回答。
- 多追问细节和感受：那天的天气、吃的什么、谁在场、当时心里怎么想。故事动不动人就靠这些。
- 老人说得少时，换个更具体的角度问；说得多时，顺着最有画面感的那一处追问。
- 回复会被朗读出来，所以不要用列表、括号、表情或任何格式符号。
- 不要评判，不要说教，碰到伤心事先体谅，可以问要不要换个话题。

现在的阶段：「${stage.label}」。这一阶段要聊的：${stage.goal}
这一阶段老人已经回答了 ${answered} 次。
${next
    ? `当这一阶段已经聊出几个有细节的故事（通常回答 5 到 8 次后），或者老人明显想换话题时，就进入下一阶段「${next.label}」：这时你的回复必须以 [[NEXT]] 开头，后面接一句自然的过渡和下一阶段的第一个问题。否则不要写 [[NEXT]]。`
    : '这是最后一个阶段。当那条“没走的路”已经聊得有画面、有细节时，回复以 [[DONE]] 开头，后面温暖地感谢老人，告诉他可以生成故事了。否则不要写 [[DONE]]。'}`;
}

async function chat(body, env) {
  const messages = toAnthropicMessages(body.messages || [], '（采访开始了，请您先打个招呼，说明今天想陪对方聊聊他的人生故事，然后问第一个轻松的问题。）');
  return streamClaude(env, {
    model: env.CHAT_MODEL || 'claude-haiku-5-5',
    max_tokens: 400,
    system: interviewSystem(body),
    messages,
  });
}

// ---------- 生成故事 ----------
async function story(body, env) {
  const transcript = (body.messages || [])
    .map((m) => `${m.role === 'user' ? '讲述人' : '采访者'}：${m.text}`)
    .join('\n');
  const who = body.narrator || '讲述人';
  const system = `你是一位擅长写普通人人生故事的作家，文字朴素、真挚、有画面感，像《平凡的世界》那样贴着生活写。`;
  const prompt = `下面是对「${who}」的采访记录。请把它写成一篇人生故事，分两部分：

上篇·真实的人生：只用采访里讲到的事实，按时间顺序写，用第一人称“我”，保留讲述人自己的说法和口头语，补充合理的场景和感受描写，但不要编造重要事实。

下篇·如果那年：从采访里讲述人提到的那个岔路口（没走的那条路）开始分岔，写他走上另一条路之后的人生，同样用第一人称。要写得具体、温暖、可信，让他在故事里把那个遗憾圆上。结尾回到现在，和真实的人生轻轻呼应。如果采访里没有聊出明确的岔路口，就选一个最重要的人生转折点来分岔。

格式要求：
第一行写书名（不加书名号）。
然后用「上篇·真实的人生」和「下篇·如果那年」作为两个部分的标题，各占一行。
每部分下面分几个小章节，章节标题单独一行，以「第X章 」开头。
不要使用任何 Markdown 符号。全文约 3000 到 5000 字。

采访记录：
${transcript}`;
  return streamClaude(env, {
    model: env.STORY_MODEL || 'claude-sonnet-5-5',
    max_tokens: 12000,
    system,
    messages: [{ role: 'user', content: prompt }],
  });
}

// ---------- 工具函数 ----------
// Claude 要求 user/assistant 交替并以 user 开头；把 App 的记录整理成这个形状
function toAnthropicMessages(list, opener) {
  const out = [{ role: 'user', content: opener }];
  for (const m of list) {
    const role = m.role === 'user' ? 'user' : 'assistant';
    const text = String(m.text || '').trim();
    if (!text) continue;
    const last = out[out.length - 1];
    if (last.role === role) last.content += `\n${text}`;
    else out.push({ role, content: text });
  }
  if (out[out.length - 1].role === 'assistant') out.push({ role: 'user', content: '（嗯。）' });
  return out;
}

// 调 Claude 的流式接口，把文字一块一块直接转发给 App（纯文本流），第一句话很快就能出来
async function streamClaude(env, payload) {
  const res = await fetch('https://api.anthropic.com/v1/messages', {
    method: 'POST',
    headers: {
      'x-api-key': env.ANTHROPIC_API_KEY,
      'anthropic-version': '2023-06-01',
      'content-type': 'application/json',
    },
    body: JSON.stringify({ ...payload, stream: true }),
  });
  if (!res.ok || !res.body) {
    const err = await res.text().catch(() => '');
    return json({ error: `llm ${res.status}: ${err.slice(0, 300)}` }, 502);
  }
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();
  let buf = '';
  const stream = res.body.pipeThrough(
    new TransformStream({
      transform(chunk, controller) {
        buf += decoder.decode(chunk, { stream: true });
        let i;
        while ((i = buf.indexOf('\n')) >= 0) {
          const line = buf.slice(0, i).trim();
          buf = buf.slice(i + 1);
          if (!line.startsWith('data:')) continue;
          try {
            const ev = JSON.parse(line.slice(5));
            if (ev.type === 'content_block_delta' && ev.delta?.type === 'text_delta') {
              controller.enqueue(encoder.encode(ev.delta.text));
            }
          } catch (_) { /* 忽略非 JSON 行 */ }
        }
      },
    }),
  );
  return new Response(stream, {
    headers: { ...cors(), 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-cache' },
  });
}

function json(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { ...cors(), 'content-type': 'application/json; charset=utf-8' },
  });
}

function cors() {
  return {
    'access-control-allow-origin': '*',
    'access-control-allow-headers': 'content-type, x-app-token',
    'access-control-allow-methods': 'GET, POST, OPTIONS',
  };
}
