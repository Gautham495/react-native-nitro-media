require "json"

package = JSON.parse(File.read(File.join(__dir__, "package.json")))

Pod::Spec.new do |s|
  s.name         = "NitroMedia"
  s.version      = package["version"]
  s.summary      = package["description"]
  s.homepage     = package["homepage"]
  s.license      = package["license"]
  s.authors      = package["author"]

  # The Swift sources use async AVFoundation loading (iOS 15) and
  # AVAssetExportSession.export(to:as:), which needs Xcode 16 or newer.
  s.platforms    = { :ios => "15.1" }
  s.source       = { :git => "https://github.com/nitroaudio/react-native-nitro-media.git", :tag => "#{s.version}" }

  s.source_files = [
    # Implementation (Swift)
    "ios/**/*.{swift}",
    # Autolinking/Registration (Objective-C++)
    "ios/**/*.{m,mm}",
    # Shared C++ (none yet). cpp/lame is C, Android-only, and opt-in.
    "cpp/**/*.{hpp,cpp}",
  ]

  xcconfig = {
    # Swift 5 language mode: AVFoundation types are not Sendable and Nitro's
    # generated Swift is not Swift 6 strict-concurrency clean yet.
    "SWIFT_VERSION" => "5.0"
  }

  # MP3 encoding is OFF by default. It needs LAME, which is LGPL, so nothing
  # of it is downloaded, compiled or linked unless the app asks for it:
  #
  #   # Podfile, above the target block
  #   $NitroMediaEnableMp3 = true
  #
  # (or run `NITRO_MEDIA_MP3=1 pod install`). See README "MP3 is opt-in".
  if $NitroMediaEnableMp3 == true || ENV["NITRO_MEDIA_MP3"] == "1"
    Pod::UI.puts "[NitroMedia] MP3 encoding enabled: linking LAME (LGPL)."
    # Prebuilt dynamic LAME.xcframework with a `LAME` module Swift can import.
    s.dependency "LAME-xcframework", "~> 3.100"
    xcconfig["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "$(inherited) NITRO_MEDIA_MP3"
  end

  s.pod_target_xcconfig = xcconfig

  load 'nitrogen/generated/ios/NitroMedia+autolinking.rb'
  add_nitrogen_files(s)

  s.dependency 'React-jsi'
  s.dependency 'React-callinvoker'
  install_modules_dependencies(s)
end
