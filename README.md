# 人生故事（雏形）

陪中老年人用语音慢慢聊一生，最后写成一本书：**上篇·真实的人生**，**下篇·如果那年**（在故事里走完当年没走的那条路）。

## 最重要的原则

**原始资料是记忆，加工出来的是产品。** 讲述人的原始录音和机器转写的原文，必须完整保留，任何功能都不能覆盖或删除它们：
- 每段录音都存成 wav，没识别出文字的录音也保留。
- 改错字、替换词语只改“当前文字”，原文另存在 `originalText`，随时能恢复。
- 润色稿、改写稿都是另存的新版本，不动原稿。
- 只有用户亲手删除整本故事时，录音才会删除（会再三提示）。

## 结构

```
lib/                     Flutter App（先做安卓，以后可直接出 iOS）
  main.dart              主题：暖色、大字号、高对比
  models.dart            采访记录、阶段（暖场→童年→读书→工作→成家→如果那年）
  storage.dart           每说一句就存，聊到一半退出不丢
  api.dart               调后端；采访和写故事都是流式返回
  screens/
    home_screen.dart     故事列表、开始新故事
    interview_screen.dart 采访聊天：点一下开始说、再点一下结束；边生成边朗读
    story_screen.dart    生成并排版故事
worker/                  后端（Cloudflare Worker），藏住 API key
  src/index.js           /transcribe 转写  /chat 采访追问  /story 写故事
scripts/patch_android.py CI 里给安卓工程加麦克风权限等
.github/workflows/       build-apk.yml 自动编译 APK；deploy-worker.yml 自动部署后端
```

## 为什么快

- 采访追问用 `claude-haiku-5-5`，并且**流式**返回：第一句话一出来就显示、就开始朗读，不等整段写完。
- 转写默认用 Soniox（`stt-async-v6`），中文识别好；转写完马上删除 Soniox 上的录音。也可以在 `worker/wrangler.toml` 切换成任何 OpenAI 兼容接口（比如 SiliconFlow 的 SenseVoice）。
- 写故事用 `claude-sonnet-5-5`，也是流式，边写边显示。
- 模型都在 `worker/wrangler.toml` 里改。

## 第一次跑起来

在 GitHub 仓库的 **Settings → Secrets and variables → Actions** 里填：

| 类型 | 名字 | 内容 |
|---|---|---|
| Secret | `ANTHROPIC_API_KEY` | Claude API key（console.anthropic.com） |
| Secret | `STT_API_KEY` | Soniox 的 API key |
| Secret | `APP_TOKEN` | 自己随便定一串字符，App 和后端共用，防盗用 |
| Secret | `CLOUDFLARE_API_TOKEN` | Cloudflare 的 API token（用 “Edit Cloudflare Workers” 模板） |
| Variable | `API_BASE` | 可不填，默认 `https://life-story-api.haihuang-work.workers.dev` |

1. 填好前四个 Secret，到 **Actions → Deploy backend → Run workflow** 部署后端，日志最后会给出网址。
2. 把网址填进 Variable `API_BASE`。
3. **Actions → Build APK → Run workflow**，几分钟后在 **Releases** 里下载 `life-story-N.apk`，手机上直接装（华为手机需要允许“安装未知来源应用”）。

以后每次推送到 `main` 都会自动重新编译。

## 本地开发

```bash
# 后端
cd worker
printf 'ANTHROPIC_API_KEY=...\nSTT_API_KEY=...\nAPP_TOKEN=dev\n' > .dev.vars
npx wrangler dev            # http://localhost:8787

# App（安卓模拟器访问电脑用 10.0.2.2）
flutter create --platforms=android --org dev.lumenwork --project-name life_story .
python3 scripts/patch_android.py
flutter run --dart-define=API_BASE=http://10.0.2.2:8787 --dart-define=APP_TOKEN=dev
```

## 还没做的（下一步）

- 改用 Soniox 实时转写（边说边出字，说完立刻就有文字，更快）
- 暖场时上传老照片，让 AI 看照片提问
- 故事配图、导出 PDF / 印成实体书
- 子女远程邀请父母讲述（礼物模式）
- 账号与云端备份（现在记录只存在手机里）
