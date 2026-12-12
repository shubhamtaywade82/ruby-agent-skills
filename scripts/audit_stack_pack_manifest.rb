# frozen_string_literal: true

require "optparse"
require "yaml"

# Audits the SDLC Stack Pack manifest (stack-pack/manifest.yml, Surface B of
# RFC 0001): pure declarative data with closed key sets -- an unknown key is an
# error, not silently ignored -- and every referenced path must resolve inside
# this repository. The schema is documented in docs/STACK_PACK_SCHEMA.md. The
# kit executes only its own adapter; nothing in the manifest ships executable
# content to the kit. Invoked via `ruby` from bin/validate (no shebang: the
# file is data-checked Ruby, and the contents API commits it mode 100644).

default_root = File.expand_path("..", __dir__)
options = { root: default_root }

OptionParser.new do |opts|
  opts.banner = "usage: ruby scripts/audit_stack_pack_manifest.rb [--root PATH]"
  opts.on("--root PATH", "Repository root to audit") do |value|
    options[:root] = File.expand_path(value)
  end
end.parse!

root = options[:root]
manifest_path = File.join(root, "stack-pack", "manifest.yml")

abort "missing stack-pack manifest: #{manifest_path}" unless File.file?(manifest_path)

manifest = YAML.safe_load(
  File.read(manifest_path, encoding: "UTF-8"),
  permitted_classes: [],
  aliases: false
)

unless manifest.is_a?(Hash)
  abort "stack-pack manifest must parse to a mapping, got #{manifest.class}"
end

errors = []

allowed_top_level = %w[api_version kind id display language runtimes detection]
allowed_top_level += %w[profile commands rules skills]
allowed_top_level += %w[verification compatibility distribution]
unknown_top_level = manifest.keys - allowed_top_level
missing_top_level = allowed_top_level - manifest.keys
if unknown_top_level.any?
  errors << "stack-pack manifest declares unknown top-level keys: #{unknown_top_level.join(', ')}"
end
if missing_top_level.any?
  errors << "stack-pack manifest is missing top-level keys: #{missing_top_level.join(', ')}"
end

api_version = manifest.fetch("api_version")
errors << "api_version must be the integer 1, got #{api_version.inspect}" if api_version != 1

kind = manifest.fetch("kind")
errors << "kind must be technology-pack, got #{kind.inspect}" if kind != "technology-pack"

id = manifest.fetch("id").to_s
unless id.match?(/\A[a-z][a-z0-9-]*\z/)
  errors << "id must be a lowercase slug, decoupled from the repository name, got #{id.inspect}"
end

display = manifest.fetch("display").to_s
errors << "display must be a non-empty string" if display.empty?

language = manifest.fetch("language")
errors << "language must be ruby, got #{language.inspect}" if language != "ruby"

runtimes = manifest.fetch("runtimes")
allowed_runtimes = %w[ruby rails]
unknown_runtimes = runtimes.keys - allowed_runtimes
missing_runtimes = allowed_runtimes - runtimes.keys
errors << "runtimes declares unknown keys: #{unknown_runtimes.join(', ')}" if unknown_runtimes.any?
errors << "runtimes is missing keys: #{missing_runtimes.join(', ')}" if missing_runtimes.any?
runtimes.each do |runtime, constraint|
  unless constraint.to_s.match?(/\A>=\s*\d+\.\d+(\.\d+)*\z/)
    errors << "runtimes #{runtime} constraint must look like '>= X.Y', got #{constraint.inspect}"
  end
end

detection = manifest.fetch("detection")
unknown_detection = detection.keys - %w[markers]
if unknown_detection.any?
  errors << "detection declares unknown keys: #{unknown_detection.join(', ')}"
