#!/usr/bin/env ruby
# Exercise the actual pod script phase on Linux or macOS without Flutter or a
# signing identity. Only the final Cargokit invocation is replaced by a probe.
require 'fileutils'
require 'open3'
require 'shellwords'
require 'tmpdir'

# Capture the settings handed to CocoaPods. This is not a replacement for a
# Runner link test: no Xcode build settings are inferred here.
module Pod
  class Spec
    attr_accessor :name, :version, :summary, :description, :homepage, :license,
                  :author, :source, :source_files, :swift_version, :platform,
                  :script_phase, :pod_target_xcconfig, :user_target_xcconfig
    def self.new
      @current = super
      yield @current
    end
    def self.current
      @current
    end
    def dependency(*)
    end
  end
end

ROOT = File.expand_path('..', __dir__)

# Dynamic lookups in flutter_rust_bridge 2.13.0 multi_package.dart. Check
# Runner's release settings separately from the Pod archive contract.
FRB_ENTRY_SYMBOLS = %w[
  frb_create_shutdown_callback
  frb_dart_fn_deliver_output
  frb_dart_opaque_dart2rust_encode
  frb_dart_opaque_drop_thread_box_persistent_handle
  frb_dart_opaque_rust2dart_decode
  frb_free_wire_sync_rust2dart_dco
  frb_free_wire_sync_rust2dart_sse
  frb_get_rust_content_hash
  frb_init_frb_dart_api_dl
  frb_pde_ffi_dispatcher_primary
  frb_pde_ffi_dispatcher_sync
  frb_rust_vec_u8_free
  frb_rust_vec_u8_new
  frb_rust_vec_u8_resize
  store_dart_post_cobject
].freeze

release = File.read(File.join(ROOT, 'ui/ios/Flutter/Release.xcconfig'))
settings = release.scan(/^([A-Z_]+)\s*=\s*(.*)$/).to_h
flags = settings.fetch('OTHER_LDFLAGS').gsub(/\$\((FRB_[A-Z_]+)\)/) { settings.fetch($1) }
expected = ['$(inherited)'] + FRB_ENTRY_SYMBOLS.map { |sym| "-Wl,-u,_#{sym}" }
abort 'ios: Release must inherit Pod flags and root all FRB lookups' unless Shellwords.split(flags).sort == expected.sort

# Swift 通过头文件直接链接；未接线前 Release 可能裁掉未引用的函数。
# 在每个 SDK 的静态库上核对 ABI，而不是要求宿主永远保留未用符号。
AUDIO_ENTRY_SYMBOLS = %w[
  minincm_apple_audio_register_ios_session_activator
  minincm_apple_audio_output_generation
  minincm_apple_audio_post_output_event
].freeze

if ARGV.length == 1 && %w[--check-runner-symbols --check-host-symbols --check-archive-symbols].include?(ARGV.first)
  # 普通构建（包括 Debug）都不能导出 RunnerTests 的专用入口。
  required = ARGV.first == '--check-runner-symbols' ? FRB_ENTRY_SYMBOLS : %w[frb_get_rust_content_hash]
  required += AUDIO_ENTRY_SYMBOLS if ARGV.first == '--check-archive-symbols'
  missing = required.map { |sym| "_#{sym}" }
  test_export = false
  # Read llvm-nm to EOF, even after finding every symbol (pipefail).
  STDIN.each_line do |line|
    symbol = line.split.last
    test_export = true if symbol == '_minincm_apple_keychain_self_test'
    missing.delete(symbol)
  end
  abort 'Apple: unexpected RunnerTests export' if test_export
  abort "Apple: missing Runner exports: #{missing.join(', ')}" unless missing.empty?
  puts "PASS Apple: #{required.size} required exports (#{ARGV.first}), no RunnerTests export"
  exit
end

PLUGIN = 'rust_lib_minincm'
MANIFEST = File.join(ROOT, 'core/crates/ncm-ffi')
CRATE = File.read(File.join(MANIFEST, 'Cargo.toml'))[/^name\s*=\s*"([^"]+)"/, 1] or abort 'missing crate name'
ARCHIVE = "${BUILT_PRODUCTS_DIR}/lib#{CRATE}.a"

# A staticlib carries no Cargo link flags. Check both consumers independently:
# a successful Pod link does not supply the frameworks to Runner.
def check_link_flags(sdk, target, flags, archive)
  context = "#{sdk}: #{target}"
  args = Shellwords.split(flags)
  abort "#{context} must inherit linker flags" unless args.include?('$(inherited)')
  pairs = args.each_cons(2).to_a
  abort "#{context} wrong linker archive" unless pairs.include?(['-force_load', archive])

  required = [['-framework', 'AudioToolbox']]
  if sdk == 'macosx'
    # CPAL references 14.2+ process taps even though we only play audio.
    abort "#{context} must not strong-link CoreAudio" if pairs.include?(['-framework', 'CoreAudio'])
    required << ['-weak_framework', 'CoreAudio']
  else
    required << ['-framework', 'CoreAudio'] << ['-framework', 'AVFAudio']
  end
  required.each do |pair|
    abort "#{context} missing #{pair.join(' ')}" unless pairs.include?(pair)
  end
