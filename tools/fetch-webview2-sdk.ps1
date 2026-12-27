# 拉取 Windows 内嵌 WebView2 所需的官方 SDK(NuGet 包)并解压.
#
# 用法(本地 Windows):
#   pwsh -File tools/fetch-webview2-sdk.ps1 -Destination C:\webview2-sdk
#   $env:WEBVIEW2_SDK_DIR = 'C:\webview2-sdk'
#   cd ui; flutter build windows --release
#
# CI(windows-latest)由 .github/workflows/windows.yml 与 release.yml 调用:
# 设置 WEBVIEW2_SDK_DIR 后, ui/windows/runner/CMakeLists.txt 会编入 WebView2 实现并
# 静态链接 WebView2LoaderStatic.lib; 没设置时仍能构建, 只是 desktop WebView 降级
# (登录只走扫码/导入 Cookie, UI 明示).
param(
  [string]$Version = '1.0.2903.40',
  [string]$Destination = ''
)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrEmpty($Destination)) {
  $Destination = Join-Path $env:RUNNER_TEMP 'webview2-sdk'
}
$header = Join-Path $Destination 'build/native/include/WebView2.h'
if (-not (Test-Path $header)) {
  $zip = Join-Path ([System.IO.Path]::GetTempPath()) 'webview2-sdk.zip'
  Invoke-WebRequest -UseBasicParsing `
    -Uri "https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/$Version" `
    -OutFile $zip
  Expand-Archive -Path $zip -DestinationPath $Destination -Force
}
if ($env:GITHUB_ENV) {
  "WEBVIEW2_SDK_DIR=$Destination" | Out-File -FilePath $env:GITHUB_ENV -Append -Encoding utf8
} else {
  Write-Host "WebView2 SDK 已就绪: $Destination (设置 `$env:WEBVIEW2_SDK_DIR 后重新构建)"
}
Write-Host "WebView2 SDK: $Destination"
