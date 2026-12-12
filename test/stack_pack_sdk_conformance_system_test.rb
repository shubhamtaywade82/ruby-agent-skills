# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require "open3"
require "rbconfig"
require "tmpdir"

# SDK conformance contract tests for the SDLC Stack Pack surface (Surface B of
# RFC 0001, Phase 2). The proposed agentic-sdlc-kit Stack Pack SDK resolves a
# technology pack through six methods (detect / contributeProfile /
# resolveCommands / getRules / getSkills / getVerificationChecks). These tests
# resolve the same real data from stack-pack/manifest.yml and assert
# completeness, so conformance is verifiable pack-side before any kit-side
# adapter ships. The CLI wrapper bin/stack-pack-verify
# (lib/ruby_agent_skills/stack_pack_verify.rb) performs the same resolution
# and runs in CI (the stack-pack-contract job in validate.yml).
module StackPackSdkConformanceSupport
  ROOT = File.expand_path("..", __dir__)
  MANIFEST_PATH = File.join(ROOT, "stack-pack", "manifest.yml")

  private

  def load_manifest
    YAML.safe_load(
      File.read(MANIFEST_PATH, encoding: "UTF-8"), permitted_classes: [], aliases: false
    )
  end

  def repo_file(relative)
    File.join(ROOT, relative)
  end

  def run_cli(*args)
    Open3.capture3(
      RbConfig.ruby, File.join(ROOT, "bin", "stack-pack-verify"), *args, chdir: ROOT
    )
  end
end

