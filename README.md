# CrossDesk RPM（非官方 Fedora 重打包）

把 [kunkundi/crossdesk](https://github.com/kunkundi/crossdesk) 官方发布的 Linux `.deb` 重打包为 Fedora `.rpm`，并通过 GitHub Actions **定时检查上游新版本、自动构建并发布**。

- 运行时不需要 `.deb`、`apt` 或 `dpkg`，由 `dnf` 安装/升级/卸载
- 安装路径与上游一致：`/usr/bin/crossdesk`（包装脚本）、`/usr/lib/crossdesk/`（主程序 + 私有 Slint 运行库）
- 上游应用内更新（只支持 `dpkg/apt` 和 `.deb`）已禁用，升级统一走 `dnf`

> 非官方重打包，与 CrossDesk 上游无关。打包问题请提到本仓库，不要提到上游。

## 工作原理

工作流：[`.github/workflows/build-rpm.yml`](.github/workflows/build-rpm.yml)

| 触发方式 | 行为 |
| --- | --- |
| `schedule`（每 6 小时的第 23 分钟：`23 */6 * * *`） | 查询上游最新 Release，若出现新的、带 `crossdesk-linux-amd64-*.deb` 的版本则构建并发布 |
| `workflow_dispatch`（手动 Run workflow） | 可指定 `upstream_tag`（留空=最新）和 `force`（即使该版本已打包也重建并覆盖产物） |
| `push` 到 `main` 且改动 `SPECS/`、`scripts/`、`LICENSE` 或 workflow | 以 `force` 方式重建当前上游最新版并覆盖 `rpm-repo` 中的同名包，便于验证打包改动 |

每次实际构建时：

1. `scripts/resolve_upstream.py` 调用 GitHub API，选取最新一个**非草稿且包含 `crossdesk-linux-amd64-*.deb`** 的 Release，解析出 RPM 的 `Version` / `Release`（例：`v1.7.13-4-20261221` → `1.7.13-20261221.4`；`v1.7.13-20261217` → `1.7.13-20261217`，日期在前保证同版本号下新构建的 Release 一定更大）。
2. 若本仓库已存在同名 Release 且已经附带 `.x86_64.rpm`，则跳过构建（`force` 时除外）。
3. 在 `fedora:45` 容器内下载官方 `.deb` 并校验 SHA-256（API 提供 `digest` 时），由 `SPECS/crossdesk.spec.in` 生成 spec，`rpmbuild` 生成二进制包和源码包。
4. 创建/更新 GitHub Release（tag 与上游相同，如 `v1.7.13-4-20261221`），上传：
   - `crossdesk-<version>-<release>.fc45.x86_64.rpm`
   - `crossdesk-<version>-<release>.fc45.src.rpm`
   - `SHA256SUMS`
5. 更新 `rpm-repo` 分支（无人值守的 dnf 仓库）：把新 RPM 放入 `x86_64/`、旧包保留最近 5 个版本，并用 `createrepo_c` 生成 `repodata/`。

仓库结构：

```
.
├── .github/workflows/build-rpm.yml   # 定时构建、发布 Release、更新 dnf 仓库
├── SPECS/crossdesk.spec.in           # RPM spec 模板（构建时替换占位符）
├── scripts/
│   ├── resolve_upstream.py           # 解析上游最新 Release / 版本映射
│   ├── build-rpm.sh                  # 下载 deb、生成 spec、rpmbuild
│   └── ci-build.sh                   # fedora:45 容器入口（缺依赖时自动安装）
├── LICENSE                           # 上游 GPL-3.0 文本，打进 %license
└── README.md
```

## 部署到 GitHub

1. 新建一个 GitHub 仓库（建议公开；私有仓库无法匿名使用下面的 dnf 仓库链接），把本目录推送到 `main` 分支。
2. 仓库 **Settings → Actions → General → Workflow permissions** 选择 **Read and write permissions**（或确认 workflow 级 `permissions: contents: write` 生效），否则创建 Release / 推送 `rpm-repo` 分支会报 403。
3. 在 **Actions** 页启用工作流，可先手动 **Run workflow** 跑一次；首次运行会自动创建 `rpm-repo` 分支。
4. 把下文的 `<OWNER>`、`<REPO>` 替换成你的 GitHub 用户名和仓库名。

无需配置任何 Secret，使用内置的 `GITHUB_TOKEN`。

## 安装

RPM 面向 **Fedora 45 x86_64** 构建（包名带 `.fc45`），根文件系统为上游官方二进制（glibc 2.31 基线）。

### 方式 A：使用 dnf 仓库（推荐，可自动更新）

工作流会把包和 `repodata` 写到 `rpm-repo` 分支，可以直接当作 dnf 仓库。写入仓库配置：

```bash
sudo tee /etc/yum.repos.d/crossdesk-rpm.repo >/dev/null <<'EOF'
[crossdesk-rpm]
name=CrossDesk (unofficial Fedora RPM)
baseurl=https://raw.githubusercontent.com/<OWNER>/<REPO>/rpm-repo/x86_64/
enabled=1
gpgcheck=0
repo_gpgcheck=0
skip_if_unavailable=1
EOF

sudo dnf makecache
sudo dnf install crossdesk
```

说明：

- 仓库未做 GPG 签名，因此 `gpgcheck=0`；介意的话请用方式 B 并自行核对 `SHA256SUMS`。
- `raw.githubusercontent.com` 在国内可能访问不稳定；也可以启用 GitHub Pages（见下）后把 `baseurl` 换成 `https://<OWNER>.github.io/<REPO>/x86_64/`。

#### 可选：用 GitHub Pages 托管仓库

仓库 **Settings → Pages → Build and deployment**：Source 选 **Deploy from a branch**，Branch 选 `rpm-repo` / `/ (root)`。之后把 repo 文件的 `baseurl` 改为：

```
baseurl=https://<OWNER>.github.io/<REPO>/x86_64/
```

（Pages 首次生效有几十秒延迟。）

### 方式 B：直接从 GitHub Releases 安装

1. 打开 `https://github.com/<OWNER>/<REPO>/releases/latest`，下载：
   - `crossdesk-<version>-<release>.fc45.x86_64.rpm`
   - `SHA256SUMS`（可选，校验用）
2. 校验并安装：

```bash
sha256sum -c SHA256SUMS --ignore-missing   # 只校验已下载的 rpm

sudo dnf install ./crossdesk-<version>-<release>.fc45.x86_64.rpm
```

或直接指定版本标签：

```bash
sudo dnf install "https://github.com/<OWNER>/<REPO>/releases/download/<TAG>/crossdesk-<version>-<release>.fc45.x86_64.rpm"
```

> 不要用 `rpm -ivh`（不会解析依赖）；用 `dnf install ./xxx.rpm`。依赖由 spec 中的 `Requires` 和 rpmbuild 自动生成的 soname 依赖解析。

## 更新

### dnf 仓库用户

上游发布新版本后，定时任务通常几小时内构建并同步到 `rpm-repo`。之后：

```bash
sudo dnf upgrade --refresh crossdesk
```

查看可升级版本 / 当前版本：

```bash
dnf list --showduplicates crossdesk
rpm -q crossdesk
```

仓库保留最近 5 个版本，可临时降级：

```bash
sudo dnf downgrade crossdesk
```

### 直接下载用户

每次重新打开 Releases 最新页，下载新的 `.rpm` 后直接装即可（`dnf` 会把已安装的旧包升级掉）：

```bash
sudo dnf install ./crossdesk-<new-version>-<new-release>.fc45.x86_64.rpm
```

### 关于应用内更新

Fedora 上**不要**使用 CrossDesk 应用内的“检查更新”去下载安装包：上游的更新逻辑写死了 `.deb` + `dpkg/apt`。本 RPM 删除了 `/usr/lib/crossdesk/package-name` 标记，所以应用内检查更新只会打开 GitHub Releases 页面，不会尝试调用 `apt-get`。请始终用 `dnf` 升级。

## 卸载与回退

```bash
sudo dnf remove crossdesk          # 卸载（用户配置 ~/.cache/CrossDesk、~/.config/CrossDesk 保留）
```

回退到旧版：

```bash
sudo dnf downgrade crossdesk       # dnf 仓库里还保留最近 5 个版本时可用
```

## 与官方 `.deb` 的差异

| 项 | 说明 |
| --- | --- |
| 更新方式 | 移除 `package-name` 标记，禁用走 `apt` 的包内更新；升级走 `dnf` |
| 依赖 | `Requires: alsa-lib, fuse3`（运行期 `dlopen`），直接链接库由 rpmbuild 自动生成 soname 依赖；`Recommends:` `pipewire-libs`、`xdg-desktop-portal`、`(xdg-desktop-portal-kde or xdg-desktop-portal-gtk or xdg-desktop-portal-wlr)`、`(libayatana-appindicator-gtk3 or libappindicator-gtk3)`、`libsecret`、`polkit` |
| 许可 | 附带 `/usr/share/licenses/crossdesk/LICENSE`（GPL-3.0-only） |
| 内容 | 上游 `.deb` 的二进制原样重打包，文件路径与上游一致；不重新 strip、不生成 debuginfo |
| 新增文件（1.7.13+） | 打包上游的 X11 登录界面辅助组件：`/usr/sbin/crossdesk-x11-login`、`/usr/lib/crossdesk/crossdesk-x11-autostart` 及 3 个 systemd 单元（`crossdesk-x11-login@.service`、`crossdesk-x11-profile@.service`、`crossdesk-x11-profile.socket`）；`%post` 执行 `daemon-reload`（升级时 `try-restart` 已启用的登录单元），`%preun` 在卸载时调用上游 `crossdesk-x11-autostart uninstall` 并停用相关登录单元 |

> `/usr/lib/crossdesk/` 私有目录与 `crossdesk-x11-*` systemd 单元在 spec 中使用通配符匹配，上游以后往这两个位置新增文件时不会再报 `Installed (but unpackaged) file(s) found`。

## Wayland 被控端 / 无人值守备注

CrossDesk 官方二进制已启用 Wayland：作为被控端时走 `xdg-desktop-portal`（ScreenCast + RemoteDesktop）和 PipeWire。Fedora 45 KDE（Plasma 6.8，只有 Wayland 会话）下：

- 需要 `pipewire-libs`、`xdg-desktop-portal` 与 `xdg-desktop-portal-kde`（通常系统已默认安装）。
- 正常连入时桌面会弹出 RemoteDesktop 授权框；需要无人值守时可用 KDE 预授权（Plasma ≥ 6.3）：

  ```bash
  flatpak permission-set kde-authorized remote-desktop crossdesk yes
  # 撤销：flatpak permission-unset kde-authorized remote-desktop crossdesk
  ```

- 预授权 / portal 持久授权按 `app_id` 匹配：用 Plasma 的 XDG 自启动（`~/.config/autostart/crossdesk.desktop`，小写文件名，生成 `app-crossdesk@autostart.service`，app_id 为 `crossdesk`）启动最稳妥；手动在终端启动时 app_id 为空，可能匹配不到 `crossdesk` 预授权。
- 开机无人值守还需要在登录管理器中配置自动登录（Fedora 45 KDE 的 Plasma Login Manager 在 `/etc/plasmalogin.conf.d/*.conf` 写 `[Autologin]`：`User=...`、`Session=plasma.desktop`）。锁屏后远程注入与解锁需实测。

## 手动触发与本地构建

- 在 GitHub **Actions → Build CrossDesk RPM → Run workflow**：可填 `upstream_tag`（如 `v1.7.13-4-20261221`），勾选 `force` 覆盖已发布产物。
- 本地构建（需要 Docker）：

```bash
# Fedora 主机开启了 SELinux 时，挂载需要 :z（或加 --security-opt label=disable）
docker run --rm -v "$PWD:/work:z" -w /work fedora:45 /bin/bash /work/scripts/ci-build.sh
# 指定上游版本：
docker run --rm -v "$PWD:/work:z" -w /work fedora:45 /bin/bash /work/scripts/ci-build.sh --tag v1.7.13-4-20261221
```

- 直接在 Fedora 上构建（需要 `rpm-build binutils xz curl python3`）：

```bash
sudo dnf install -y rpm-build binutils xz curl python3
./scripts/build-rpm.sh            # 最新上游版本；或 --tag <tag> / --meta meta.json
ls -l dist/                       # rpm、src.rpm、SHA256SUMS、build-info.txt
```

`scripts/resolve_upstream.py` 会访问 GitHub API；本地频繁调试时可设置 `GITHUB_TOKEN` 避免匿名限流：

```bash
GITHUB_TOKEN=$(gh auth token) ./scripts/build-rpm.sh
```

## 常见问题

| 现象 | 排查 |
| --- | --- |
| Workflow 创建 Release 报 403 / push 失败 | 仓库 Actions 权限被设为只读：Settings → Actions → General → Workflow permissions 改为 Read and write |
| 定时任务显示成功但没新包 | 上游最新 Release 还没有新的 Linux `.deb`，或该 tag 已打包（看 step summary 的 notice）；用 `workflow_dispatch` + `force` 可强制重打 |
| 找不到 `rpm-repo` 分支 / dnf 404 | 先成功跑一次 workflow；检查 repo 文件里的 `<OWNER>/<REPO>` 是否替换；确认仓库为公开 |
| 想固定旧版本 | 用 Releases 里的指定 tag 直接下载安装；或 `dnf downgrade` |
| 上游版本号规则变了导致 `Cannot derive RPM version` | 调整 `scripts/resolve_upstream.py` 的 `parse_rpm_identity()`；当前支持 `v1.7.13-4-20261221`、`v1.7.13-20261217`、`v1.7.12` 等格式；Release 统一按 `YYYYMMDD[.序号]` 生成以保证升序 |
| 上游 `.deb` 内容布局变化导致 rpmbuild 失败 | 查看 Actions 日志里的 rpmbuild tail；按新版 `.deb` 更新 `SPECS/crossdesk.spec.in` 的 `%prep`/`%install`/`%files` |

## 已知限制

- 只构建 `x86_64`（上游 `crossdesk-linux-amd64-*.deb`），未提供 ARM64 与虚拟桌面 Xfce 变体（`crossdesk-virtual-desktop-xfce`）。
- RPM 未签名，dnf 仓库 `gpgcheck=0`。
- 跟踪的是上游 **Release**（官方编译好的 `.deb`），不是任意 `main` 分支提交；上游未发版时不会自动从源码编译。
- `%dist` 按构建环境的 `fedora:45` 生成为 `.fc45`；在更新 Fedora 版本上强制安装可能遇到依赖名/版本差异，建议只用于 Fedora 45。
- 应用内更新已禁用，不保证上游“检查更新 → 下载 `.deb` → apt 安装”的链路在 Fedora 上可用。
- 1.7.13 新增的 `crossdesk-x11-login` X11 登录界面辅助工具只识别 `lightdm` / `gdm` / `sddm`；Fedora 45 KDE 使用 Plasma Login Manager（`plasmalogin`），该功能不会被触发（文件已随包安装）。RPM 不执行上游 Debian `postinst` 里的用户 autostart 迁移钩子。
