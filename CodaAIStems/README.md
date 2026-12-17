# CodaAIStems — AI 本地伴奏双轨插件

独立注入 dylib 插件，给现有 Coda（官方 0.1.7 / 0.1.8 或 lanrenwanji 插件合集包）加上 91vrvd 增强版的「本地 AI 分轨 + 双轨播放」：HTDemucs 本地分轨，原唱 / 纯伴奏 / 纯人声 / 跟唱切换，各轨音量可调。不是 IPA 整包，不改宿主源码。

- 文件：`CodaAIStems.dylib`（arm64，iOS 16.2+，未签名）
- 版本标识：`CodaVer|AIStems|1.0.2`（写在二进制里，供插件收纳将来识别）

## 注入方法

和 lanrenwanji 合集里的其他 dylib 一样注入：

1. 把 `CodaAIStems.dylib` 放进 `Payload/CodaIOS.app/Frameworks/`
2. 给主程序 `CodaIOS` 加一条 `LC_LOAD_DYLIB`，路径 `@rpath/CodaAIStems.dylib`（可用 lanrenwanji 仓库的 `Scripts/add_load_command` 思路，或任意注入工具如 Sideloadly / TrollStore 的注入功能）
3. 用自己的证书重签整个包（保留 `PlugIns/` 里的扩展），安装

插件只认主程序可执行名 `CodaIOS`，误注入其他 App 不会触发。

## 开关与入口

- **三指长按**任意界面（约 0.6 秒）打开插件设置页。双指长按是 CodaTweak 的设置手势，本插件用三指避免冲突，两者可共存。
- 设置页开关默认**关**。关时：没有悬浮按钮、没有任何界面、不下载/不加载模型、不跑分轨、不捕获歌曲流地址；关开关瞬间停双轨、取消分轨与歌曲下载、卸载模型、清空内存中的流地址记录。已下载模型与分轨缓存保留。
- 开后出现可拖动的「伴奏」悬浮按钮（位置记住，避开底栏与灵动岛）：**点按**打开双轨页，**长按**进设置。
- 开关存 `Documents/CodaPlugins.plist` 的 `AIStemsEnabled` 键，与插件收纳共用同一文件；收纳页清单是硬编码的，本插件暂时不会出现在收纳列表里，将来收纳页可直接接这个键。
- 模型在设置页「模型管理」里**手动**下载（HTDemucs FP16，约 233 MB），也可导入本地 `.mlpackage` / `.mlmodelc`。插件不预置、不自动下载任何模型。数据都在 `Documents/CodaAIStems/`，删掉该目录即清干净。

模型下载（1.0.1 起）：分块写入（不再逐字节读），优先走镜像 hf-mirror.com、失败自动切官方 huggingface.co，大文件 6 连接 Range 并行分段（服务端不支持 Range 自动退单连接），界面显示当前源、实时速度与预计剩余时间。取消/失败/杀 App 后未完成部分保留在 `Documents/CodaAIStems/Downloads/`，再次下载断点续传；不想续传时在模型页点「清除未完成下载」。每个文件下完按精确字节数校验，大小不符不安装。

分轨结果（本地/在线同一缓存）持久化在 `Documents/CodaAIStems/StemCache/`，按规范化歌名/歌手/专辑词元+时长识别（标题异常、字段互换、时长 ±1.5 秒抖动都能命中，旧版缓存目录兼容），换歌切回、关开关、重启 App 都保留并秒开双轨，不重复下载/分轨；只有在模型管理页手动清缓存才删（那里显示已缓存歌曲数与占用）。

## 分轨方式：本地 / 在线（1.0.2 起，设置里切换，默认本地）

三指长按进设置 →「分轨方式」。在线方式把整首歌曲上传云端分轨，下载人声+伴奏轨进同一分轨缓存，双轨播放不变；上传/排队/分轨/下载分阶段显示进度，可取消，失败可一键切本地重试。开关关闭时不上传、不轮询。Token/Key 存 Keychain，不进明文文件。

- **本地**：CoreML（ANE+GPU+CPU），不上传，需下载模型。
- **Replicate 在线**：填 API token，模型默认 `ryan5453/demucs`（公开 Demucs，可改 `owner/name` 或 `owner/name:版本id`）。按计算秒数计费，一首歌预计约 0.03–0.08 美元，以模型页现价为准。
- **HuggingFace 免费**：Gradio Space queue API，默认 Space `owiedotch/demucs-stem-separation`，可改地址（`owner/name` 或完整 URL），HF token 可选。免费社区服务会休眠/排队/变更，不稳定。
- **自定义 API**：填 API 地址、API Key、模型名，协议如下。

### 自定义 API 协议

请求：`POST {API地址}`，`multipart/form-data`，字段 `file`=音频文件、`model`=模型名，请求头 `Authorization: Bearer <API Key>`。

响应 JSON 二选一：

1. 直接完成：`{"vocals_url": "https://…/vocals.mp3", "accompaniment_url": "https://…/no_vocals.mp3"}`
2. 异步任务：`{"task_id": "…", "status_url": "https://…/tasks/…"}`，插件 GET `status_url`（带同一 Authorization）轮询，直到 `{"status": "succeeded", "vocals_url": …, "accompaniment_url": …}`；`status:"failed"` 带 `error` 字段显示失败原因。

字段名容错：人声认 `vocals`/`vocals_url`，伴奏认 `accompaniment`/`no_vocals`/`instrumental`（及各自 `_url` 后缀）；也可返回四轨 `drums/bass/other`，插件本地合成伴奏。

