# ThunderZU Alpine CI 配置

将本压缩包的内容合并到已有 Git 仓库根目录（包含隐藏目录 `.github`）。保留已有 `custom/uhd-mpm/APKBUILD`、补丁及源码；本包不包含或替换它们。已有 `.gitignore` 时请合并规则。

## GitHub Secrets

在 Settings → Secrets and variables → Actions 添加 Repository secrets：

- `APK_PRIVATE_KEY`：完整 RSA PEM 私钥。
- `APK_PUBLIC_KEY`：同一密钥对的完整 PEM 公钥（签名文件名固定为 `thunderzu.rsa.pub`）。

也可在仓库根目录使用 `gh secret set APK_PRIVATE_KEY < thunderzu.rsa` 和 `gh secret set APK_PUBLIC_KEY < thunderzu.rsa.pub`。本压缩包不包含密钥。

## 构建

1. 提交这些文件至 main。`Build Alpine APK` 在 custom/** 或自身 workflow 修改时自动触发，也可手动运行。APKBUILD 的校验值必须已更新。成功后发布 APK、APKINDEX 和公钥到 `build-<run_id>-<attempt>` Release。
2. 修改 `rootfs/packages.txt` 增删系统软件包，不会触发 APK 编译。不要重复列出 uhd-mpm；脚本会安装下载的 APK，并自动解析其依赖。
3. Actions → Build Alpine RootFS → Run workflow。`apk_tag` 留空选择最新 APK Release，或者指定历史 build-* 标签（必须使用当前 Secret 公钥对应的私钥签名）。RootFS Workflow 不发布 Release，只上传 CPIO 和 SHA256SUMS 两个原始 Artifact（archive: false）。
4. 可创建 `rootfs/overlay/` 覆盖目标系统配置，注意不要误覆盖签名公钥和必要的启动配置。

默认 Alpine 3.23 aarch64、BusyBox init + OpenRC、eudev、ttyPS0 115200、eth0 192.168.10.2/24、主机名 ThunderZU。不包含内核和 DTB，不设置 root 密码，不启用 MPM 自启动。若需要登录请按部署策略设置目标系统凭据；不要把明文密码提交到仓库。

## 本地 Docker 构建

准备 `packages/uhd-mpm-*.apk`（恰好一个），并执行：

```sh
export APK_PUBLIC_KEY="$(cat thunderzu.rsa.pub)"
sudo --preserve-env=APK_PUBLIC_KEY docker run --rm \
  --platform linux/arm64 --privileged --env APK_PUBLIC_KEY \
  -v "$PWD:/work" -w /work alpine:3.23 \
  /bin/sh -ec 'apk add --no-cache bash coreutils findutils cpio gzip openssl alpine-keys ca-certificates; bash rootfs/build-rootfs.sh'
unset APK_PUBLIC_KEY
```

x86_64 宿主机需要 ARM64 binfmt/QEMU。输出在 `output/`；每次构建会清空 `build/rootfs/`。

## 验证范围与注意事项

仅检查 YAML 解析和 shell 语法，不代表 CI、APK 安装、OpenRC 服务名称或上板启动已验证。APK Workflow 仍采用固定 commit 的第三方 Alpine ARM64 兼容 Action；生产签名密钥应在安全审查后使用。RootFS 使用特权 Docker，建议仅在可信的一次性 Runner 内构建。公开的公钥虽保存在 Secret，但会包含在 APK Release 与 initrd 内；它不需要保密。
