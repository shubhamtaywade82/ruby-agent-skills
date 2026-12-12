# frozen_string_literal: true

# scripts/kit_stack_pack_conformance.rb
#
# Structural conformance for the stack pack this repository ships to the kit (agentic-sdlc-kit). The kit's zod schema
# (packages/contracts/src/stack-pack/manifest.ts) is the authority. This script mirrors its strict shape so that
# bin/validate fails fast in this repository without a Node toolchain. The kit's own loader is the final check:
# `kit packs install stack-pack/agentic-rails-pack` must admit the pack (see the kit-pack-conformance CI job).
#
# Refuses, fail-closed:
#   - unknown top-level or codeIntelligence keys (the kit schema is strict);
#   - an id that does not equal the directory name (the kit's loader refuses id-mismatch);
#   - a detection stack or a `when` tool that the pack does not declare;
#   - a supersedes entry that names one of the pack's own stacks;
#   - argv that is not a non-empty array of non-empty strings;
#   - the retired stack-pack/manifest.yml, which must not come back.

require "yaml"

module KitStackPackConformance
  PACK_DIR_NAME = "agentic-rails-pack"
  TOP_LEVEL_KEYS = %w[
    schemaVersion id name description version stacks aliases kitCompatibility
    dependsOn supersedes order detection tools commands codeIntelligence
    skills references templates ruleSets
  ].freeze
  CODE_INTELLIGENCE_KEYS = %w[provider serverId failOpen requireFreshRevision health optional].freeze
  HEALTH_KEYS = %w[tool schemaVersion okStatus label].freeze
  KEBAB = /\A[a-z][a-z0-9-]*\z/
  SEMVER = /\A\d+\.\d+\.\d+\z/
  STEPS = %w[test lint typecheck build].freeze

  module_function

  # Returns an array of error strings. An empty array means the pack conforms.
  def errors_for(pack, dir_name:)
    return ["pack must parse to a mapping, got #{pack.class}"] unless pack.is_a?(Hash)

    errors = []
    errors.concat(unknown_keys(pack.keys, TOP_LEVEL_KEYS, "top level"))
    errors.concat(identity_errors(pack, dir_name))
    errors.concat(stack_errors(pack))
    errors.concat(command_errors(pack))
    errors.concat(code_intelligence_errors(pack["codeIntelligence"])) if pack.key?("codeIntelligence")
    errors
  end

  def identity_errors(pack, dir_name)
    errors = []
    errors << "schemaVersion must be 1" unless pack["schemaVersion"] == 1
    id = pack["id"]
    errors << "id #{id.inspect} must be kebab-case" unless id.is_a?(String) && KEBAB.match?(id)
    errors << "id #{id.inspect} must equal the directory name #{dir_name.inspect}" unless id == dir_name
    errors << "version #{pack["version"].inspect} must be semver" unless pack["version"].is_a?(String) && SEMVER.match?(pack["version"])
    %w[name description kitCompatibility].each do |key|
      errors << "#{key} must be a non-empty string" unless pack[key].is_a?(String) && !pack[key].empty?
    end
    errors
  end

  def stack_errors(pack)
    stacks = Array(pack["stacks"])
    errors = []
    errors << "stacks must be a non-empty list of kebab-case ids" if stacks.empty? || !stacks.all? { |s| s.is_a?(String) && KEBAB.match?(s) }
    Array(pack["detection"]).each_with_index do |rule, i|
      stack = rule.is_a?(Hash) ? rule["stack"] : nil
      errors << "detection[#{i}].stack #{stack.inspect} is not declared in stacks" unless stacks.include?(stack)
    end
    Array(pack["supersedes"]).each do |stack|
      errors << "supersedes #{stack.inspect} names one of this pack's own stacks" if stacks.include?(stack)
      errors << "supersedes #{stack.inspect} must be kebab-case" unless stack.is_a?(String) && KEBAB.match?(stack)
    end
    errors
  end

  def command_errors(pack)
    tool_ids = Array(pack["tools"]).filter_map { |t| t.is_a?(Hash) ? t["id"] : nil }
    commands = pack.fetch("commands", {})
    return ["commands must be a mapping"] unless commands.is_a?(Hash)

    errors = unknown_keys(commands.keys, STEPS, "commands")
    STEPS.each do |step|
      Array(commands[step]).each_with_index do |entry, i|
        where = "commands.#{step}[#{i}]"
        unless entry.is_a?(Hash)
          errors << "#{where} must be a mapping"
          next
        end
        errors.concat(argv_errors(entry["argv"], where))
        when_tool = entry["when"]
        errors << "#{where}.when #{when_tool.inspect} names no declared tool" if when_tool && !tool_ids.include?(when_tool)
      end
    end
    errors
  end

  def argv_errors(argv, where)
    return ["#{where}.argv must be a non-empty array"] unless argv.is_a?(Array) && !argv.empty?
    return ["#{where}.argv must contain only non-empty strings"] unless argv.all? { |a| a.is_a?(String) && !a.empty? }

    []
  end

  def code_intelligence_errors(ci)
    return ["codeIntelligence must be a mapping"] unless ci.is_a?(Hash)

    errors = unknown_keys(ci.keys, CODE_INTELLIGENCE_KEYS, "codeIntelligence")
    health = ci["health"]
    errors.concat(unknown_keys(health.keys, HEALTH_KEYS, "codeIntelligence.health")) if health.is_a?(Hash)
    errors << "codeIntelligence.provider must be kebab-case" unless ci["provider"].is_a?(String) && KEBAB.match?(ci["provider"])
    errors
  end

  def unknown_keys(keys, allowed, where)
    (keys.map(&:to_s) - allowed).map { |k| "unknown key #{k.inspect} in #{where}" }
  end

  def run(root)
    retired = File.join(root, "stack-pack", "manifest.yml")
    return ["retired stack-pack/manifest.yml is present; the kit reads only pack.yml"] if File.exist?(retired)

    path = File.join(root, "stack-pack", PACK_DIR_NAME, "pack.yml")
    return ["missing #{path}"] unless File.file?(path)

    pack = YAML.safe_load(File.read(path, encoding: "UTF-8"), permitted_classes: [], aliases: false)
    errors_for(pack, dir_name: PACK_DIR_NAME)
  rescue Psych::SyntaxError, Psych::DisallowedClass, Psych::BadAlias => e
    ["pack.yml does not parse: #{e.message}"]
  end
end

if $PROGRAM_NAME == __FILE__
  root = File.expand_path("..", __dir__)
  errors = KitStackPackConformance.run(root)
  if errors.empty?
    puts "kit stack pack conformance: ok (stack-pack/#{KitStackPackConformance::PACK_DIR_NAME}/pack.yml)"
  else
    errors.each { |e| warn "kit stack pack conformance: #{e}" }
    exit 1
  end
end