end
markers = Array(detection.fetch("markers"))
errors << "detection.markers must list at least one repository marker" if markers.empty?
markers.each do |marker|
  unknown_marker_keys = marker.keys - %w[path contains]
  if unknown_marker_keys.any?
    errors << "detection marker declares unknown keys: #{unknown_marker_keys.join(', ')}"
  end
  path = marker.fetch("path").to_s
  if path.empty? || path.start_with?("/") || path.split("/").include?("..")
    errors << "detection marker path must be relative and in-tree: #{path.inspect}"
  end
  if marker.key?("contains") && marker.fetch("contains").to_s.empty?
    errors << "detection marker contains must be a non-empty string"
  end
end

profile = manifest.fetch("profile")
unknown_profile = profile.keys - %w[conventions defaults]
errors << "profile declares unknown keys: #{unknown_profile.join(', ')}" if unknown_profile.any?
conventions = Array(profile.fetch("conventions"))
if conventions.empty? || conventions.any? { |entry| entry.to_s.strip.empty? }
  errors << "profile.conventions must list at least one non-empty convention"
end
defaults = profile.fetch("defaults")
unknown_defaults = defaults.keys - %w[test_command system_test_command]
if unknown_defaults.any?
  errors << "profile.defaults declares unknown keys: #{unknown_defaults.join(', ')}"
end
%w[test_command system_test_command].each do |key|
  if defaults.fetch(key).to_s.empty?
    errors << "profile.defaults #{key} must be a non-empty command string"
  end
end

commands = manifest.fetch("commands")
errors << "commands must register at least one command" if commands.empty?
command_ids = commands.map { |entry| entry.fetch("id") }
duplicated_command_ids = command_ids.tally.select { |_id, count| count > 1 }.keys
if duplicated_command_ids.any?
  errors << "command ids must be unique: #{duplicated_command_ids.join(', ')}"
end
commands.each do |command|
  command_id = command.fetch("id")
  unknown_command_keys = command.keys - %w[id exec purpose runs_in]
  if unknown_command_keys.any?
    errors << "command #{command_id} declares unknown keys: #{unknown_command_keys.join(', ')}"
  end
  exec = command.fetch("exec").to_s
  if exec.empty? || !File.file?(File.join(root, exec))
    errors << "command #{command_id} exec must exist in this repository: #{exec.inspect}"
  end
  if command.fetch("runs_in") != "consumer-project"
    errors << "command #{command_id} runs_in must be consumer-project"
  end
  if command.fetch("purpose").to_s.empty?
    errors << "command #{command_id} purpose must be a non-empty string"
  end
end

rules = manifest.fetch("rules")
errors << "rules must reference at least one rule document" if rules.empty?
rules.each do |rule|
  rule_path = rule.to_s
  if rule_path.empty? || !File.file?(File.join(root, rule_path))
    errors << "rules entry must exist in this repository: #{rule_path.inspect}"
  end
end

skills = manifest.fetch("skills")
unknown_skills = skills.keys - %w[manifest mcp]
errors << "skills declares unknown keys: #{unknown_skills.join(', ')}" if unknown_skills.any?
skills_manifest = skills.fetch("manifest")
if skills_manifest != "skill-manifest.yml" || !File.file?(File.join(root, skills_manifest))
  errors << "skills.manifest must point at the single source of truth skill-manifest.yml"
end
mcp = skills.fetch("mcp")
unknown_mcp = mcp.keys - %w[server tools]
errors << "skills.mcp declares unknown keys: #{unknown_mcp.join(', ')}" if unknown_mcp.any?
mcp_server = mcp.fetch("server").to_s
if mcp_server.empty? || !File.file?(File.join(root, mcp_server))
  errors << "skills.mcp server must exist in this repository: #{mcp_server.inspect}"
end
mcp_tools = Array(mcp.fetch("tools"))
expected_mcp_tools = %w[list_skills get_skill route_prompt list_companions route_cross_pack]
errors << "skills.mcp tools must be unique" if mcp_tools.uniq.length != mcp_tools.length
if mcp_tools.sort != expected_mcp_tools.sort
  errors << "skills.mcp tools must mirror the MCP server surface: #{mcp_tools.inspect}"