最小服务端示例（自己有 GPU 机器时，FastAPI + Demucs 一行命令包装）：

```python
# pip install fastapi uvicorn python-multipart demucs
import subprocess, uuid, pathlib
from fastapi import FastAPI, UploadFile, Header, HTTPException
from fastapi.staticfiles import StaticFiles

app = FastAPI()
out = pathlib.Path("out"); out.mkdir(exist_ok=True)
app.mount("/files", StaticFiles(directory=out), name="files")
API_KEY = "改成你的key"

@app.post("/separate")
async def separate(file: UploadFile, model: str = "htdemucs",
                   authorization: str = Header(default="")):
    if authorization != f"Bearer {API_KEY}":
        raise HTTPException(401)
    job = uuid.uuid4().hex
    src = out / f"{job}-{file.filename}"
    src.write_bytes(await file.read())
    subprocess.run(["demucs", "-n", model, "--two-stems=vocals", "--mp3",
                    "-o", str(out / job), str(src)], check=True)
    stem_dir = next((out / job).rglob("vocals.mp3")).parent
    base = f"/files/{stem_dir.relative_to(out)}"
    return {"vocals_url": f"{base}/vocals.mp3",
            "accompaniment_url": f"{base}/no_vocals.mp3"}
# uvicorn server:app --host 0.0.0.0 --port 8000（前面再套 https 反代）
```

返回相对路径也可以，插件按 API 地址解析。

## 下载当前歌曲并分轨（不用播完，1.0.2 起）

宿主是按需 Range 流式播放、播完才提交完整缓存，只靠扫缓存就必须播完。1.0.2 起插件在注入时 hook `AVURLAsset` 创建与带 Range 的音频请求，捕获当前歌曲的流地址（**只存内存、只记最近几条、不落盘不外传、开关关时不捕获且清空**）。双轨页没找到完整本地文件时点「下载当前歌曲并分轨」：插件用捕获的地址并行 Range 全速下载整首（进度/速度/可取消，服务端不支持 Range 自动单连接），校验时长与当前歌曲 ±3 秒对得上才分轨，对不上丢弃并提示。下载的歌曲存在 `Documents/CodaAIStems/Downloads/Songs/` 并记住，下次同歌直接用。没捕获到地址时（例如注入前本首已在播）切歌或重播本首再点。加密格式流（mflac/qmc 等）下载下来也无法分轨，会如实提示。

## 当前歌曲与本地文件匹配（限制必读）

纯注入拿不到宿主内部的歌曲 id，只能读系统 Now Playing 信息（歌名/歌手/时长/进度），再在 App 沙盒里按下面顺序找完整本地音频（1.0.2 起）：

1. 你之前为这首歌手动点选过的文件（记住，下次自动用；文件被清掉则失效重选）
2. 离线元数据索引（`Offline/metadata/*/track-<id>.json`，歌名含别名/译名、歌手容忍只写第一歌手或顺序差异、时长 ±3 秒）→ 流缓存文件（校验大小）或下载文件。注意宿主只在**下载**时写这个索引，单纯流式播放缓存完整的歌没有索引条目
3. `Documents/下载/` 里的可读文件名 `歌手 - 歌名.<ext>`
4. 扫描流缓存（`Library/Caches/<namespace>/audio/`，两个 namespace 都查，排除未下完的 `partial/`）、离线目录与下载目录里所有完整音频，按时长 ±1.5 秒找候选：只有一个候选、或内嵌标签（歌名/歌手/专辑）能明确区分时自动用；多个候选分不清时双轨页列出候选（格式/大小/时长/缓存时间）让你点选，绝不乱猜错歌
5. 兜底：双轨页「手动选择音频文件」选任意普通音频文件，复制进插件目录后直接分轨并记住

匹配失败时双轨页会显示诊断（当前歌名/歌手/时长、各目录完整文件数、时长接近的候选数），截图反馈带上这块。缓存若是加密格式（mflac/qmc 等，AVAudioFile 打不开）会如实提示无法分轨，建议下载无损/普通格式或手动选文件。**常见情况**：一首歌第一次流式播放还没缓存完整时，本地只有未下完的 `.part`——不用播完，点「下载当前歌曲并分轨」即可；或完整播放/下载后再点「重新扫描」。

双轨播放期间主播放器暂停；「切回主播放」会尝试把进度同步回主播放器并恢复播放（定位走 MediaRemote 尽力而为，宿主若忽略定位命令则从暂停处继续）。切歌会自动停掉上一首的双轨。

## 构建

```bash
make            # 产出 build/CodaAIStems.dylib
```

编译参数与 lanrenwanji/coda-plugins 的 Makefile 一致：`arm64-apple-ios16.2`、`-dynamiclib`、`install_name @rpath/CodaAIStems.dylib`。

## 来源与许可

分轨/双轨移植自 91vrvd/Coda 增强版（AGPL-3.0，基于 Wow-CaiCai/Coda）；HTDemucs 模型 MIT，CoreML 转换来自 huggingface.co/dexxdean/htdemucs-coreml；注入范式参考 lanrenwanji/coda-plugins。详见 ThirdPartyNotices.md。

<!-- build retry: runner queue -->
<!-- build retry 2 -->
<!-- build retry 3 -->

<!-- ci retry: run7 queue cancelled -->
<!-- ci retry: run8 queue cancelled -->

<!-- ci retry: 1.0.2 queue -->

<!-- ci retry 2: 1.0.2 queue -->

<!-- ci retry 3: 1.0.2 queue -->

<!-- ci retry 4: run25 queue cancelled -->
