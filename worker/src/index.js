// 人生故事 App 后端（Cloudflare Worker）
// 作用：藏住 API key，提供这些接口给 App：
//   POST /rt-key      发一个几分钟有效的 Soniox 临时 key，App 用它边录边实时转写
//   POST /transcribe  录音文件 -> 文字（实时转写失败时的后备；默认 Soniox，也可切换 OpenAI 兼容接口）
//   POST /chat        采访对话，流式返回下一句提问（快）
//   POST /tts         把一句话读出来（Soniox 自然人声，温暖语气），返回 mp3
//   POST /voices      可选的声音列表
//   POST /plan        和用户商量“怎么加入想象改写”，流式返回
//   POST /story       写故事：mode=polish 只按原意润色；mode=imagine 按商量好的方向改写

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
      if (pathname === '/plan') return await plan(await request.json(), env);
      if (pathname === '/rt-key') return await rtKey(env);
      if (pathname === '/tts') return await tts(await request.json(), env);
      if (pathname === '/voices') return await voices(env);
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
- 像家里贴心的晚辈陪长辈拉家常，口语、亲切，用“您”。可以自然地用“嗯”“哎呀”“是吗”这类语气词，让人觉得是在聊天，不是在做调查，但别每句都用。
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

// ---------- 故事 ----------
// 讲述人说过的话（原稿），按阶段整理好，作为写作的唯一事实来源
function oralText(body) {
  const label = Object.fromEntries(STAGES.map((s) => [s.key, s.label]));
  const parts = [];
  let cur = null;
  for (const m of body.messages || []) {
    if (m.role === 'user') {
      if (m.stage !== cur) { cur = m.stage; parts.push(`\n【${label[cur] || '其他'}】`); }
      parts.push(String(m.text || '').trim());
    } else {
      // 采访者的问题只做上下文，帮助理解回答
      parts.push(`（问：${String(m.text || '').trim()}）`);
    }
  }
  return parts.join('\n').trim();
}

const STORY_FORMAT = `格式要求：
第一行写书名（不加书名号）。
每个小章节的标题单独一行，以「第X章 」开头。
如果分了上下两篇，篇名单独一行，以「上篇」或「下篇」开头。
不要使用任何 Markdown 符号。`;

async function story(body, env) {
  const who = body.narrator || '讲述人';
  const oral = oralText(body);
  let prompt;
  if (body.mode === 'imagine') {
    const planText = (body.plan || [])
      .map((m) => `${m.role === 'user' ? '用户' : '编辑'}：${m.text}`)
      .join('\n');
    prompt = `下面是「${who}」的口述原稿，以及用户和编辑商量好的改写方向。请按商量好的方向写一篇加入想象的人生故事。

规则：
1. 只在用户同意的地方加入想象，其余部分严格忠于口述原稿，不编造原稿里没有的重要事实。
2. 想象的部分要具体、温暖、可信，符合讲述人的身份、年代和说话习惯。
3. 用第一人称“我”，保留讲述人自己的说法和口头语。
4. 如果商量的方向是从某个岔路口分岔，就分「上篇·真实的人生」和「下篇·如果那年」两篇，上篇写到岔路口为止。
5. 用户在商量里提出的每一个具体要求都要做到。

${STORY_FORMAT}

【商量记录】
${planText || '（无）'}

【口述原稿】
${oral}`;
  } else {
    prompt = `下面是「${who}」的口述原稿。请按原意把它润色成一篇人生故事。

规则（非常重要）：
1. 只做润色和整理：理顺语句、去掉重复和口误、按时间顺序排好、分成章节。
2. 不添加原稿里没有的事件、人物、细节、对话或心理活动，不替讲述人抒情，不升华。
3. 尽量保留讲述人自己的说法、方言词和口头语，读起来要像他本人在讲。
4. 用第一人称“我”。
5. 原稿里没说清楚的地方，就照原样留着，不要猜。

${STORY_FORMAT}

【口述原稿】
${oral}`;
  }
  return streamClaude(env, {
    model: env.STORY_MODEL || 'claude-sonnet-5-5',
    max_tokens: 12000,
    system: '你是一位擅长帮普通人整理回忆录的编辑，文字朴素、真挚，最看重忠实于讲述人。',
    messages: [{ role: 'user', content: prompt }],
  });
}