class StackPackSdkConformanceTest < Minitest::Test
  include StackPackSdkConformanceSupport

  def setup
    @manifest = load_manifest
  end

  def test_manifest_is_loadable_for_conformance_resolution
    assert File.file?(MANIFEST_PATH), "stack-pack/manifest.yml is missing"
    assert_kind_of Hash, @manifest
  end

  # detect(): markers resolvable as evidence the kit would probe for.

  def test_detect_resolves_in_tree_markers
    markers = @manifest.fetch("detection").fetch("markers")

    refute_empty markers, "detect() needs at least one marker"
    markers.each do |marker|
      path = marker.fetch("path")

      refute path.start_with?("/"), "marker path must be relative: #{path}"
      refute path.split("/").include?(".."), "marker path must stay in-tree: #{path}"
      next unless marker.key?("contains")

      refute_empty marker.fetch("contains"), "marker contains must be a non-empty probe"
    end
  end

  # contributeProfile(): language, runtime ranges, conventions, defaults.

  def test_contribute_profile_resolves_complete_profile_data
    assert_equal "ruby", @manifest.fetch("language")

    runtimes = @manifest.fetch("runtimes")

    %w[ruby rails].each do |name|
      constraint = runtimes.fetch(name).to_s

      refute_empty constraint, "runtime constraint for #{name} must resolve"
      assert constraint.match?(/\A>=\s*\d+\.\d+/), "constraint must be range-shaped: #{constraint}"
    end

    conventions = @manifest.fetch("profile").fetch("conventions")

    assert conventions.length >= 3, "the Rails AI operating conventions must carry through"
    conventions.each { |entry| refute_empty entry.to_s.strip }

    defaults = @manifest.fetch("profile").fetch("defaults")

    %w[test_command system_test_command].each do |key|
      refute_empty defaults.fetch(key).to_s, "profile default #{key} must resolve"
    end
  end

  # resolveCommands(): complete command records the kit may offer the user.

  def test_resolve_commands_resolves_complete_command_records
    commands = @manifest.fetch("commands")
    ids = commands.map { |entry| entry.fetch("id") }

    refute_empty commands
    assert_equal ids.uniq, ids, "command ids must be unique"

    commands.each do |command|
      exec = command.fetch("exec")

      assert File.file?(repo_file(exec)), "command exec missing: #{exec}"
      assert_equal "consumer-project", command.fetch("runs_in")
      refute_empty command.fetch("purpose").to_s, "command purpose must resolve"
    end
  end

  # getRules(): the rule documents the kit surfaces.

  def test_get_rules_resolves_the_rule_documents
    rules = @manifest.fetch("rules")

    assert_equal %w[AGENTS.md router/ROUTING.md], rules.sort
    rules.each do |rule_path|
      assert File.file?(repo_file(rule_path)), "rule document missing: #{rule_path}"
    end
  end

  # getSkills(): the single source of truth with on-disk parity.

  def test_get_skills_resolves_the_manifest_with_disk_parity
    skills = @manifest.fetch("skills")

    assert_equal "skill-manifest.yml", skills.fetch("manifest")

    skill_manifest = YAML.safe_load(
      File.read(repo_file("skill-manifest.yml"), encoding: "UTF-8"),
      permitted_classes: [],
      aliases: false
    )
    manifest_entries = skill_manifest.fetch("skills").length
    on_disk = Dir[File.join(ROOT, "skills", "*", "SKILL.md")].length

    assert_predicate on_disk, :positive?, "no skills on disk"
    assert_equal on_disk, manifest_entries,
                 "getSkills() data parity: manifest entries must equal on-disk skills"
  end

  def test_get_skills_mcp_tools_mirror_the_mcp_server_surface
    mcp = @manifest.fetch("skills").fetch("mcp")

    assert File.file?(repo_file(mcp.fetch("server")))

    tools_source = File.read(
      repo_file("lib/ruby_agent_skills/mcp_server/tools.rb"), encoding: "UTF-8"
    )
    server_tools = tools_source.scan(/tool_spec\("([a-z_]+)"/).flatten

    assert_equal server_tools.sort, Array(mcp.fetch("tools")).sort,
                 "manifest mcp tools must mirror the MCP server TOOL_SPECS surface"
  end

  # getVerificationChecks(): checks, the system-test suite, the eval corpus.

  def test_get_verification_checks_resolves_checks_tests_and_evals
    verification = @manifest.fetch("verification")

    refute_empty verification.fetch("checks")
    verification.fetch("checks").each do |check|
      assert File.file?(repo_file(check.fetch("exec"))), "check exec missing: #{check["exec"]}"
    end

    system_tests = Dir[File.join(ROOT, verification.fetch("system_tests"), "*_system_test.rb")]
    evaluation_files = Dir[File.join(ROOT, verification.fetch("evaluation_cases"), "**", "*.yml")]

    refute_empty system_tests, "system_tests directory must contain the suite"
    refute_empty evaluation_files, "evaluation_cases directory must contain the corpus"
  end

  # The CLI wrapper performs the same six-method resolution end to end.

  def test_cli_wrapper_runs_the_conformance_self_check
    stdout, stderr, status = run_cli("--root", ROOT)

    assert status.success?, "bin/stack-pack-verify failed: #{stderr}"

    %w[detect() contributeProfile() resolveCommands() getRules() getSkills()
       getVerificationChecks()].each do |method|
      assert_includes stdout, method, "summary must report #{method}"
    end
    assert_includes stdout, "PASSED"
  end

  def test_cli_wrapper_fails_closed_on_a_missing_manifest
    Dir.mktmpdir do |dir|
      _stdout, _stderr, status = run_cli("--root", dir)

      refute status.success?, "expected failure for a directory without a stack-pack manifest"
    end
  end

  # The gate and CI register the conformance surface.

  def test_validator_and_ci_run_the_stack_pack_contract
    validate = File.read(File.join(ROOT, "bin", "validate"))

    assert_includes validate, "bin/stack-pack-verify"
    assert_includes validate, "test/stack_pack_sdk_conformance_system_test.rb"

    workflow = File.read(File.join(ROOT, ".github", "workflows", "validate.yml"))

    assert_includes workflow, "stack-pack-contract"
    assert_includes workflow, "bin/stack-pack-verify"
  end
end
