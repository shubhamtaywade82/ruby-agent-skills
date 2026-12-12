# frozen_string_literal: true

require "yaml"

module RubyAgentSkills
  # Stack Pack SDK conformance self-check (RFC 0001, Phase 2).
  #
  # The kit (agentic-sdlc-kit) resolves a technology pack through its proposed
  # six-method Stack Pack SDK: detect / contributeProfile / resolveCommands /
  # getRules / getSkills / getVerificationChecks. This module performs the same
  # resolution pack-side, from the declarative stack-pack/manifest.yml, so
  # conformance is testable before any kit-side adapter ships. The schema is
  # enforced by scripts/audit_stack_pack_manifest.rb; this file checks SDK
  # resolvability (data completeness, path existence, surface parity), not
  # schema shape. The manifest is data; nothing here executes on the kit side.
  module StackPackVerify
    module_function

    SDK_METHODS = %w[
      detect contributeProfile resolveCommands getRules getSkills getVerificationChecks
    ].freeze

    DEFAULT_ROOT = File.expand_path("../..", __dir__) # repo root from lib/ruby_agent_skills

    # Resolves the six SDK methods against root and returns [summary_lines,
    # errors]. Each resolution reads real data the kit's adapter would read;
    # a missing or incomplete resolution is an error, never a silent blank.
    def conformance(root)
      errors = []
      lines = []

      manifest_path = File.join(root, "stack-pack", "manifest.yml")
      unless File.file?(manifest_path)
        return [[], ["missing stack-pack manifest: #{manifest_path}"]]
      end

      manifest = YAML.safe_load(
        File.read(manifest_path, encoding: "UTF-8"),
        permitted_classes: [],
        aliases: false
      )
      unless manifest.is_a?(Hash)
        return [[], ["stack-pack manifest must parse to a mapping, got #{manifest.class}"]]
      end

      lines << "Stack Pack SDK conformance (RFC 0001 Phase 2)"
      lines << "  api_version: #{manifest["api_version"]}"
      lines << "  pack id: #{manifest["id"]}"

      # detect(): markers the kit probes for in the consumer's project.
      markers = Array(manifest.dig("detection", "markers"))
      if markers.empty?
        errors << "detect(): no detection markers resolvable"
      else
        markers.each do |marker|
          path = marker["path"].to_s
          if path.empty? || path.start_with?("/") || path.split("/").include?("..")
            errors << "detect(): marker path must be relative and in-tree: #{path.inspect}"
          end
          if marker.key?("contains") && marker["contains"].to_s.empty?
            errors << "detect(): marker contains must be a non-empty probe: #{path.inspect}"
          end
        end
      end
      lines << "  detect(): #{markers.length} marker(s) resolvable"

      # contributeProfile(): language, runtime ranges, conventions, defaults.
      runtimes = manifest["runtimes"] || {}
      %w[ruby rails].each do |name|
        constraint = runtimes[name].to_s
        errors << "contributeProfile(): runtime constraint for #{name} is not range-shaped" unless constraint.match?(/\A>=\s*\d+\.\d+/)
      end
      conventions = Array(manifest.dig("profile", "conventions"))
      errors << "contributeProfile(): no conventions resolvable" if conventions.empty?
      defaults = manifest["profile"] && manifest["profile"]["defaults"] || {}
      %w[test_command system_test_command].each do |key|
        errors << "contributeProfile(): default #{key} does not resolve" if defaults[key].to_s.empty?
      end
      lines << "  contributeProfile(): #{manifest["language"]}, " \
               "ruby #{runtimes["ruby"]} / rails #{runtimes["rails"]}, " \
               "#{conventions.length} convention(s), 2 default command(s)"

      # resolveCommands(): command records with real exec paths.
      commands = Array(manifest["commands"])
      if commands.empty?
        errors << "resolveCommands(): no commands resolvable"
      else
        command_ids = commands.map { |entry| entry["id"] }
        duplicated = command_ids.tally.select { |_id, count| count > 1 }.keys
        errors << "resolveCommands(): duplicate command ids: #{duplicated.join(', ')}" if duplicated.any?
        commands.each do |command|
          exec = command["exec"].to_s
          id = command["id"]
          errors << "resolveCommands(): exec for #{id} does not resolve: #{exec.inspect}" unless File.file?(File.join(root, exec))
          errors << "resolveCommands(): #{id} must run_in consumer-project" if command["runs_in"] != "consumer-project"
          errors << "resolveCommands(): #{id} has no purpose" if command["purpose"].to_s.empty?
        end
      end
      lines << "  resolveCommands(): #{commands.length} command(s) " \
               "(#{commands.map { |entry| entry["id"] }.join(', ')})"

      # getRules(): rule documents that exist in this repository.
      rules = Array(manifest["rules"])
      if rules.empty?
        errors << "getRules(): no rule documents resolvable"
      else
        rules.each do |rule_path|
          errors << "getRules(): rule document does not resolve: #{rule_path.inspect}" unless File.file?(File.join(root, rule_path.to_s))
        end
      end
      lines << "  getRules(): #{rules.length} rule document(s)"

      # getSkills(): the single source of truth with on-disk parity, plus the
      # MCP surface mirroring the server's actual TOOL_SPECS.
      skills = manifest["skills"] || {}
      skills_manifest_path = skills["manifest"].to_s
      skill_manifest_count = nil
      if skills_manifest_path != "skill-manifest.yml"
        errors << "getSkills(): manifest must point at the single source of truth skill-manifest.yml"
      end
      skill_manifest_path = File.join(root, skills_manifest_path)
      if File.file?(skill_manifest_path)
        skill_manifest = YAML.safe_load(
          File.read(skill_manifest_path, encoding: "UTF-8"),
          permitted_classes: [],
          aliases: false
        )
        skill_manifest_count = Array(skill_manifest && skill_manifest["skills"]).length
        on_disk = Dir[File.join(root, "skills", "*", "SKILL.md")].length
        if skill_manifest_count != on_disk
          errors << "getSkills(): data parity broken - manifest #{skill_manifest_count} != on-disk #{on_disk}"
        end
      else
        errors << "getSkills(): skill manifest does not resolve: #{skills_manifest_path.inspect}"
      end

      mcp = skills["mcp"] || {}
      mcp_server = mcp["server"].to_s
      mcp_tools = Array(mcp["tools"])
      if File.file?(File.join(root, mcp_server))
        tools_source_path = File.join(root, "lib", "ruby_agent_skills", "mcp_server", "tools.rb")
        if File.file?(tools_source_path)
          server_tools = File.read(tools_source_path, encoding: "UTF-8")
                       .scan(/tool_spec\("([a-z_]+)"/).flatten
          if mcp_tools.sort != server_tools.sort
            errors << "getSkills(): mcp tools do not mirror the MCP server surface: #{mcp_tools.inspect}"
          end
        else
          errors << "getSkills(): MCP server tool source does not resolve: #{tools_source_path.inspect}"
        end
      else
        errors << "getSkills(): mcp server does not resolve: #{mcp_server.inspect}"
      end
      lines << "  getSkills(): #{skill_manifest_count || 0} skill(s) with on-disk parity, " \
               "MCP #{mcp_tools.length} tool(s) in parity"

      # getVerificationChecks(): checks, the system-test suite, the corpus.
      verification = manifest["verification"] || {}
      checks = Array(verification["checks"])
      if checks.empty?
        errors << "getVerificationChecks(): no checks resolvable"
      else
        check_ids = checks.map { |entry| entry["id"] }
        duplicated_checks = check_ids.tally.select { |_id, count| count > 1 }.keys
        if duplicated_checks.any?
          errors << "getVerificationChecks(): duplicate check ids: #{duplicated_checks.join(', ')}"
        end
        checks.each do |check|
          check_exec = check["exec"].to_s
          unless File.file?(File.join(root, check_exec))
            errors << "getVerificationChecks(): check #{check["id"]} exec does not resolve: #{check_exec.inspect}"
          end
        end
      end
      system_tests_dir = verification["system_tests"].to_s
      evaluation_cases_dir = verification["evaluation_cases"].to_s
      system_test_count = Dir[File.join(root, system_tests_dir, "*_system_test.rb")].length
      evaluation_file_count = Dir[File.join(root, evaluation_cases_dir, "**", "*.yml")].length
      errors << "getVerificationChecks(): system_tests directory does not resolve" unless File.directory?(File.join(root, system_tests_dir))
      errors << "getVerificationChecks(): evaluation_cases directory does not resolve" unless File.directory?(File.join(root, evaluation_cases_dir))
      errors << "getVerificationChecks(): no system tests found" if system_test_count.zero?
      errors << "getVerificationChecks(): no evaluation cases found" if evaluation_file_count.zero?
      lines << "  getVerificationChecks(): #{checks.length} check(s), " \
               "#{system_test_count} system test(s), #{evaluation_file_count} evaluation file(s)"

      [lines, errors]
    end

    # Entry point for bin/stack-pack-verify. Prints the per-method summary and
    # exits 0 when every SDK method resolves to complete data, 1 otherwise.
    # Exit code 2 is reserved for invocation errors (OptionParser).
    def run(argv)
      root = DEFAULT_ROOT
      require "optparse"
      OptionParser.new do |opts|
        opts.banner = "usage: ruby bin/stack-pack-verify [--root PATH]"
        opts.on("--root PATH", "Repository root to check") do |value|
          root = File.expand_path(value)
        end
      end.parse!(argv)

      lines, errors = conformance(root)
      lines.each { |line| puts line }
      if errors.any?
        errors.each { |error| warn "ERROR: #{error}" }
        warn "#{errors.length} Stack Pack SDK conformance error(s)"
        1
      else
        puts "Stack Pack SDK conformance PASSED."
        0
      end
    end
  end
end