// 和用户商量“加入想象”的改写方向
async function plan(body, env) {
  const who = body.narrator || '讲述人';
  const system = `你是一位回忆录编辑，正在和用户商量：要不要、以及怎样在「${who}」的故事里加入想象，比如走一走当年没走的路、圆一个遗憾。
做法：
- 第一次发言：根据口述原稿，提出 2 到 3 个具体的改写方向，每个用一两句话说清楚（从哪件事分岔、想象成什么样），编号写出来。最后问用户想选哪个，或者有自己的想法。
- 之后每次：针对用户的想法，最多追问一个关键问题（比如分岔后身边是谁、想要怎样的结局、哪些真实的部分一定不能改）。
- 当方向已经清楚时，用两三句话复述最终方案，告诉用户可以点“按这个写”。
- 口语、亲切、简短，不用 Markdown 符号。不要自己开始写故事。

【口述原稿】
${oralText(body)}`;
  const messages = toAnthropicMessages(body.plan || [], '（请先根据口述原稿提出几个改写方向。）');
  return streamClaude(env, { model: env.CHAT_MODEL || 'claude-haiku-5-5', max_tokens: 800, system, messages });
}

// ---------- 实时转写的临时 key ----------
async function rtKey(env) {
  const res = await fetch('https://api.soniox.com/v1/auth/temporary-api-key', {
    method: 'POST',
    headers: { Authorization: `Bearer ${env.STT_API_KEY}`, 'content-type': 'application/json' },
    body: JSON.stringify({ usage_type: 'transcribe_websocket', expires_in_seconds: 300 }),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok || !data.api_key) {
    return json({ error: data?.message || data?.error_message || `soniox ${res.status}` }, 502);
  }
  return json({ api_key: data.api_key, model: env.RT_MODEL || 'stt-rt-v6' });
}

// ---------- 朗读 ----------
async function tts(body, env) {
  const text = String(body.text || '').trim();
  if (!text) return json({ error: 'empty text' }, 400);
  const tone = env.TTS_TONE ?? '[warm]';
  const res = await fetch('https://tts-rt.soniox.com/tts', {
    method: 'POST',
    headers: { Authorization: `Bearer ${env.STT_API_KEY}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      model: env.TTS_MODEL || 'tts-rt-v2',
      language: 'zh',
      voice: body.voice || env.TTS_VOICE || 'Adrian',
      audio_format: 'mp3',
      speed: clamp(Number(body.speed) || 0.95, 0.7, 1.3),
      text: tone ? `${tone} ${text}` : text,
    }),
  });
  if (!res.ok) {
    const err = await res.text().catch(() => '');
    return json({ error: `tts ${res.status}: ${err.slice(0, 200)}` }, 502);
  }
  return new Response(res.body, { headers: { ...cors(), 'content-type': 'audio/mpeg' } });
}

async function voices(env) {
  const res = await fetch('https://api.soniox.com/v1/tts-models', {
    headers: { Authorization: `Bearer ${env.STT_API_KEY}` },
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) return json({ error: data?.message || `soniox ${res.status}` }, 502);
  const want = env.TTS_MODEL || 'tts-rt-v2';
  const model = (data.models || []).find((m) => m.id === want) || (data.models || [])[0] || {};
  return json({
    model: model.id,
    default: env.TTS_VOICE || 'Adrian',
    voices: (model.voices || []).map((v) => ({ id: v.id, gender: v.gender, description: v.description || '' })),
  });
}

function clamp(v, lo, hi) {
  return Math.min(hi, Math.max(lo, v));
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
