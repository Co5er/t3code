# Inspect every binary that ships, including Hermes. A matching Info.plist
# alone is not proof that the dynamic loader can open the package on iOS 14.
require "open3"
require "CFPropertyList"

def load_info(directory)
  list = CFPropertyList::List.new(file: File.join(directory, "Info.plist"))
  CFPropertyList.native_types(list.value)
end

app, expected = ARGV
abort "Missing application bundle" unless app&.end_with?(".app") && File.directory?(app)
info = load_info(app)
abort "Unexpected bundle identifier" unless info.fetch("CFBundleIdentifier") == expected
target = Gem::Version.new("14.0")
abort "Unexpected iOS target" unless Gem::Version.new(info.fetch("MinimumOSVersion")) == target
abort "Missing embedded JS" unless File.size?(File.join(app, "main.jsbundle"))
main = File.join(app, info.fetch("CFBundleExecutable"))
binaries = [main] + Dir.glob("#{app}/**/*.dylib")
Dir.glob("#{app}/**/*.{framework,appex}").each do |dir|
  plist = load_info(dir)
  if plist["MinimumOSVersion"] && Gem::Version.new(plist["MinimumOSVersion"]) > target
    abort "#{dir} declares iOS #{plist['MinimumOSVersion']}"
  end
  binaries << File.join(dir, plist.fetch("CFBundleExecutable"))
end
binaries.each do |binary|
  output, status = Open3.capture2("xcrun", "otool", "-arch", "arm64", "-l", binary)
  abort "Cannot inspect #{binary}" unless status.success?
  modern = output[/cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (?:2|IOS)\s+minos ([\d.]+)/i, 1]
  minimum = modern || output[/cmd LC_VERSION_MIN_IPHONEOS\s+cmdsize \d+\s+version ([\d.]+)/, 1]
  abort "Missing iOS arm64 load command: #{binary}" unless minimum
  puts "#{File.basename(binary)} requires iOS #{minimum}"
  abort "Too new for iOS 14: #{binary}" if Gem::Version.new(minimum) > target
end
