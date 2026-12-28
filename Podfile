platform :ios, '17.2'
use_frameworks! :linkage => :static
target 'RiderTracker' do
  pod 'MediaPipeTasksVision', '1.0.1'
  target 'RiderTrackerTests' do
    inherit! :search_paths
  end
end
# The detection library belongs in the app only. Linked into the tests as well, it registers everything twice and crashes.
post_integrate do |installer|
  Dir.glob('Pods/Target Support Files/*Tests*/*.xcconfig').each { |f| File.write(f, File.read(f).gsub(/^OTHER_LDFLAGS.*$/, 'OTHER_LDFLAGS = $(inherited)')) }
end
