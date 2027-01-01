#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint rust_lib_minincm.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'rust_lib_minincm'
  s.version          = '0.0.1'
  s.summary          = 'A new Flutter FFI plugin project.'
  s.description      = <<-DESC
A new Flutter FFI plugin project.
                       DESC
  s.homepage         = 'http://example.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Your Company' => 'email@example.com' }

  # This will ensure the source files in Classes/ are included in the native
  # builds of apps using this FFI plugin. Podspec does not support relative
  # paths, so Classes contains a forwarder C file that relatively imports
  # `../src/*` so that the C sources can be shared among all target platforms.
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'FlutterMacOS'

  s.platform = :osx, '12.0'
  s.swift_version = '5.0'

  s.script_phase = {
    :name => 'Build Rust library',
    :script => 'bash "$PODS_TARGET_SRCROOT/../cargokit/build_pod.sh" ../../../core/crates/ncm-ffi',
    :execution_position => :before_compile,
    :input_files => ['${BUILT_PRODUCTS_DIR}/cargokit_phony'],
    # Let XCode know that the static library referenced in -force_load below is
    # created by this build step.
    :output_files => ["${BUILT_PRODUCTS_DIR}/libncm_ffi.a"],
  }
  # Both targets force-load CPAL, including its unused loopback code. Weak-link
  # CoreAudio so process taps (macOS 14.2+) aren't required at launch on 12.0.
  audio_frameworks = '-framework AudioToolbox -weak_framework CoreAudio'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    # Keep the pod target's own link settings aligned with the archive emitted
    # by Cargokit. The app target also needs the user-target flag below.
    'OTHER_LDFLAGS' => '$(inherited) -force_load "${BUILT_PRODUCTS_DIR}/libncm_ffi.a" ' + audio_frameworks,
  }
  # CocoaPods does not propagate pod_target_xcconfig linker flags to the app
  # target. ExternalLibrary.process resolves FRB symbols from Runner, so make
  # Runner force-load the exact archive produced for this pod configuration.
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -force_load "${PODS_CONFIGURATION_BUILD_DIR}/rust_lib_minincm/libncm_ffi.a" ' + audio_frameworks,
  }
end