end

Dir.mktmpdir do |tmp|
  repo = File.join(File.realpath(tmp), 'project with spaces')
  builder = File.join(repo, 'ui/rust_builder')
  kit = File.join(builder, 'cargokit')
  FileUtils.mkdir_p([kit, File.join(repo, 'core/crates')])
  File.symlink(MANIFEST, File.join(repo, 'core/crates/ncm-ffi'))
  FileUtils.cp(File.join(ROOT, 'ui/rust_builder/cargokit/build_pod.sh'), kit)
  File.write(File.join(kit, 'run_build_tool.sh'), <<~'SH')
    set -eu
    test "$1" = build-pod
    test "$(cd -P "$CARGOKIT_MANIFEST_DIR" && pwd -P)" = "$EXPECTED_MANIFEST"
    test "$CARGOKIT_DARWIN_PLATFORM_NAME" = "$PLATFORM_NAME"
    test "$CARGOKIT_DARWIN_ARCHS" = arm64
    if [ "$PLATFORM_NAME" != macosx ]; then
      test -n "$BINDGEN_EXTRA_CLANG_ARGS"
      printf '%s' "$BINDGEN_EXTRA_CLANG_ARGS" > "$CARGOKIT_OUTPUT_DIR/clang-args"
    fi
    touch "$CARGOKIT_OUTPUT_DIR/$EXPECTED_ARCHIVE"
  SH
  FileUtils.chmod(0o755, File.join(kit, 'run_build_tool.sh'))

  [['ios', :ios, '15.0', 'iphoneos'], ['ios', :ios, '15.0', 'iphonesimulator'],
   ['macos', :osx, '12.0', 'macosx']].each do |host, platform, minimum, sdk|
    load File.join(ROOT, 'ui/rust_builder', host, "#{PLUGIN}.podspec")
    spec = Pod::Spec.current
    abort "#{host}: pod name or deployment target drift" unless spec.name == PLUGIN && spec.platform == [platform, minimum]
    phase = spec.script_phase
    abort "#{host}: wrong declared archive" unless phase[:output_files].include?(ARCHIVE)
    flags = spec.pod_target_xcconfig.fetch('OTHER_LDFLAGS').gsub('${BUILT_PRODUCTS_DIR}', 'Build Products')
    check_link_flags(sdk, 'pod', flags, "Build Products/#{File.basename(ARCHIVE)}")
    user_flags = spec.user_target_xcconfig.fetch('OTHER_LDFLAGS').
      gsub('${PODS_CONFIGURATION_BUILD_DIR}', 'Build Products')
    check_link_flags(sdk, 'Runner', user_flags, "Build Products/#{PLUGIN}/#{File.basename(ARCHIVE)}")

    pods = File.join(repo, sdk, 'Pods')
    configuration_products = File.join(repo, sdk, 'Build Products')
    products = File.join(configuration_products, PLUGIN)
    link = File.join(repo, sdk, '.symlinks/plugins', PLUGIN)
    sdkroot = File.join(repo, "#{sdk}.sdk")
    FileUtils.mkdir_p([pods, products, sdkroot, File.dirname(link), File.join(builder, host)])
    File.symlink(builder, link)
    env = {
      'PATH' => ENV.fetch('PATH'), 'PLATFORM_NAME' => sdk, 'ARCHS' => 'arm64',
      'SDKROOT' => sdkroot, 'CONFIGURATION' => 'Debug',
      'PODS_TARGET_SRCROOT' => File.join(link, host), 'PODS_ROOT' => pods, 'SRCROOT' => pods,
      'PODS_CONFIGURATION_BUILD_DIR' => configuration_products,
      'TARGET_TEMP_DIR' => tmp, 'OBJROOT' => tmp, 'BUILT_PRODUCTS_DIR' => products,
      'EXECUTABLE_PATH' => PLUGIN, 'EXPECTED_MANIFEST' => File.realpath(MANIFEST),
      'EXPECTED_ARCHIVE' => File.basename(ARCHIVE), 'LOG_MARKER' => 'do-not-dump-the-build-environment'
    }
    output, status = Open3.capture2e(env, '/bin/sh', '-ec', phase.fetch(:script), chdir: pods, unsetenv_others: true)
    abort "#{sdk}: unexpected environment dump" if output.include?(env['LOG_MARKER'])
    abort "#{sdk}: script phase failed: #{output}" unless status.success?
    abort "#{sdk}: archive not produced at declared path" unless File.file?(File.join(products, File.basename(ARCHIVE)))
    if platform == :ios
      args = Shellwords.split(File.read(File.join(products, 'clang-args')))
      abort "#{sdk}: wrong bindgen sysroot" unless args == ['-isysroot', sdkroot]
    end
    puts "PASS #{sdk}: pod script → #{File.basename(ARCHIVE)} (stubbed compiler)"
  end
end
