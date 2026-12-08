#!/usr/bin/env bash
# 把 Maven Central 的 GCS 镜像 init 脚本装进 Gradle 的用户级 init.d(只影响这台机器上的 **CI** 运行)。
#
# 背景: GitHub 共享 runner 的出口 IP 会被 Maven Central 限流(429 Too Many Requests), Gradle 在
# 配置阶段就失败 ⇒ 先把内联在下面的 init 脚本写到 `$GRADLE_USER_HOME/init.d/`,
# 再跑构建。**不改** ui/android/settings.gradle.kts 的仓库顺序(纪律见 .pi/memory/notes-build.md)。
#
# 用法:
#   bash tools/ci-gradle-mirror.sh install     # 仅在 GITHUB_ACTIONS=true 时真的安装(本地 no-op)
#   bash tools/ci-gradle-mirror.sh install --force   # 本机也装(手工排查 429 时用)
#   bash tools/ci-gradle-mirror.sh status
#   bash tools/ci-gradle-mirror.sh uninstall
#
# 幂等: 重复 install 只是覆盖同一份文件, 可安全地放进每个比 Android 目标的 job。
set -euo pipefail
cd "$(dirname "$0")/.."

# init 脚本正文内联在本文件里(原 tools/ci-maven-gcs-mirror.gradle, 2026-12-08 合并):
# 它只被本脚本渲染, 没有第二个消费者。heredoc 用单引号定界 ⇒ 不展开 $/反引号。
write_init_script() {
  cat > "$1" <<'MIRROR_GRADLE_EOF'
// Gradle init 脚本: 给 **CI 侧**的 Maven Central 加一条官方 GCS 镜像(只加仓库, 不改 ui/android/settings.gradle.kts)。
//
// 为什么需要(2026-11-22, 本项目第 4 次): GitHub 共享 runner 的出口 IP 会被 Maven Central 限流,
// 报 `Could not GET .../kotlin-gradle-plugins-bom-*.pom → 429 Too Many Requests`, Gradle 在**配置阶段**
// 直接失败(测试压根没跑)。同一次 run 里 Rust/Flutter/APK/Linux 全绿 ⇒ 与提交内容无关。
//
// 纪律(见 .pi/memory/notes-build.md):
//  - **只加仓库**, 不删/不重排 `settings.gradle.kts` 里已有的 google()/mavenCentral()/gradlePluginPortal()。
//  - **只在 CI 生效**: 由 tools/ci-gradle-mirror.sh 装进 `$GRADLE_USER_HOME/init.d/`(仅 GITHUB_ACTIONS=true),
//    本机开发继续走各自国内镜像, 不受影响。
//  - 覆盖**所有** build(含 Flutter 的 `includeBuild(flutter_tools/gradle)`)—— 实测 429 就发生在那个
//    included build 的插件解析上, 只改根 build 不够。
//
// 两个踩过的坑(都别再踩):
//  ① init 里 `allprojects { repositories { ... } }` 会撞 Flutter 的 `RepositoriesMode.FAIL_ON_PROJECT_REPOS`,
//     报 “repository 'ciMavenCentralGcsMirror' was added by settings file” ⇒ 只能在 settings 层加。
//  ② 一旦往 `pluginManagement.repositories` 里加任何一条, Gradle 就**不再用默认的 gradlePluginPortal()**
//     (实测 flutter_tools/gradle 的 settings 不声明插件仓库, 加完只剩镜像 ⇒ 插件解析全挂)
//     ⇒ 必须把 gradlePluginPortal() 显式补回来。

def gcsMirror = 'https://maven-central.storage-download.googleapis.com/maven2/'
// Google Maven(maven.google.com)的镜像: GitHub 共享 runner 偶发拿不到 AGP 插件 marker
// (2026-11-26 v0.41.6/v0.41.7 的 Release 各挂一次: `com.android.application:9.1.0` 明明
// 在 Google Maven 上返回 200, runner 上却报 could not resolve, 而同一时刻 CI 的 android
// job 因缓存命中反而成功)。只**额外加一条**仓库, 不改 settings.gradle.kts 的仓库与顺序。
def googleMirror = 'https://maven.aliyun.com/repository/google'

// 必须用 beforeSettings 而不是 settingsEvaluated(2026-11-24 v0.38.7 Release 实锤):
// settings.gradle.kts 自己的 `plugins {}` 块(kotlin.android 2.4.0 等)在 settings 求值
// **期间**解析, settingsEvaluated 在那之后才回调 ⇒ 镜像永远进不了 settings 级
// 插件解析链, 失败日志的 "Searched in: Google/MavenRepo/Gradle Central Plugin
// Repository" 里没有镜像就是证据。beforeSettings 在求值前注入, 两条链都覆盖。
beforeSettings { settings ->
    // ---- 插件解析链(429 就发生在这条链上) ----
    def pluginRepos = settings.pluginManagement.repositories
    def hadPluginRepos = !pluginRepos.isEmpty()
    pluginRepos.maven {
        name = 'ciMavenCentralGcsMirror'
        url = gcsMirror
    }
    pluginRepos.maven {
        name = 'ciGoogleAliyunMirror'
        url = googleMirror
    }
    if (!hadPluginRepos) {
        // 原本靠默认值(plugin portal) ⇒ 补回来, 顺序: 镜像 -> portal
        pluginRepos.gradlePluginPortal()
    }

    // ---- 依赖解析链 ----
    def depRepos = settings.dependencyResolutionManagement.repositories
    def hadDepRepos = !depRepos.isEmpty()
    depRepos.maven {
        name = 'ciMavenCentralGcsMirror'
        url = gcsMirror
    }
    depRepos.maven {
        name = 'ciGoogleAliyunMirror'
        url = googleMirror
    }
    if (!hadDepRepos) {
        // 原本没有 settings 级依赖仓库(靠 project 仓库) ⇒ 这里绝不能只剩镜像,
        // 否则 FAIL_ON_PROJECT_REPOS 的 build 会解析不了任何依赖
        depRepos.mavenCentral()
        depRepos.google()
    }

    // ---- 项目级 buildscript 解析链(2026-12-03 v0.47.1 CI 429 的第 5 次) ----
    // `ui/rust_builder/android/build.gradle` 自己写了一份
    //   buildscript { repositories { google(); mavenCentral() } }
    // 这段 classpath 解析走的是 **project.buildscript.repositories**, 上面 settings 级的
    // 两条镜像对它完全不生效 ⇒ 配错时日志正是
    //   `buildscript of project ':rust_lib_minincm' > ... → repo.maven.apache.org 429`。
    // 用 beforeProject 在项目脚本求值**之前**注入, 镜像于是排在该脚本自己的
    // google()/mavenCentral() 之前(命中不了就走下一个, 顺序纪律同文件头: 只追加不删不重排)。
    settings.gradle.beforeProject { project ->
        project.buildscript.repositories.maven {
            name = 'ciMavenCentralGcsMirror'
            url = gcsMirror
        }
        project.buildscript.repositories.maven {
            name = 'ciGoogleAliyunMirror'
            url = googleMirror
        }
    }
}
MIRROR_GRADLE_EOF
}
GRADLE_HOME_DIR="${GRADLE_USER_HOME:-$HOME/.gradle}"
INIT_DIR="$GRADLE_HOME_DIR/init.d"
DEST="$INIT_DIR/zz-ci-maven-gcs-mirror.gradle"

