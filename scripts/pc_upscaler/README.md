# KedaOnlineReader PC 显卡远程超分服务端

本目录提供与 **iOS 端「PC 显卡算力」超分引擎** 配套运行的电脑端轻量推理网关，专为 **NVIDIA RTX 3060 12GB（及各类 CUDA 显卡）+ chaiNNer 用户** 打造。

## 核心特点

1. **直接复用 chaiNNer 环境与模型库**：无需重装庞大环境，双击 `start_pc_upscaler.bat` 会自动寻找 `%APPDATA%\chaiNNer\python\python\python.exe` 启动，直接加载你存给 chaiNNer 用的 `.pth` / `.safetensors` 权重。
2. **自带可视化控制台（`http://127.0.0.1:9090`）**：打开浏览器即可填写 chaiNNer 模型目录、`chfsgui` WebDAV 漫画根目录、访问 Token 和显存常驻数。
3. **双模传输，零等待切换**：
   - **WebDAV 同机硬盘直读**：看通过 `chfsgui` 挂载的电脑漫画时，手机仅发送路径信息，电脑直接从本地硬盘/ZIP读取原图计算并传回 WebP，**0 字节上行流量**；
   - **通用原图直传**：看全网在线图源或手机本地书籍时，自动传输原始压缩图流并支持实时抢占队列与快速滑走取消。
4. **RTX 3060 12GB 优化**：FP16 Tensor Core 加速 + 多模型 LRU 常驻显存 + 自适应羽化分块 + 黑白日漫/全彩韩漫智能双模型路由 + 服务端安全限高（防 iPhone 内存溢出）。

## 快速使用

1. 确保 Windows 防火墙放行 **TCP 9090** 端口（局域网访问需要）；
2. 双击运行 `start_pc_upscaler.bat`；
3. 电脑浏览器打开 `http://127.0.0.1:9090`：
   - 在 **chaiNNer 模型目录** 填入存放 `.pth` / `.safetensors` 模型的路径（如 `D:\AI\chaiNNerModels`）；
   - 如果同时在用 `chfsgui` 给手机开 WebDAV，把 **WebDAV 漫画根目录** 设为与 `chfsgui` 相同的根目录，点击保存；
4. 打开手机端 **KedaOnlineReader（FirstLove）** → **设置 / 阅读器画质增强** → 切换引擎为 **PC 显卡** → 进入 **PC 显卡算力控制台** 填入控制台显示的局域网 IP（或直接点击「从 WebDAV 服务器带出地址」），即可刷新电脑模型并开始超分阅读。
