require 'json'

package = JSON.parse(File.read(File.join(__dir__, 'package.json')))

Pod::Spec.new do |s|
  s.name = 'T3TailscaleNative'
  s.version = package['version']
  s.summary = 'Embedded official Tailscale (tsnet) transport for T3 Code mobile.'
  s.description = 'Runs official tailscale.com/tsnet in-process with a local loopback reverse bridge for *.ts.net and 100.64.0.0/10 traffic on iOS 14+.'
  s.homepage = 'https://t3tools.com'
  s.license = { :type => 'BSD-3-Clause' }
  s.author = { 'T3 Tools' => 'hello@t3tools.com' }
  s.platforms = { :ios => '14.0' }
  s.source = { :path => '.' }
  s.static_framework = true
  s.source_files = 'ios/**/*.{h,m,c,swift}'
  s.public_header_files = 'ios/T3TailscaleBridge.h'
  s.vendored_frameworks = 'Vendor/libt3tsnet/T3Tsnet.xcframework'
  s.frameworks = 'CoreFoundation', 'Network', 'Security', 'SystemConfiguration'
  s.libraries = 'resolv'
  s.swift_version = '5.9'
  s.dependency 'ExpoModulesCore'
  s.dependency 'React-Core'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'x86_64',
  }
  s.user_target_xcconfig = {
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'x86_64',
  }
end
