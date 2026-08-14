# DeepSeek Harness 一键设置 OpenCode（朋友版）

One-click setup of DeepSeek Harness (`dsh`) to use the OpenCode Go gateway with `deepseek-v4-flash` (default) and `deepseek-v4-pro`.

## What it does / 功能

- Downloads a portable Node.js 22 if needed (npmmirror mirror, no admin)
- Installs the official `@deepseek-ai/dsh` via npm (mainland-China mirror)
- Points dsh's DeepSeek adapter at `https://opencode.ai/zen/go/v1`, key from `OPENCODE_API_KEY`
- Installs the missing `standard` agent preset (fixes "workspace pick flashes away / cannot create session")
- Verifies the gateway, starts the Web UI, and opens the browser

## Usage / 使用

1. Extract the folder anywhere. 把整个文件夹解压到任意位置。
2. Double-click `双击开始.bat`. 双击“双击开始.bat”。
3. Enter your OpenCode API key on first run (stored only in the Windows user environment variable `OPENCODE_API_KEY`).
4. Open `http://127.0.0.1:3080` when the script finishes (browser opens automatically).
5. New conversation -> choose a workspace -> use `deepseek-v4-flash` / `deepseek-v4-pro`.

Later, double-click `启动马套.bat` to start/attach the Web UI.

## Fallback / 备选

If the npm install fails, right-click `源码构建安装.ps1` -> Run with PowerShell. It clones the official repo through the gh-proxy mirror, builds it (10-20 min), then runs the same setup steps.

## Privacy / 隐私

No API keys are bundled or written into config files. The key lives only in your user environment variable. `setup.log` records steps/errors only, never keys.

Uninstall: delete this folder; optionally remove `%USERPROFILE%\.dsh` and `%LOCALAPPDATA%\dsh-opencode-tools`.

## License / 许可证

MIT License. The bundled `standard-agent.cordis.yml` comes from [deepseek-ai/deepseek-harness](https://github.com/deepseek-ai/deepseek-harness) (MIT).

标准预设文件来自 DeepSeek Harness 官方仓库（MIT 协议），其余工具代码按 MIT 协议开源。
