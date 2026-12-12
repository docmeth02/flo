# Fails when a Swift file is not compiled by every target its folder implies,
# or when a target lists a source that is not on disk. The xcodeproj gem
# cannot write file-system-synchronized groups, so each file is entered by
# hand or by add-ios-sources.rb, and a missed entry otherwise shows only as a
# test that never runs or a build that fails in one scheme.
#
#   ruby scripts/check-project.rb   (from the repo root)
require 'xcodeproj'
require_relative 'folders'

project = Xcodeproj::Project.open('Ownwave.xcodeproj')
sources = project.targets.to_h do |target|
  paths = target.source_build_phase.files.map { |f| f.file_ref&.real_path }.compact
  [target.name, paths.map { |path| path.relative_path_from(project.project_dir).to_s }]
end

problems = []
FOLDERS.each do |folder, names|
  absent = names - sources.keys
  problems.concat(absent.map { |name| "no target #{name}, which compiles #{folder}/" })
  Dir.glob("#{folder}/**/*.swift").sort.each do |path|
    missing = (names - absent).reject { |name| sources[name].include?(path) }
    problems << "#{path} is not in #{missing.join(', ')}" unless missing.empty?
  end
end
sources.each do |name, paths|
  paths.reject { |path| File.exist?(path) }.each do |path|
    problems << "#{name} lists #{path}, which is not on disk"
  end
end

unless problems.empty?
  warn problems.map { |problem| "check-project: #{problem}" }
  exit 1
end
puts "check-project: #{sources.values.flatten.uniq.size} sources are in their targets"