end

verification = manifest.fetch("verification")
unknown_verification = verification.keys - %w[checks system_tests evaluation_cases]
if unknown_verification.any?
  errors << "verification declares unknown keys: #{unknown_verification.join(', ')}"
end
checks = Array(verification.fetch("checks"))
errors << "verification.checks must register at least one check" if checks.empty?
check_ids = checks.map { |entry| entry.fetch("id") }
errors << "verification check ids must be unique" if check_ids.uniq.length != check_ids.length
allowed_strict_values = [true, false, nil].freeze
checks.each do |check|
  check_id = check.fetch("id")
  unknown_check_keys = check.keys - %w[id exec strict purpose]
  errors << "verification check #{check_id} declares unknown keys" if unknown_check_keys.any?
  check_exec = check.fetch("exec").to_s
  if check_exec.empty? || !File.file?(File.join(root, check_exec))
    errors << "verification check #{check_id} exec must exist: #{check_exec.inspect}"
  end
  strict = check["strict"]
  unless allowed_strict_values.include?(strict)
    errors << "verification check #{check_id} strict must be a boolean"
  end
end
if verification.fetch("system_tests") != "test/" || !File.directory?(File.join(root, "test"))
  errors << "verification.system_tests must point at test/"
end
if verification.fetch("evaluation_cases") != "evals/" || !File.directory?(File.join(root, "evals"))
  errors << "verification.evaluation_cases must point at evals/"
end

sdk = manifest.fetch("compatibility").fetch("sdk")
unknown_sdk = sdk.keys - %w[name version]
errors << "compatibility.sdk declares unknown keys: #{unknown_sdk.join(', ')}" if unknown_sdk.any?
errors << "compatibility.sdk name must be a non-empty string" if sdk.fetch("name").to_s.empty?
unless sdk.fetch("version").to_s.match?(/\A>=\s*\d+(\.\d+)*\z/)
  errors << "compatibility.sdk version must look like '>= X.Y', got #{sdk.fetch('version').inspect}"
end

distribution = manifest.fetch("distribution")
unknown_distribution = distribution.keys - %w[git release_tag_format checksums]
if unknown_distribution.any?
  errors << "distribution declares unknown keys: #{unknown_distribution.join(', ')}"
end
git_home = distribution.fetch("git").to_s
unless git_home.match?(%r{\Ahttps://github\.com/[A-Za-z0-9.-]+/[A-Za-z0-9.-]+\z})
  errors << "distribution.git must be an https GitHub repository URL, got #{git_home.inspect}"
end
if distribution.fetch("release_tag_format") != "vX.Y.Z"
  errors << "distribution.release_tag_format must be vX.Y.Z"
end
if distribution.fetch("checksums") != "SHA256SUMS"
  errors << "distribution.checksums must be SHA256SUMS"
end

skill_manifest = YAML.safe_load(
  File.read(File.join(root, "skill-manifest.yml"), encoding: "UTF-8"),
  permitted_classes: [],
  aliases: false
)
skill_count = skill_manifest.fetch("skills").length
system_test_count = Dir[File.join(root, "test", "*_system_test.rb")].length
evaluation_file_count = Dir[File.join(root, "evals", "**", "*.yml")].length

puts "Stack-pack manifest audit"
puts "  api_version: #{api_version}"
puts "  id: #{id}"
puts "  commands: #{commands.length}"
puts "  rules: #{rules.length}"
puts "  detection markers: #{markers.length}"
puts "  skills (skill-manifest.yml): #{skill_count}"
puts "  system tests (test/): #{system_test_count}"
puts "  evaluation files (evals/): #{evaluation_file_count}"

if errors.any?
  errors.each { |error| warn "ERROR: #{error}" }
  abort "#{errors.length} stack-pack manifest audit error(s)"
end

puts "Stack-pack manifest audit passed."
