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
  s.source_files = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'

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
  # A Rust staticlib does not propagate CPAL's framework dependencies. Link
  # them wherever we force-load it, including AVFAudio for AVAudioSession.
  audio_frameworks = '-framework AudioToolbox -framework CoreAudio -framework AVFAudio'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    # Flutter.framework does not contain a i386 slice.
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    # Keep this on the pod target for the pod's own build settings. The same
    # archive is also linked into Runner below because ExternalLibrary.process
    # resolves FRB symbols from the final app image.
    'OTHER_LDFLAGS' => '$(inherited) -force_load "${BUILT_PRODUCTS_DIR}/libncm_ffi.a" ' + audio_frameworks,
  }
  # CocoaPods does not propagate pod_target_xcconfig linker flags to the app
  # target. Without this user-target flag, the static archive can be built but
  # its FRB entry points are dead-stripped from Runner before Dart looks them up.
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -force_load "${PODS_CONFIGURATION_BUILD_DIR}/rust_lib_minincm/libncm_ffi.a" ' + audio_frameworks,
  }
end