cmd="${1:-install}"
force=0
[ "${2:-}" = "--force" ] && force=1

case "$cmd" in
  install)
    if [ "${GITHUB_ACTIONS:-}" != "true" ] && [ "$force" -eq 0 ]; then
      echo "ci-gradle-mirror: 非 CI 环境(GITHUB_ACTIONS!=true), 跳过安装(本机继续走自己的镜像)"
      exit 0
    fi
    mkdir -p "$INIT_DIR"
    # zz- 前缀: init.d 按文件名排序加载, 放最后便于在日志里辨认
    write_init_script "$DEST"
    echo "ci-gradle-mirror: 已安装 -> $DEST"
    # 429 是瞬时限流, 让 Gradle 自己多试两次(仍不改仓库顺序)
    PROPS="$GRADLE_HOME_DIR/gradle.properties"
    if ! grep -q 'org.gradle.internal.repository.max.retries' "$PROPS" 2>/dev/null; then
      printf 'systemProp.org.gradle.internal.repository.max.retries=3\n' >> "$PROPS"
      echo "ci-gradle-mirror: 已在 $PROPS 加 max.retries=3"
    fi
    ;;
  uninstall)
    rm -f "$DEST"
    echo "ci-gradle-mirror: 已移除 $DEST"
    ;;
  status)
    if [ -f "$DEST" ]; then echo "installed: $DEST"; else echo "not installed"; fi
    grep -n 'max.retries' "$GRADLE_HOME_DIR/gradle.properties" 2>/dev/null || echo "max.retries: 未设置"
    ;;
  *)
    echo "用法: bash tools/ci-gradle-mirror.sh {install [--force]|uninstall|status}" >&2
    exit 2
    ;;
esac
